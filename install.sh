#!/usr/bin/env bash
# ──────────────────────────────────────────────────────────────
# install.sh — Install Aether Witness and optionally configure autostart
#
# Usage:
#   ./install.sh              # build, install binary, register LaunchAgent
#   ./install.sh --no-agent   # build + install binary only (no autostart)
#   ./install.sh --uninstall  # remove binary + LaunchAgent
#
# Requirements:
#   - macOS 13+ (Ventura or later)
#   - Rust toolchain (rustup.rs)
#   - Accessibility permission (prompted on first run)
# ──────────────────────────────────────────────────────────────

set -euo pipefail

BINARY_NAME="witness"
INSTALL_DIR="${HOME}/.local/bin"
PLIST_LABEL="com.aether.witness"
PLIST_DIR="${HOME}/Library/LaunchAgents"
PLIST_PATH="${PLIST_DIR}/${PLIST_LABEL}.plist"
CONFIG_DIR="${HOME}/.config/aether"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BOLD='\033[1m'
NC='\033[0m' # No Color

info()  { printf "${GREEN}▸${NC} %s\n" "$1"; }
warn()  { printf "${YELLOW}▸${NC} %s\n" "$1"; }
error() { printf "${RED}▸${NC} %s\n" "$1"; }

# ── Uninstall ─────────────────────────────────────────────────
if [[ "${1:-}" == "--uninstall" ]]; then
    info "Uninstalling Aether Witness..."

    if launchctl list 2>/dev/null | grep -q "$PLIST_LABEL"; then
        launchctl bootout "gui/$(id -u)/${PLIST_LABEL}" 2>/dev/null || true
        info "LaunchAgent stopped"
    fi

    [[ -f "$PLIST_PATH" ]] && rm -f "$PLIST_PATH" && info "Removed $PLIST_PATH"
    [[ -f "${INSTALL_DIR}/${BINARY_NAME}" ]] && rm -f "${INSTALL_DIR}/${BINARY_NAME}" && info "Removed ${INSTALL_DIR}/${BINARY_NAME}"

    info "Aether Witness uninstalled. Accessibility permission can be revoked in System Settings."
    exit 0
fi

NO_AGENT=false
[[ "${1:-}" == "--no-agent" ]] && NO_AGENT=true

# ── Preflight checks ─────────────────────────────────────────
if [[ "$(uname)" != "Darwin" ]]; then
    error "Aether Witness requires macOS. Aborting."
    exit 1
fi

if ! command -v cargo &>/dev/null; then
    error "Rust toolchain not found. Install it: https://rustup.rs"
    exit 1
fi

# ── Build ─────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
info "Building Aether Witness (release)..."
cd "$SCRIPT_DIR"
cargo build --release

# ── Install binary ────────────────────────────────────────────
mkdir -p "$INSTALL_DIR"
cp "target/release/${BINARY_NAME}" "${INSTALL_DIR}/${BINARY_NAME}"
chmod +x "${INSTALL_DIR}/${BINARY_NAME}"
info "Installed: ${INSTALL_DIR}/${BINARY_NAME}"

# Ensure ~/.local/bin is on PATH
if ! echo "$PATH" | tr ':' '\n' | grep -q "${INSTALL_DIR}"; then
    warn "${INSTALL_DIR} is not on your PATH."
    warn "Add this to your shell profile (~/.zshrc or ~/.bashrc):"
    printf "  ${BOLD}export PATH=\"\${HOME}/.local/bin:\${PATH}\"${NC}\n"
fi

# ── Config directory ──────────────────────────────────────────
mkdir -p "$CONFIG_DIR"

# Generate a token if one doesn't already exist
TOKEN_FILE="${CONFIG_DIR}/token"
if [[ ! -f "$TOKEN_FILE" ]]; then
    # Generate a random 32-char hex token
    TOKEN=$(openssl rand -hex 16)
    echo "$TOKEN" > "$TOKEN_FILE"
    chmod 600 "$TOKEN_FILE"
    TOKEN_PREFIX="${TOKEN:0:4}"
    info "Generated auth token: ${CONFIG_DIR}/token (${TOKEN_PREFIX}…)"
    info "  Read it:  cat ~/.config/aether/token"
    info "  Connect:  AETHER_TOKEN=\"\$(cat ~/.config/aether/token)\" websocat ws://127.0.0.1:9999/stream"
else
    TOKEN=$(cat "$TOKEN_FILE")
    info "Using existing auth token from ${CONFIG_DIR}/token"
fi

# ── LaunchAgent ───────────────────────────────────────────────
if [[ "$NO_AGENT" == false ]]; then
    mkdir -p "$PLIST_DIR"

    # Stop existing agent if running
    if launchctl list 2>/dev/null | grep -q "$PLIST_LABEL"; then
        launchctl bootout "gui/$(id -u)/${PLIST_LABEL}" 2>/dev/null || true
        info "Stopped existing LaunchAgent"
    fi

    cat > "$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${PLIST_LABEL}</string>

    <key>ProgramArguments</key>
    <array>
        <string>${INSTALL_DIR}/${BINARY_NAME}</string>
    </array>

    <key>EnvironmentVariables</key>
    <dict>
        <key>AETHER_TOKEN</key>
        <string>${TOKEN}</string>
        <key>RUST_LOG</key>
        <string>info</string>
    </dict>

    <key>RunAtLoad</key>
    <true/>

    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>

    <key>StandardOutPath</key>
    <string>${HOME}/Library/Logs/witness.log</string>
    <key>StandardErrorPath</key>
    <string>${HOME}/Library/Logs/witness.log</string>

    <key>ThrottleInterval</key>
    <integer>5</integer>

    <key>ProcessType</key>
    <string>Background</string>
</dict>
</plist>
PLIST

    # Load the agent
    launchctl bootstrap "gui/$(id -u)" "$PLIST_PATH"
    info "LaunchAgent installed and started"
    info "  Plist:  ${PLIST_PATH}"
    info "  Logs:   ~/Library/Logs/witness.log"
fi

# ── MCP Server (optional) ────────────────────────────────────
MCP_DIR="${SCRIPT_DIR}/aether-mcp"
MCP_BUILT=false

if [[ -d "$MCP_DIR" ]] && command -v node &>/dev/null && command -v npm &>/dev/null; then
    info "Building MCP server..."
    cd "$MCP_DIR"
    npm install --silent 2>/dev/null
    npm run build --silent 2>/dev/null
    if [[ -f "${MCP_DIR}/dist/index.js" ]]; then
        MCP_BUILT=true
        info "MCP server built: ${MCP_DIR}/dist/index.js"
    else
        warn "MCP build failed — skipping (not required for core Aether Witness)"
    fi
    cd "$SCRIPT_DIR"
else
    if [[ -d "$MCP_DIR" ]]; then
        warn "Node.js not found — skipping MCP server build."
        warn "Install Node.js 20+ to use Aether Witness with Claude Code / Cursor."
    fi
fi

# ── Doctor ────────────────────────────────────────────────────
info ""
info "Running diagnostics..."
echo ""
AETHER_TOKEN="$TOKEN" "${INSTALL_DIR}/${BINARY_NAME}" --doctor
echo ""

# ── Summary ───────────────────────────────────────────────────
printf "\n${GREEN}${BOLD}Aether Witness installed successfully.${NC}\n\n"
printf "  Binary:    ${INSTALL_DIR}/${BINARY_NAME}\n"
printf "  Token:     ${CONFIG_DIR}/token\n"
printf "  Stream:    ws://127.0.0.1:9999/stream\n"
if [[ "$NO_AGENT" == false ]]; then
    printf "  Autostart: LaunchAgent (runs on login)\n"
    printf "  Logs:      ~/Library/Logs/witness.log\n"
fi
printf "\n"
printf "  Connect:   websocat -H \"Authorization: Bearer \$(cat ~/.config/aether/token)\" ws://127.0.0.1:9999/stream\n"
printf "  Health:    curl -H \"Authorization: Bearer \$(cat ~/.config/aether/token)\" http://127.0.0.1:9999/health\n"
printf "  Uninstall: ./install.sh --uninstall\n"
printf "\n"

# ── MCP registration hints ───────────────────────────────────
if [[ "$MCP_BUILT" == true ]]; then
    printf "${BOLD}  MCP Integration:${NC}\n\n"
    printf "  Claude Code:\n"
    printf "    claude mcp add --transport stdio --env AETHER_TOKEN=\"\$(cat ~/.config/aether/token)\" aether-witness -- node %s/dist/index.js\n\n" "$MCP_DIR"
    printf "  Cursor (add to mcp.json):\n"
    printf '    {"mcpServers":{"aether-witness":{"type":"stdio","command":"node","args":["%s/dist/index.js"],"env":{"AETHER_TOKEN":"YOUR_TOKEN_HERE"}}}}\n' "$MCP_DIR"
    printf "    (replace YOUR_TOKEN_HERE with: cat ~/.config/aether/token)\n"
    printf "\n"
fi

if [[ "$NO_AGENT" == false ]]; then
    info "Aether Witness is running. Grant Accessibility permission if prompted."
else
    info "Run manually: AETHER_TOKEN=\"\$(cat ~/.config/aether/token)\" witness"
fi
