// MapView — wraps the MapLibre GL instance and exposes a tiny API used
// by app.js. The 3D building extrusion is baked into the tileserver
// style (building-3d-extrusion layer, min-zoom 14), so nothing here
// needs to reach into style layers.

export class MapView {
    constructor({ containerId, styleUrl, center, zoom, pitch }) {
        this.containerId = containerId;
        this.styleUrl    = styleUrl;
        this.center      = center;
        this.zoom        = zoom;
        this.pitch       = pitch;
        this.pitched     = pitch > 0;
        this.map         = null;
        this.currentFix  = null;
        this.followFix   = true;
    }

    async init() {
        await this._waitForMapLibre();

        this.map = new maplibregl.Map({
            container: this.containerId,
            style:     this.styleUrl,
            center:    this.center,
            zoom:      this.zoom,
            pitch:     this.pitch,
            bearing:   0,
            attributionControl: false,
        });

        this.map.addControl(new maplibregl.AttributionControl({
            compact: true,
            customAttribution: '© OpenStreetMap contributors',
        }));

        // User drags the map -> stop auto-centering on the GPS fix.
        this.map.on('dragstart', () => { this.followFix = false; });

        await new Promise(resolve => this.map.on('load', resolve));
        this._addFixLayer();
    }

    _waitForMapLibre() {
        if (window.maplibregl) return Promise.resolve();
        return new Promise((resolve, reject) => {
            const check = () => window.maplibregl ? resolve() : setTimeout(check, 20);
            check();
            setTimeout(() => reject(new Error('MapLibre failed to load')), 5000);
        });
    }

    _addFixLayer() {
        this.map.addSource('gnss', {
            type: 'geojson',
            data: { type: 'FeatureCollection', features: [] },
        });

        this.map.addLayer({
            id: 'gnss-halo',
            type: 'circle',
            source: 'gnss',
            paint: {
                'circle-radius': 18,
                'circle-color':  '#4a90d9',
                'circle-opacity': 0.25,
            },
        });

        this.map.addLayer({
            id: 'gnss-dot',
            type: 'circle',
            source: 'gnss',
            paint: {
                'circle-radius': 8,
                'circle-color':  '#4a90d9',
                'circle-stroke-width': 3,
                'circle-stroke-color': '#ffffff',
            },
        });
    }

    updateFix(fix) {
        // Coordinates travel as signed int32 scaled by 1e7 (MAVLink
        // convention — matches the MCU sketch's emit format). Divide
        // to recover decimal degrees for MapLibre.
        if (!this.map || fix?.latE7 == null || fix?.lonE7 == null) return;

        const lat = fix.latE7 / 1e7;
        const lon = fix.lonE7 / 1e7;
        this.currentFix = { ...fix, lat, lon };

        const source = this.map.getSource('gnss');
        if (!source) return;

        source.setData({
            type: 'FeatureCollection',
            features: [{
                type: 'Feature',
                geometry: { type: 'Point', coordinates: [lon, lat] },
                properties: {},
            }],
        });

        if (this.followFix) {
            this.map.easeTo({
                center: [lon, lat],
                duration: 400,
            });
        }

        const el = document.getElementById('hud-coords');
        if (el) {
            let s = `${lat.toFixed(5)}, ${lon.toFixed(5)}`;
            if (fix.speedMps != null) s += ` · ${(fix.speedMps * 2.23694).toFixed(1)} mph`;
            if (fix.satellites != null) s += ` · sat ${fix.satellites}`;
            el.textContent = s;
        }
    }

    centerOnFix() {
        if (!this.currentFix) return;
        this.followFix = true;
        this.map.flyTo({
            center: [this.currentFix.lon, this.currentFix.lat],
            zoom: Math.max(this.map.getZoom(), 16),
            duration: 500,
        });
    }

    zoomIn()  { this.map?.zoomIn();  }
    zoomOut() { this.map?.zoomOut(); }

    togglePitch() {
        if (!this.map) return;
        this.pitched = !this.pitched;
        this.map.easeTo({ pitch: this.pitched ? 55 : 0, duration: 400 });
    }
}
