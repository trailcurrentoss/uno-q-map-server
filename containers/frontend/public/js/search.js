// search.js — POI search box on the map.
//
// Debounces typing, hits /api/search with the current map viewport as
// the bbox and the map center as the `near` bias, renders results in a
// dropdown, and flies the map to whichever the user clicks.

const DEBOUNCE_MS = 220;
const MIN_QUERY   = 2;
const LIMIT       = 12;

export class SearchBox {
    constructor({ mapView }) {
        this.mapView = mapView;
        this.input   = document.getElementById('search-input');
        this.results = document.getElementById('search-results');
        this.clear   = document.getElementById('search-clear');
        this.marker  = null;   // maplibregl marker of the last-clicked result
        this.debounceT = null;
        this.lastQuery = '';
    }

    init() {
        if (!this.input || !this.results) return;

        this.input.addEventListener('input', () => {
            this._debouncedSearch();
            this.clear.style.display = this.input.value ? 'block' : 'none';
        });
        this.input.addEventListener('focus', () => {
            if (this.results.children.length) this.results.style.display = 'block';
        });
        this.input.addEventListener('keydown', ev => {
            if (ev.key === 'Escape') this._close();
        });

        this.clear.addEventListener('click', () => {
            this.input.value = '';
            this.clear.style.display = 'none';
            this._renderResults([]);
            this._close();
            this.input.focus();
        });

        // Close on outside click.
        document.addEventListener('click', ev => {
            if (!ev.target.closest('#search')) this._close();
        });
    }

    _debouncedSearch() {
        clearTimeout(this.debounceT);
        this.debounceT = setTimeout(() => this._runSearch(), DEBOUNCE_MS);
    }

    async _runSearch() {
        const q = this.input.value.trim();
        if (q.length < MIN_QUERY) {
            this._renderResults([]);
            this._close();
            return;
        }
        if (q === this.lastQuery) return;
        this.lastQuery = q;

        const map    = this.mapView.map;
        const bounds = map.getBounds();
        const center = map.getCenter();

        const params = new URLSearchParams({
            q,
            bbox: [
                bounds.getWest(),  bounds.getSouth(),
                bounds.getEast(),  bounds.getNorth(),
            ].join(','),
            near: [center.lat, center.lng].join(','),
            limit: String(LIMIT),
        });

        try {
            const res  = await fetch(`/api/search?${params}`, { credentials: 'omit' });
            if (!res.ok) throw new Error(`HTTP ${res.status}`);
            const rows = await res.json();
            this._renderResults(rows);
        } catch (err) {
            console.warn('[search] request failed:', err);
            this._renderResults([]);
        }
    }

    _renderResults(rows) {
        if (!rows.length) {
            this.results.innerHTML = '';
            this.results.style.display = 'none';
            return;
        }

        this.results.innerHTML = rows.map((r, i) => `
            <button type="button" class="search-result" data-idx="${i}">
                <div class="search-result-name">${escapeHtml(r.name)}</div>
                <div class="search-result-meta">${r.subcategory || r.category || ''}</div>
            </button>
        `).join('');
        this.results.style.display = 'block';

        Array.from(this.results.querySelectorAll('.search-result')).forEach(el => {
            el.addEventListener('click', () => {
                const row = rows[Number(el.dataset.idx)];
                this._flyTo(row);
                this._close();
            });
        });
    }

    _flyTo(row) {
        const { lat, lon, name } = row;
        this.mapView.map.flyTo({
            center: [lon, lat],
            zoom: Math.max(this.mapView.map.getZoom(), 15),
            duration: 900,
        });

        // Drop / move the result marker.
        if (this.marker) this.marker.remove();
        const el = document.createElement('div');
        el.className = 'search-marker';
        el.title = name;
        this.marker = new maplibregl.Marker({ element: el })
            .setLngLat([lon, lat])
            .addTo(this.mapView.map);
    }

    _close() {
        this.results.style.display = 'none';
    }
}

function escapeHtml(s) {
    return String(s).replace(/[&<>"']/g, ch => ({
        '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
    }[ch]));
}
