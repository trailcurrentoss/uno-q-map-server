// UnoQ example — full-screen MapLibre PWA.
//
// Single entry point. Boots the map on load, wires the HUD to the GNSS
// websocket, and installs the service worker.

import { MapView } from './map.js';
import { GnssClient } from './ws.js';
import { SearchBox } from './search.js';

// Chicago Loop — matches the default Chicago-region MBTiles built by
// scripts/build-chicago-mbtiles.sh so the map has something to render
// before the first GPS fix arrives.
const DEFAULT_CENTER = [-87.6298, 41.8781];
const DEFAULT_ZOOM   = 14;
const DEFAULT_PITCH  = 55;

const map = new MapView({
    containerId: 'map',
    styleUrl:    '/styles/3d/style.json',
    center:      DEFAULT_CENTER,
    zoom:        DEFAULT_ZOOM,
    pitch:       DEFAULT_PITCH,
});

map.init().then(() => {
    document.getElementById('btn-locate').addEventListener('click',   () => map.centerOnFix());
    document.getElementById('btn-zoom-in').addEventListener('click',  () => map.zoomIn());
    document.getElementById('btn-zoom-out').addEventListener('click', () => map.zoomOut());
    document.getElementById('btn-pitch').addEventListener('click',    () => map.togglePitch());

    const search = new SearchBox({ mapView: map });
    search.init();
});

const gnss = new GnssClient();
gnss.on('fix',    (fix)   => map.updateFix(fix));
gnss.on('status', (state) => setStatus(state));
gnss.connect();

function setStatus(state) {
    const el = document.getElementById('hud-status');
    if (!el) return;
    el.textContent = state.message;
    el.style.color = state.color || '';
}

if ('serviceWorker' in navigator) {
    window.addEventListener('load', () => {
        navigator.serviceWorker.register('/service-worker.js').catch(err => {
            console.warn('SW registration failed:', err);
        });
    });
}

// iOS Safari fires pinch-gesture events even with user-scalable=no
// once the pinch starts inside the page. MapLibre handles its own
// touch gestures, so kill Safari's page-zoom variant at the document.
['gesturestart', 'gesturechange', 'gestureend', 'dblclick'].forEach(ev => {
    document.addEventListener(ev, e => e.preventDefault(), { passive: false });
});
