# UnoQ example — MapLibre vector-tile server (tileserver-gl)
#
# Serves a single 3D dark style backed by an .mbtiles file that is
# bind-mounted from the host at /data/tiles/map.mbtiles. On the Uno Q
# that mount point resolves to a file on the microSD card so the map
# data lives on external storage, not the 10 GB eMMC root partition.
FROM maptiler/tileserver-gl:latest

COPY config.json    /config.json
COPY styles         /data/styles
COPY fonts          /data/fonts
COPY sprites        /data/sprites

# Base image's default healthcheck hardcodes port 8080; we serve on 80.
COPY healthcheck.js /usr/src/app/src/healthcheck.js

EXPOSE 80

CMD ["--config", "/config.json", "-p", "80"]
