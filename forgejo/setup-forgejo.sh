#!/usr/bin/env bash
# Install and run Forgejo as the current, non-privileged user on RHEL 8.
set -Eeuo pipefail

# Update these values together when changing releases.
FORGEJO_VERSION="15.0.7"
FORGEJO_URL="https://code.forgejo.org/forgejo/forgejo/releases/download/v15.0.7/forgejo-15.0.7-linux-amd64"
FORGEJO_ASSET="forgejo-${FORGEJO_VERSION}-linux-amd64"

FORGEJO_HOST="${FORGEJO_HOST:-127.0.0.1}"
FORGEJO_PORT="${FORGEJO_PORT:-3000}"
FORGEJO_ROOT_URL="${FORGEJO_ROOT_URL:-http://${FORGEJO_HOST}:${FORGEJO_PORT}/}"
FORGEJO_DIR="${FORGEJO_DIR:-$HOME/forgejo}"
FORGEJO_DATA="${FORGEJO_DATA:-$HOME/.local/share/forgejo}"
FORGEJO_CONFIG="${FORGEJO_CONFIG:-$HOME/.config/forgejo/app.ini}"
FORGEJO_SERVICE="${FORGEJO_SERVICE:-$HOME/.config/systemd/user/forgejo.service}"
FORGEJO_USER="$(id -un)"
FORGEJO_ADMIN_USER="${FORGEJO_ADMIN_USER:-forgejo-admin}"
FORGEJO_ADMIN_EMAIL="${FORGEJO_ADMIN_EMAIL:-admin@example.invalid}"
CACHE_DIR="$FORGEJO_DIR/downloads"
SIGNING_KEY="EB114F5E6C0DC2BCDD183550A4B61A2DC5923710"
SIGNING_KEY_URL="https://openpgpkey.forgejo.org/.well-known/openpgpkey/forgejo.org/hu/dj3498u4hyyarh35rkjfnghbjxug6b19"

log() { printf '[forgejo] %s\n' "$*"; }
fail() { printf '[forgejo] ERROR: %s\n' "$*" >&2; exit 1; }
require_command() { command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1"; }

# Validate the execution environment
[[ "$EUID" -ne 0 ]] || fail "Run this script as the Forgejo user, not root."
[[ "$(uname -m)" == "x86_64" ]] || fail "This script is for x86_64 servers."
require_command curl
require_command gpg
require_command git
require_command awk
require_command install
require_command timeout

# Prepare directories
mkdir -p "$FORGEJO_DIR" "$CACHE_DIR" "$FORGEJO_DATA" \
    "$(dirname "$FORGEJO_CONFIG")" "$(dirname "$FORGEJO_SERVICE")"
chmod 700 "$FORGEJO_DIR" "$CACHE_DIR" "$FORGEJO_DATA"
archive="$CACHE_DIR/$FORGEJO_ASSET"
signature="$archive.asc"
workdir="$(mktemp -d)"
gpg_home="$workdir/gnupg"
trap 'gpgconf --homedir "$gpg_home" --kill all >/dev/null 2>&1 || true; rm -rf "$workdir"' EXIT

# Download
if [[ ! -s "$archive" ]]; then
    log "Downloading Forgejo ${FORGEJO_VERSION}..."
    curl --fail --location --proto '=https' --tlsv1.2 --retry 3 \
        --output "$archive.new" "$FORGEJO_URL"
    chmod 0755 "$archive.new"
    mv -f "$archive.new" "$archive"
else
    log "Using cached Forgejo binary: $archive"
fi
if [[ ! -s "$signature" ]]; then
    curl --fail --location --proto '=https' --tlsv1.2 --retry 3 \
        --output "$signature.new" "${FORGEJO_URL}.asc"
    mv -f "$signature.new" "$signature"
fi

# Validate the GPG signature
curl --fail --location --proto '=https' --tlsv1.2 --retry 3 \
    --output "$workdir/forgejo-key.asc" "$SIGNING_KEY_URL"
mkdir -m 700 "$gpg_home"
gpg --batch --homedir "$gpg_home" --import "$workdir/forgejo-key.asc" >/dev/null 2>&1
status="$(gpg --batch --homedir "$gpg_home" --status-fd 1 \
    --verify "$signature" "$archive" 2>/dev/null || true)"
printf '%s\n' "$status" | awk -v key="$SIGNING_KEY" \
    '$1 == "[GNUPG:]" && $2 == "VALIDSIG" && ($3 == key || $12 == key) { found=1 } END { exit !found }' \
    || fail "Forgejo signature was not made by the pinned Forgejo key."

# Install the verified binary
binary="$FORGEJO_DIR/forgejo"
if [[ ! -x "$binary" ]]; then
    install -m 0755 "$archive" "$binary"
fi
"$binary" -v >/dev/null 2>&1 || fail "Forgejo binary cannot execute."

# Create the SQLite configuration
if [[ ! -f "$FORGEJO_CONFIG" ]]; then
    log "Creating $FORGEJO_CONFIG"
    (
        umask 077
        cat >"$FORGEJO_CONFIG" <<EOF
APP_NAME = Forgejo
RUN_USER = ${FORGEJO_USER}
RUN_MODE = prod

[server]
PROTOCOL = http
HTTP_ADDR = ${FORGEJO_HOST}
HTTP_PORT = ${FORGEJO_PORT}
ROOT_URL = ${FORGEJO_ROOT_URL}
APP_DATA_PATH = ${FORGEJO_DATA}
DISABLE_SSH = true

[database]
DB_TYPE = sqlite3
PATH = ${FORGEJO_DATA}/forgejo.db

[repository]
ROOT = ${FORGEJO_DATA}/repositories

[log]
MODE = console
LEVEL = Info

[service]
DISABLE_REGISTRATION = true
REQUIRE_SIGNIN_VIEW = false

[security]
INSTALL_LOCK = true
EOF
    )
else
    log "Using existing configuration: $FORGEJO_CONFIG"
fi
mkdir -p "$FORGEJO_DATA/repositories" "$FORGEJO_DATA/attachments" \
    "$FORGEJO_DATA/avatars" "$FORGEJO_DATA/lfs"
chmod 600 "$FORGEJO_CONFIG"

# Initialize the database and create the first administrator
log "Migrating the database..."
"$binary" migrate --config "$FORGEJO_CONFIG"
users="$($binary admin user list --config "$FORGEJO_CONFIG" 2>/dev/null || true)"
if ! printf '%s\n' "$users" | awk 'NR > 1 && $0 !~ /^[[:space:]-]+$/ && NF > 0 { found=1 } END { exit !found }'; then
    log "Creating administrator account '$FORGEJO_ADMIN_USER'..."
    admin_args=(admin user create --config "$FORGEJO_CONFIG" --admin \
        --username "$FORGEJO_ADMIN_USER" --email "$FORGEJO_ADMIN_EMAIL")
    if [[ -n "${FORGEJO_ADMIN_PASSWORD:-}" ]]; then
        admin_args+=(--password "$FORGEJO_ADMIN_PASSWORD")
    else
        admin_args+=(--random-password)
        log "Save the generated password printed below."
    fi
    "$binary" "${admin_args[@]}"
else
    log "An administrator already exists; skipping account creation."
fi

# Start Forgejo
if command -v systemctl >/dev/null 2>&1 && systemctl --user show-environment >/dev/null 2>&1; then
    if command -v loginctl >/dev/null 2>&1; then
        loginctl enable-linger "$FORGEJO_USER" 2>/dev/null \
            || log "WARNING: user lingering could not be enabled."
    fi
    (
        umask 077
        cat >"$FORGEJO_SERVICE" <<EOF
[Unit]
Description=Forgejo Git hosting service

[Service]
Type=simple
Environment=PATH=${HOME}/.local/bin:${HOME}/bin:/usr/local/bin:/usr/bin:/bin
WorkingDirectory=${FORGEJO_DATA}
ExecStart=${binary} web --config ${FORGEJO_CONFIG}
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
EOF
    )
    systemctl --user daemon-reload
    systemctl --user enable --now forgejo.service
else
    log "User systemd is unavailable; starting Forgejo manually."
    nohup "$binary" web --config "$FORGEJO_CONFIG" \
        >>"$FORGEJO_DATA/forgejo.log" 2>&1 &
fi

# Confirm that Forgejo is ready
health_url="${FORGEJO_ROOT_URL%/}/api/healthz"
ready=0
for _ in $(seq 1 30); do
    if curl --fail --silent --output /dev/null "$health_url"; then
        ready=1
        break
    fi
    sleep 1
done
[[ "$ready" -eq 1 ]] || fail "Forgejo did not become healthy; inspect the service log."

log "Forgejo ${FORGEJO_VERSION} is ready at ${FORGEJO_ROOT_URL}"
log "Data: ${FORGEJO_DATA}"
log "Config: ${FORGEJO_CONFIG}"
