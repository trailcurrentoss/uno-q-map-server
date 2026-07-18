// UnoQ example — Express + WS backend.
//
// GNSS data source strategy:
//   1. Try to open the MCU USB-CDC bridge (SERIAL_PORT env, default
//      /dev/ttyACM0). If it's present, forward its `fix` messages
//      verbatim over the websocket.
//   2. If the port is missing (dev laptop, no board attached), fall
//      back to a synthetic emitter that walks a circle around Chicago
//      so the map still has a moving dot to look at.
//   3. If the port opens and then drops (unplug), swap back to
//      synthetic within a couple of seconds so the pipe never goes
//      quiet.

const http    = require('http');
const express = require('express');
const { WebSocketServer } = require('ws');
const { startRouterBridge } = require('./router-bridge');
const { openIndex, createSearcher } = require('./poi-search');

const PORT               = Number(process.env.PORT || 3000);
const ROUTER_HOST        = process.env.ROUTER_HOST || '127.0.0.1';
const ROUTER_PORT        = Number(process.env.ROUTER_PORT || 7500);
const DISABLE_SYNTHETIC  = process.env.DISABLE_SYNTHETIC === 'true';
const POI_DB_PATH        = process.env.POI_DB_PATH || '/data/pois.sqlite';

const app    = express();
const server = http.createServer(app);
const wss    = new WebSocketServer({ server, path: '/ws' });

let mcuConnected   = false;
let syntheticTimer = null;

app.get('/api/health', (_req, res) => {
    res.json({
        status: 'ok',
        clients: wss.clients.size,
        source: mcuConnected ? 'mcu' : (DISABLE_SYNTHETIC ? 'none' : 'synthetic'),
        router: `${ROUTER_HOST}:${ROUTER_PORT}`,
        poi: poiSearcher ? 'ready' : 'unavailable',
    });
});

// ---- POI search ----------------------------------------------------------
//
// GET /api/search?q=<query>&bbox=w,s,e,n&near=lat,lon&limit=20
//
// Returns [{name, category, subcategory, lat, lon}, ...].
// `bbox` (west,south,east,north in decimal degrees) restricts results to
//   inside the map viewport.
// `near` (lat,lon) sorts results by squared euclidean distance.
// `q` must be at least one character. Multiple words are AND-ed (with
//   prefix match, so `cof` matches "coffee").
const poiIndex    = openIndex(POI_DB_PATH);
const poiSearcher = poiIndex ? createSearcher(poiIndex) : null;

app.get('/api/search', (req, res) => {
    if (!poiSearcher) {
        return res.status(503).json({ error: 'POI database not loaded on this deployment' });
    }
    const q = (req.query.q || '').toString().trim();
    if (!q) {
        return res.json([]);
    }

    let bbox = null;
    if (req.query.bbox) {
        const parts = String(req.query.bbox).split(',').map(Number);
        if (parts.length === 4 && parts.every(Number.isFinite)) {
            const [minLon, minLat, maxLon, maxLat] = parts;
            bbox = { minLon, minLat, maxLon, maxLat };
        }
    }

    let near = null;
    if (req.query.near) {
        const parts = String(req.query.near).split(',').map(Number);
        if (parts.length === 2 && parts.every(Number.isFinite)) {
            near = { lat: parts[0], lon: parts[1] };
        }
    }

    const limit = req.query.limit ? Number(req.query.limit) : undefined;

    try {
        const results = poiSearcher({ query: q, bbox, near, limit });
        res.json(results);
    } catch (err) {
        console.error('[poi-search] query failed:', err.message);
        res.status(500).json({ error: 'search failed' });
    }
});

function broadcast(message) {
    const payload = JSON.stringify(message);
    for (const ws of wss.clients) {
        if (ws.readyState === ws.OPEN) ws.send(payload);
    }
}

wss.on('connection', ws => {
    console.log(`[ws] client connected (total=${wss.clients.size})`);
    ws.on('close', () => console.log(`[ws] client closed (total=${wss.clients.size})`));
});

// ---- Synthetic emitter (fallback) ---------------------------------------
//
// Walks a small loop over the Chicago Loop so the map demo has motion
// when no MCU is attached. Runs at 1 Hz to match the sketch's cadence.
function startSynthetic() {
    if (syntheticTimer || DISABLE_SYNTHETIC) return;
    console.log('[gnss] using synthetic emitter (no MCU on serial bridge)');

    const centerLat = 41.8781;
    const centerLon = -87.6298;
    const radiusDeg = 0.004;
    const stepRad   = (2 * Math.PI) / 120;
    let t = 0;

    syntheticTimer = setInterval(() => {
        const lat = centerLat + Math.sin(t) * radiusDeg;
        const lon = centerLon + Math.cos(t) * radiusDeg * 1.4;
        const heading = ((Math.PI / 2 - t) * 180 / Math.PI + 360) % 360;
        broadcast({
            type: 'fix',
            // Scaled signed integers to match the MCU wire format
            // (1e7 scaling, MAVLink convention). The frontend divides
            // by 1e7 to recover decimal degrees for MapLibre.
            latE7: Math.round(lat * 1e7),
            lonE7: Math.round(lon * 1e7),
            speedMps: 5.2,
            headingDeg: heading,
            satellites: 9,
            ts: Math.floor(Date.now() / 1000),
            _source: 'synthetic',
        });
        t += stepRad;
    }, 1000);
}

function stopSynthetic() {
    if (!syntheticTimer) return;
    console.log('[gnss] MCU bridge is up, stopping synthetic emitter');
    clearInterval(syntheticTimer);
    syntheticTimer = null;
}

// ---- Real source: STM32U585 via arduino-router monitor proxy --------------
//
// On the Uno Q, MCU Serial.write output is routed through the arduino-
// router service on the MPU. That service exposes the byte stream at
// 127.0.0.1:7500 (a TCP monitor proxy — NOT a USB CDC /dev/ttyACM0).
// To reach 127.0.0.1 from this container, docker-compose runs the
// backend service in `network_mode: host`.

startRouterBridge({
    host: ROUTER_HOST,
    port: ROUTER_PORT,
    onMessage: msg => {
        // Forward everything the MCU sends. The frontend cares about
        // `fix`; other types (boot, status) are harmless to broadcast.
        broadcast({ ...msg, _source: 'mcu' });
    },
    onStatus: ({ state }) => {
        if (state === 'connected') {
            mcuConnected = true;
            stopSynthetic();
        } else {
            mcuConnected = false;
            startSynthetic();
        }
    },
});

// Kick off the synthetic emitter immediately — the serial bridge will
// silence it as soon as the MCU comes up. This way the pipe is never
// empty during boot.
startSynthetic();

server.listen(PORT, '0.0.0.0', () => {
    console.log(`[unoq-backend] listening on :${PORT}, ws at /ws`);
    console.log(`[unoq-backend] MCU router monitor: ${ROUTER_HOST}:${ROUTER_PORT}`);
});

for (const sig of ['SIGINT', 'SIGTERM']) {
    process.on(sig, () => { console.log(`${sig} received, exiting`); process.exit(0); });
}
