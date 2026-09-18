#!/usr/bin/env bash
# Install the pinned Node.js release locally for JavaScript Forgejo Actions.
# Run as the Forgejo Runner user; no administrator privileges are required.
set -Eeuo pipefail

# Update NODE_VERSION and NODE_URL together when changing releases.
NODE_VERSION="24.20.0"
NODE_URL="https://nodejs.org/dist/v24.20.0/node-v24.20.0-linux-x64.tar.xz"
NODE_ARCHIVE="node-v${NODE_VERSION}-linux-x64.tar.xz"
NODE_ROOT="$HOME/.local/node"
NODE_DIR="$NODE_ROOT/node-v${NODE_VERSION}-linux-x64"
LOCAL_BIN="$HOME/.local/bin"
CACHE_DIR="$HOME/.cache/forgejo-node"
CHECKSUMS_URL="https://nodejs.org/dist/v${NODE_VERSION}/SHASUMS256.txt"

log() { printf '[node] %s\n' "$*"; }
fail() { printf '[node] ERROR: %s\n' "$*" >&2; exit 1; }
require_command() { command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1"; }

# Validate the execution environment
[[ "$EUID" -ne 0 ]] || fail "Run this script as the Forgejo Runner user, not root."
[[ "$(uname -m)" == "x86_64" ]] || fail "This script is for x86_64 servers."
require_command curl
require_command sha256sum
require_command tar
require_command awk
require_command grep

# Prepare local installation and cache directories
mkdir -p "$CACHE_DIR" "$NODE_ROOT" "$LOCAL_BIN"
chmod 700 "$CACHE_DIR" "$NODE_ROOT"
archive="$CACHE_DIR/$NODE_ARCHIVE"
checksums="$CACHE_DIR/SHASUMS256.txt"

# Download
if [[ ! -s "$archive" ]]; then
    log "Downloading Node.js ${NODE_VERSION}..."
    curl --fail --location --proto '=https' --tlsv1.2 --retry 3 \
        --output "$archive.new" "$NODE_URL"
    mv -f "$archive.new" "$archive"
else
    log "Using cached Node.js archive: $archive"
fi

if [[ ! -s "$checksums" ]]; then
    curl --fail --location --proto '=https' --tlsv1.2 --retry 3 \
        --output "$checksums.new" "$CHECKSUMS_URL"
    mv -f "$checksums.new" "$checksums"
fi

# Validate checksum
checksum="$(awk -v file="$NODE_ARCHIVE" '$2 == file { print $1; exit }' "$checksums")"
[[ "$checksum" =~ ^[[:xdigit:]]{64}$ ]] || fail "Checksum not found for $NODE_ARCHIVE"
printf '%s  %s\n' "$checksum" "$archive" | sha256sum -c - >/dev/null \
    || fail "Node.js checksum verification failed"

# Extract .tar.xz file
if [[ ! -x "$NODE_DIR/bin/node" ]]; then
    log "Extracting Node.js ${NODE_VERSION}..."
    rm -rf "$NODE_DIR"
    tar -xJf "$archive" -C "$NODE_ROOT"
fi

# Install user-local command links
[[ -x "$NODE_DIR/bin/node" ]] || fail "Node.js installation failed"
ln -sfn "$NODE_DIR/bin/node" "$LOCAL_BIN/node"
ln -sfn "$NODE_DIR/bin/npm" "$LOCAL_BIN/npm"
ln -sfn "$NODE_DIR/bin/npx" "$LOCAL_BIN/npx"

# Configure the interactive shell PATH
path_line="export PATH=\"\$HOME/.local/bin:\$PATH\""
if [[ ! -f "$HOME/.bashrc" ]] || ! grep -Fqx "$path_line" "$HOME/.bashrc"; then
    printf '\n# Local Node.js and user programs\n%s\n' "$path_line" >>"$HOME/.bashrc"
fi

log "Installed Node.js: $("$LOCAL_BIN/node" --version)"
log "Run 'source ~/.bashrc' or open a new shell before starting the runner."
