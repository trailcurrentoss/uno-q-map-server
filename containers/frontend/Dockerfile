# UnoQ example — static PWA served by nginx.
#
# MapLibre GL is pulled from npm at image-build time and dropped into
# /libs/maplibre so the runtime image needs no network access.
FROM node:20-alpine AS maplibre
RUN mkdir -p /maplibre && cd /maplibre && \
    npm init -y >/dev/null && \
    npm install maplibre-gl@4.7.1 >/dev/null && \
    cp node_modules/maplibre-gl/dist/maplibre-gl.js  maplibre-gl.js && \
    cp node_modules/maplibre-gl/dist/maplibre-gl.css maplibre-gl.css

FROM nginx:alpine
COPY nginx.conf /etc/nginx/nginx.conf
COPY public     /usr/share/nginx/html
COPY --from=maplibre /maplibre/maplibre-gl.js  /usr/share/nginx/html/libs/maplibre/
COPY --from=maplibre /maplibre/maplibre-gl.css /usr/share/nginx/html/libs/maplibre/

EXPOSE 80 443
CMD ["nginx", "-g", "daemon off;"]
