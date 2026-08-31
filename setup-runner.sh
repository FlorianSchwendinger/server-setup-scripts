#!/usr/bin/env bash
# Install and configure Forgejo Runner for native host execution.
# Run as the runner Unix user. No administrator privileges are required.
set -Eeuo pipefail

# Update these values together when changing the runner release.
RUNNER_VERSION="13.0.0"
RUNNER_URL="https://code.forgejo.org/forgejo/runner/releases/download/v13.0.0/forgejo-runner-13.0.0-linux-amd64"
RUNNER_ASSET="forgejo-runner-${RUNNER_VERSION}-linux-amd64"

FORGEJO_URL="${FORGEJO_URL:-http://127.0.0.1:3000/}"
FORGEJO_RUNNER_UUID="${FORGEJO_RUNNER_UUID:-}"
FORGEJO_RUNNER_TOKEN="${FORGEJO_RUNNER_TOKEN:-}"
RUNNER_HOME="${FORGEJO_RUNNER_HOME:-$HOME/.local/share/forgejo-runner}"
RUNNER_CONFIG="${FORGEJO_RUNNER_CONFIG:-$RUNNER_HOME/config.yml}"
RUNNER_BINARY="${FORGEJO_RUNNER_BINARY:-$RUNNER_HOME/forgejo-runner}"
RUNNER_SERVICE="${FORGEJO_RUNNER_SERVICE:-$HOME/.config/systemd/user/forgejo-runner.service}"
RUNNER_LABEL="native:host"
CACHE_DIR="$RUNNER_HOME/downloads"
SIGNING_KEY="EB114F5E6C0DC2BCDD183550A4B61A2DC5923710"
SIGNING_KEY_URL="https://openpgpkey.forgejo.org/.well-known/openpgpkey/forgejo.org/hu/dj3498u4hyyarh35rkjfnghbjxug6b19"

log() { printf '[forgejo-runner] %s\n' "$*"; }
fail() { printf '[forgejo-runner] ERROR: %s\n' "$*" >&2; exit 1; }
require_command() { command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1"; }

# Validate the execution environment
[[ "$EUID" -ne 0 ]] || fail "Run this script as the runner Unix user, not root."
[[ "$(uname -m)" == "x86_64" ]] || fail "This script is for x86_64 servers."
[[ -n "$FORGEJO_RUNNER_UUID" ]] || fail "Set FORGEJO_RUNNER_UUID from the Forgejo runner creation page."
[[ -n "$FORGEJO_RUNNER_TOKEN" ]] || fail "Set FORGEJO_RUNNER_TOKEN from the Forgejo runner creation page."
require_command curl
require_command gpg
require_command awk
require_command install
require_command timeout

# Prepare local directories
mkdir -p "$RUNNER_HOME" "$CACHE_DIR" "$(dirname "$RUNNER_SERVICE")"
chmod 700 "$RUNNER_HOME" "$CACHE_DIR"
archive="$CACHE_DIR/$RUNNER_ASSET"
signature="$archive.asc"
workdir="$(mktemp -d)"
gpg_home="$workdir/gnupg"
trap 'gpgconf --homedir "$gpg_home" --kill all >/dev/null 2>&1 || true; rm -rf "$workdir"' EXIT

# Download
if [[ ! -s "$archive" ]]; then
    log "Downloading Forgejo Runner ${RUNNER_VERSION}..."
    curl --fail --location --proto '=https' --tlsv1.2 --retry 3 \
        --output "$archive.new" "$RUNNER_URL"
    chmod 0755 "$archive.new"
    mv -f "$archive.new" "$archive"
else
    log "Using cached runner: $archive"
fi

if [[ ! -s "$signature" ]]; then
    curl --fail --location --proto '=https' --tlsv1.2 --retry 3 \
        --output "$signature.new" "${RUNNER_URL}.asc"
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
    || fail "Runner signature was not made by the pinned Forgejo key."

# Install the verified binary
if [[ ! -x "$RUNNER_BINARY" ]]; then
    install -m 0755 "$archive" "$RUNNER_BINARY"
fi
"$RUNNER_BINARY" -v >/dev/null 2>&1 || fail "Forgejo Runner cannot execute."

# Create or validate the runner configuration
if [[ ! -f "$RUNNER_CONFIG" ]]; then
    log "Creating $RUNNER_CONFIG"
    (
        umask 077
        cat >"$RUNNER_CONFIG" <<EOF
runner:
  capacity: 1
  labels:
    - ${RUNNER_LABEL}

server:
  connections:
    forgejo:
      url: ${FORGEJO_URL}
      uuid: ${FORGEJO_RUNNER_UUID}
      token: ${FORGEJO_RUNNER_TOKEN}
EOF
    )
else
    awk '/^[[:space:]]*capacity:[[:space:]]*1[[:space:]]*$/ { found=1 } END { exit !found }' "$RUNNER_CONFIG" \
        || fail "Runner configuration must set capacity: 1."
    awk '/^[[:space:]]*-[[:space:]]+native:host[[:space:]]*$/ { found=1 } END { exit !found }' "$RUNNER_CONFIG" \
        || fail "Runner configuration must define the native:host label."
    awk '/^    forgejo:[[:space:]]*$/ { found=1 } END { exit !found }' "$RUNNER_CONFIG" \
        || fail "Runner configuration must contain server.connections.forgejo."
    log "Using existing runner configuration: $RUNNER_CONFIG"
fi
chmod 600 "$RUNNER_CONFIG"

# Validate native execution and the Forgejo connection
log "Validating native host execution support..."
probe_log="$workdir/probe.log"
set +e
(
    cd "$RUNNER_HOME"
    exec timeout --signal=TERM 5 "$RUNNER_BINARY" daemon -c "$RUNNER_CONFIG"
) >"$probe_log" 2>&1
probe_status=$?
set -e
if [[ "$probe_status" -ne 124 && "$probe_status" -ne 143 ]]; then
    printf '%s\n' "$(<"$probe_log")" >&2
    fail "Forgejo Runner rejected the native host configuration or connection."
fi

# Install a user systemd service when available
if command -v systemctl >/dev/null 2>&1 && systemctl --user show-environment >/dev/null 2>&1; then
    log "Installing user systemd service"
    (
        umask 077
        cat >"$RUNNER_SERVICE" <<EOF
[Unit]
Description=Forgejo Runner (native host execution)

[Service]
Type=simple
Environment=PATH=${HOME}/.local/bin:${HOME}/bin:/usr/local/bin:/usr/bin:/bin
WorkingDirectory=${RUNNER_HOME}
ExecStart=${RUNNER_BINARY} daemon -c ${RUNNER_CONFIG}
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
EOF
    )
    systemctl --user daemon-reload
    systemctl --user enable --now forgejo-runner.service
    log "Runner started as a user systemd service."
else
    log "User systemd is unavailable; start the runner manually:"
    log "  $RUNNER_BINARY daemon -c $RUNNER_CONFIG"
fi

# Security reminder
cat <<EOF
[forgejo-runner] Native host runner configured.
[forgejo-runner] Workflow label: runs-on: native
[forgejo-runner] Capacity: 1
[forgejo-runner] Use only trusted repositories.
[forgejo-runner] Do not allow untrusted pull requests to run here.
[forgejo-runner] Workflows must not use sudo; use Forgejo secrets for credentials.
EOF
