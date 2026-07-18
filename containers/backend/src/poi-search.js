// poi-search.js — thin SQLite/FTS5 wrapper over the pois.sqlite database
// built by scripts/build-poi-index.sh from OpenStreetMap data.
//
// The database has three tables:
//   pois        — row data (id, name, category, subcategory, lat, lon)
//   pois_fts    — FTS5 full-text index on (name, category, subcategory)
//   pois_rtree  — R-tree spatial index for bbox filtering
//
// Query pattern:
//   SELECT p.name, p.category, p.subcategory, p.lat, p.lon
//   FROM pois_fts f
//   JOIN pois       p ON p.id = f.rowid
//   JOIN pois_rtree r ON r.id = p.id
//   WHERE pois_fts MATCH ?
//     AND r.min_lat >= ? AND r.max_lat <= ?
//     AND r.min_lon >= ? AND r.max_lon <= ?
//   ORDER BY (p.lat - centerLat)^2 + (p.lon - centerLon)^2
//   LIMIT ?

const fs = require('fs');
const path = require('path');
const Database = require('better-sqlite3');

const DEFAULT_LIMIT = 20;
const MAX_LIMIT     = 100;

function openIndex(dbPath) {
    if (!fs.existsSync(dbPath)) {
        console.warn(`[poi-search] no pois.sqlite at ${dbPath} — search endpoint will return 503`);
        return null;
    }

    // Docker bind-mounting a missing host file creates a zero-byte
    // placeholder inside the container. Treat that (and any file too
    // small to be a valid SQLite DB) as "unavailable" rather than
    // crashing on startup.
    try {
        const size = fs.statSync(dbPath).size;
        if (size < 4096) {
            console.warn(`[poi-search] ${dbPath} is ${size} bytes — treating as empty, search endpoint will return 503`);
            return null;
        }
    } catch (err) {
        console.warn(`[poi-search] stat ${dbPath} failed: ${err.message}`);
        return null;
    }

    let db;
    try {
        db = new Database(dbPath, { readonly: true, fileMustExist: true });
        db.pragma('cache_size = -32000');   // 32 MiB page cache
        db.pragma('mmap_size = 268435456'); // 256 MiB mmap window
        db.pragma('query_only = 1');

        const count = db.prepare('SELECT COUNT(*) AS c FROM pois').get().c;
        console.log(`[poi-search] opened ${dbPath}, ${count.toLocaleString()} POIs indexed`);
        return db;
    } catch (err) {
        console.warn(`[poi-search] failed to open ${dbPath}: ${err.message} — search endpoint will return 503`);
        try { db?.close(); } catch {}
        return null;
    }
}

// Escape an FTS5 MATCH query. FTS5 has its own mini-grammar; the safest
// path for user input is to double-quote each term to force a phrase
// match with no operator interpretation, then AND the terms together.
function buildMatchExpr(query) {
    const terms = query
        .toLowerCase()
        .replace(/[^\p{L}\p{N}\s]/gu, ' ')   // strip punctuation but keep unicode letters/digits
        .split(/\s+/)
        .filter(Boolean)
        .slice(0, 8);                         // hard-cap term count

    if (!terms.length) return null;

    // Wrap each term as a prefix search: `coffee*` matches "coffee", "coffees", etc.
    // Combine with AND (implicit in FTS5).
    return terms.map(t => `"${t}"*`).join(' ');
}

function createSearcher(db) {
    // Prepare once, reuse. Two variants: bbox-constrained vs global.
    const stmts = {
        bbox: db.prepare(`
            SELECT p.id, p.name, p.category, p.subcategory, p.lat, p.lon
            FROM pois_fts f
            JOIN pois       p ON p.id = f.rowid
            JOIN pois_rtree r ON r.id = p.id
            WHERE pois_fts MATCH @match
              AND r.min_lat >= @minLat AND r.max_lat <= @maxLat
              AND r.min_lon >= @minLon AND r.max_lon <= @maxLon
            ORDER BY
              CASE
                WHEN @nearLat IS NULL THEN 0
                ELSE (p.lat - @nearLat)*(p.lat - @nearLat)
                   + (p.lon - @nearLon)*(p.lon - @nearLon)
              END
            LIMIT @limit
        `),
        global: db.prepare(`
            SELECT p.id, p.name, p.category, p.subcategory, p.lat, p.lon
            FROM pois_fts f
            JOIN pois p ON p.id = f.rowid
            WHERE pois_fts MATCH @match
            ORDER BY
              CASE
                WHEN @nearLat IS NULL THEN 0
                ELSE (p.lat - @nearLat)*(p.lat - @nearLat)
                   + (p.lon - @nearLon)*(p.lon - @nearLon)
              END
            LIMIT @limit
        `),
    };

    return function search({ query, bbox, near, limit }) {
        const match = buildMatchExpr(query || '');
        if (!match) return [];

        const lim = Math.min(Math.max(1, Math.floor(limit || DEFAULT_LIMIT)), MAX_LIMIT);

        const params = {
            match,
            nearLat: near?.lat ?? null,
            nearLon: near?.lon ?? null,
            limit:   lim,
        };

        if (bbox) {
            params.minLat = bbox.minLat;
            params.maxLat = bbox.maxLat;
            params.minLon = bbox.minLon;
            params.maxLon = bbox.maxLon;
            return stmts.bbox.all(params);
        }
        return stmts.global.all(params);
    };
}

module.exports = { openIndex, createSearcher };
