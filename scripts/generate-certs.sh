#!/bin/bash
# UnoQ example — self-signed TLS certificate generator.
#
# Adapted from TrailCurrent Headwaters. Creates a long-lived CA + a
# server cert signed by it, with SANs covering:
#   • the hostname you set as TLS_CERT_HOSTNAME (in .env)
#   • 127.0.0.1 and ::1
#   • every non-loopback IPv4 address on your dev machine at generation time
#
# Why bother with HTTPS for a demo? Safari refuses to install a PWA to
# home screen "as standalone" unless the origin is https. On iPad /
# iPhone that's the whole point of the UnoQ map — a full-screen dashboard
# — so we serve HTTPS. Uses a self-signed CA because a dev-lab-facing
# device shouldn't be publicly reachable to get a Let's Encrypt cert.
#
# The CA cert (data/keys/ca.crt) is what you install on each device once,
# to trust the whole chain. Server certs regenerate every ~2 years; the
# CA stays valid for 10.

set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
ENV_FILE="$PROJECT_ROOT/.env"
KEYS_DIR="$PROJECT_ROOT/data/keys"

CA_VALIDITY_DAYS=3650      # 10 years for CA (install once, trust forever)
SERVER_VALIDITY_DAYS=825   # Apple max for server certs; re-run this script
                           # every ~2 years — the same CA re-signs the new
                           # server cert, so devices stay trusted.

info()    { echo "  $*"; }
success() { echo "  ✓ $*"; }
warn()    { echo "  ⚠ $*" >&2; }
error()   { echo "  ✗ $*" >&2; }

# ---------------------------------------------------------------------------
# Pre-flight
# ---------------------------------------------------------------------------
if ! command -v openssl >/dev/null 2>&1; then
    error "openssl not on PATH — install it and retry"; exit 1
fi

if [ ! -f "$ENV_FILE" ]; then
    warn ".env not found at $ENV_FILE"
    warn "copy .env.example → .env and set TLS_CERT_HOSTNAME before rerunning"
    exit 1
fi

HOSTNAME=$(grep -E '^TLS_CERT_HOSTNAME=' "$ENV_FILE" | cut -d= -f2- | tr -d ' "')
if [ -z "$HOSTNAME" ]; then
    error "TLS_CERT_HOSTNAME not set in .env — pick something like 'unoq.local'"
    exit 1
fi

mkdir -p "$KEYS_DIR"

# ---------------------------------------------------------------------------
# Build SAN list — hostname + loopback + every local IP we can detect
# ---------------------------------------------------------------------------
SAN_LIST="DNS:${HOSTNAME},DNS:localhost,IP:127.0.0.1,IP:::1"

detect_ips() {
    if command -v hostname >/dev/null 2>&1; then
        hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^[0-9]+\.' | grep -v '^127\.' || true
    fi
}
for ip in $(detect_ips); do
    SAN_LIST="${SAN_LIST},IP:${ip}"
    success "included local IP in cert: ${ip}"
done

# EXTRA_IPS env var — comma-separated additional IPs to include, e.g. the
# Uno Q's Wi-Fi address. Useful when the dev laptop and the target device
# are on different subnets.
if [ -n "${EXTRA_IPS:-}" ]; then
    IFS=',' read -ra _extra <<<"$EXTRA_IPS"
    for ip in "${_extra[@]}"; do
        ip="$(echo "$ip" | tr -d ' ')"
        [ -z "$ip" ] && continue
        SAN_LIST="${SAN_LIST},IP:${ip}"
        success "included EXTRA_IPS IP in cert: ${ip}"
    done
fi

# EXTRA_DNS env var — comma-separated additional DNS names to include
# in the SAN list. Also picked up from .env, so having e.g.
# EXTRA_DNS=unoq.local means both trailcurrentunoq.local and unoq.local
# resolve to the same cert without a warning.
EXTRA_DNS_FROM_ENV="$(grep -E '^EXTRA_DNS=' "$ENV_FILE" 2>/dev/null | cut -d= -f2- | tr -d ' "')"
EXTRA_DNS="${EXTRA_DNS:-$EXTRA_DNS_FROM_ENV}"
if [ -n "${EXTRA_DNS:-}" ]; then
    IFS=',' read -ra _extra <<<"$EXTRA_DNS"
    for dn in "${_extra[@]}"; do
        dn="$(echo "$dn" | tr -d ' ')"
        [ -z "$dn" ] && continue
        SAN_LIST="${SAN_LIST},DNS:${dn}"
        success "included EXTRA_DNS DNS in cert: ${dn}"
    done
fi

echo
info "hostname (CN) : ${HOSTNAME}"
info "SANs          : ${SAN_LIST}"
echo

# ---------------------------------------------------------------------------
# Backup any existing cert/key so re-runs don't stomp silently
# ---------------------------------------------------------------------------
if [ -f "$KEYS_DIR/server.crt" ]; then
    BACKUP="$KEYS_DIR/backup_$(date +%Y%m%d_%H%M%S)"
    mkdir -p "$BACKUP"
    cp "$KEYS_DIR"/*.{crt,key,pem} "$BACKUP/" 2>/dev/null || true
    success "backed up existing certs to $BACKUP"
fi

# ---------------------------------------------------------------------------
# CA — one-time, reused across every server cert regeneration
# ---------------------------------------------------------------------------
if [ ! -f "$KEYS_DIR/ca.key" ]; then
    info "generating CA key..."
    openssl genrsa -out "$KEYS_DIR/ca.key" 2048 2>/dev/null
    chmod 644 "$KEYS_DIR/ca.key"
    success "CA key created"
else
    info "reusing existing CA key"
fi

if [ ! -f "$KEYS_DIR/ca.crt" ]; then
    info "generating CA cert..."
    cat > "$KEYS_DIR/_ca.cnf" <<'CAEOF'
[req]
distinguished_name = req_dn
x509_extensions = v3_ca
prompt = no

[req_dn]
C  = US
ST = State
L  = City
O  = TrailCurrent Uno Q Example
OU = Engineering
CN = UnoQ-Example-CA

[v3_ca]
basicConstraints        = critical, CA:true
keyUsage                = critical, keyCertSign, cRLSign
subjectKeyIdentifier    = hash
CAEOF
    openssl req -new -x509 -days ${CA_VALIDITY_DAYS} \
        -key    "$KEYS_DIR/ca.key" \
        -out    "$KEYS_DIR/ca.crt" \
        -config "$KEYS_DIR/_ca.cnf" >/dev/null 2>&1 || { error "CA cert failed"; rm -f "$KEYS_DIR/_ca.cnf"; exit 1; }
    chmod 644 "$KEYS_DIR/ca.crt"
    cp "$KEYS_DIR/ca.crt" "$KEYS_DIR/ca.pem"
    rm -f "$KEYS_DIR/_ca.cnf"
    success "CA cert created (valid ${CA_VALIDITY_DAYS} days)"
else
    info "reusing existing CA cert — devices stay trusted"
fi

# ---------------------------------------------------------------------------
# Server key + cert
# ---------------------------------------------------------------------------
info "generating server key..."
openssl genrsa -out "$KEYS_DIR/server.key" 2048 2>/dev/null
chmod 644 "$KEYS_DIR/server.key"

info "generating server cert (valid ${SERVER_VALIDITY_DAYS} days)..."
cat > "$KEYS_DIR/_srv.cnf" <<SRVEOF
[req]
distinguished_name = req_dn
req_extensions     = v3_server
prompt             = no

[req_dn]
C  = US
ST = State
L  = City
O  = TrailCurrent Uno Q Example
OU = Engineering
CN = ${HOSTNAME}

[v3_server]
basicConstraints   = critical, CA:false
keyUsage           = critical, digitalSignature, keyEncipherment
extendedKeyUsage   = serverAuth
subjectAltName     = ${SAN_LIST}
SRVEOF

openssl req -new \
    -key    "$KEYS_DIR/server.key" \
    -out    "$KEYS_DIR/server.csr" \
    -config "$KEYS_DIR/_srv.cnf" >/dev/null 2>&1 || { error "CSR failed"; rm -f "$KEYS_DIR/_srv.cnf"; exit 1; }

openssl x509 -req -days ${SERVER_VALIDITY_DAYS} \
    -in       "$KEYS_DIR/server.csr" \
    -CA       "$KEYS_DIR/ca.crt" \
    -CAkey    "$KEYS_DIR/ca.key" \
    -CAcreateserial \
    -out      "$KEYS_DIR/server.crt" \
    -extfile  "$KEYS_DIR/_srv.cnf" \
    -extensions v3_server >/dev/null 2>&1 || { error "signing failed"; rm -f "$KEYS_DIR/_srv.cnf"; exit 1; }

chmod 644 "$KEYS_DIR/server.crt"
rm -f "$KEYS_DIR/_srv.cnf" "$KEYS_DIR/server.csr" "$KEYS_DIR/ca.srl"

echo
success "done. Files in $KEYS_DIR:"
ls -la "$KEYS_DIR" | grep -E '\.(crt|key|pem)$' | sed 's/^/    /'
echo
info "Next steps:"
info "  1. Install $KEYS_DIR/ca.crt on each device that will access the map"
info "     (iOS: mail the file to yourself, tap → Settings → Profile → Install"
info "      → Settings → General → About → Certificate Trust Settings)"
info "  2. Deploy: MBTILES_PATH=/mnt/unoq-sd/tiles/map.mbtiles \\"
info "                UNOQ_HOST=arduino@\${UNOQ_IP} ./scripts/deploy-to-unoq.sh"
info "  3. Browse to https://${HOSTNAME}/ or https://<uno-q-ip>/"
