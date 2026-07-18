# Backend Dockerfile — multi-stage so the native better-sqlite3 addon
# builds against Python + g++ at image-build time without those tools
# ending up in the final runtime image.

FROM node:20-alpine AS builder
WORKDIR /app

# Native-addon build deps. better-sqlite3 compiles a small C++ module
# via node-gyp; on Alpine we need the toolchain.
RUN apk add --no-cache python3 make g++ linux-headers

COPY package.json ./
RUN npm install --omit=dev --build-from-source

# Runtime stage — just Node + the compiled node_modules.
FROM node:20-alpine
WORKDIR /app
COPY --from=builder /app/node_modules ./node_modules
COPY package.json ./
COPY src ./src

EXPOSE 3000
CMD ["node", "src/index.js"]
