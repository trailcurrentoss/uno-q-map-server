// router-bridge.js — reads newline-delimited JSON from the Uno Q's
// arduino-router monitor proxy (default 127.0.0.1:7500). This is the
// TCP-side of the MPU↔MCU bridge — the STM32U585 sketch's Serial.write
// output shows up here as UTF-8 lines.
//
// Wire protocol: JSON per line. See firmware/stm32u585/README.md.
//
// The router only listens on 127.0.0.1, so this backend container must
// run with `network_mode: host` (or bind-mount the Unix socket). The
// docker-compose.yml handles that.
//
// Behavior mirrors the earlier serial-bridge.js:
//   - Auto-reconnect with exponential backoff (capped at 15 s)
//   - Reports connect / disconnect state via onStatus() so the caller
//     can swap between MCU and synthetic emitters cleanly.

const net = require('net');
const readline = require('readline');

const RECONNECT_MIN_MS = 1000;
const RECONNECT_MAX_MS = 15000;

function startRouterBridge({ host, port, onMessage, onStatus }) {
    let socket        = null;
    let closed        = false;
    let reconnectT    = null;
    let backoffMs     = RECONNECT_MIN_MS;

    function tryConnect() {
        if (closed) return;

        socket = net.createConnection({ host, port });

        socket.setKeepAlive(true, 30_000);

        const rl = readline.createInterface({ input: socket });

        socket.on('connect', () => {
            console.log(`[router-bridge] connected to ${host}:${port}`);
            backoffMs = RECONNECT_MIN_MS;
            onStatus?.({ state: 'connected', host, port });
        });

        rl.on('line', line => {
            const trimmed = line.trim();
            if (!trimmed) return;
            let msg;
            try {
                msg = JSON.parse(trimmed);
            } catch {
                // Non-JSON garbage (partial line at connect, boot noise).
                return;
            }
            onMessage?.(msg);
        });

        socket.on('close', () => {
            console.log(`[router-bridge] disconnected from ${host}:${port}`);
            onStatus?.({ state: 'disconnected', host, port });
            scheduleReconnect();
        });

        socket.on('error', err => {
            // ECONNREFUSED is the normal "arduino-router not up yet" case.
            // Only log unusual errors verbosely.
            if (err.code === 'ECONNREFUSED') {
                console.log(`[router-bridge] ${host}:${port} refused, retrying in ${backoffMs/1000}s`);
            } else {
                console.warn(`[router-bridge] socket error: ${err.message}`);
            }
            // 'close' fires next; it drives reconnect.
        });
    }

    function scheduleReconnect() {
        if (closed || reconnectT) return;
        const delay = backoffMs;
        backoffMs = Math.min(backoffMs * 2, RECONNECT_MAX_MS);
        reconnectT = setTimeout(() => {
            reconnectT = null;
            tryConnect();
        }, delay);
    }

    tryConnect();

    return {
        close: () => {
            closed = true;
            clearTimeout(reconnectT);
            try { socket?.destroy(); } catch {}
        },
    };
}

module.exports = { startRouterBridge };
