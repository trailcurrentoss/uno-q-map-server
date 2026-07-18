// GnssClient — minimal event emitter over a single websocket at /ws.
//
// Wire protocol (JSON, one message per line):
//   { "type": "fix", "lat": 41.88, "lon": -87.63,
//     "speedMps": 2.4, "headingDeg": 121.0, "satellites": 9, "ts": 1730000000 }
//
// The Phase 2 MCU bridge will emit these messages; for now the backend
// emits a synthetic fix every second (see containers/backend/src/index.js).

export class GnssClient {
    constructor({ url } = {}) {
        this.url       = url || this._wsUrl('/ws');
        this.ws        = null;
        this.listeners = new Map();
        this.retryMs   = 1000;
        this.retryMax  = 15000;
        this.lastFixAt = 0;
        this.staleTimer = null;
    }

    _wsUrl(path) {
        const proto = location.protocol === 'https:' ? 'wss' : 'ws';
        return `${proto}://${location.host}${path}`;
    }

    on(event, cb) {
        if (!this.listeners.has(event)) this.listeners.set(event, new Set());
        this.listeners.get(event).add(cb);
    }

    _emit(event, data) {
        this.listeners.get(event)?.forEach(cb => {
            try { cb(data); } catch (e) { console.error(e); }
        });
    }

    connect() {
        this._emit('status', { message: 'Connecting…', color: '' });

        try {
            this.ws = new WebSocket(this.url);
        } catch (e) {
            this._scheduleReconnect();
            return;
        }

        this.ws.addEventListener('open', () => {
            this.retryMs = 1000;
            this._emit('status', { message: 'Waiting for GPS…' });
            this._resetStaleTimer();
        });

        this.ws.addEventListener('message', ev => {
            let msg;
            try { msg = JSON.parse(ev.data); } catch { return; }

            if (msg.type === 'fix') {
                this.lastFixAt = Date.now();
                this._emit('fix', msg);
                this._emit('status', { message: 'GPS live' });
                this._resetStaleTimer();
            }
        });

        this.ws.addEventListener('close', () => {
            this._emit('status', { message: 'Reconnecting…', color: '#f0a020' });
            this._scheduleReconnect();
        });

        this.ws.addEventListener('error', () => {
            // 'close' will fire next; let it drive the reconnect.
        });
    }

    _resetStaleTimer() {
        clearTimeout(this.staleTimer);
        this.staleTimer = setTimeout(() => {
            this._emit('status', { message: 'GPS stale…', color: '#f0a020' });
        }, 5000);
    }

    _scheduleReconnect() {
        clearTimeout(this.staleTimer);
        setTimeout(() => this.connect(), this.retryMs);
        this.retryMs = Math.min(this.retryMs * 2, this.retryMax);
    }
}
