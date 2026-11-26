#!/bin/bash
# Shared configuration for PrivateRelayFix. Sourced by the other scripts.
#
# Paths
SELF="${SELF:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
INSTALL_DIR="${INSTALL_DIR:-$HOME/Library/Application Support/PrivateRelayFix}"
GOOD="$INSTALL_DIR/good.plist"
LOG="$INSTALL_DIR/fix.log"
TIERS_BIN="$INSTALL_DIR/nsp-tiers"
AGENT_LABEL="local.privatrelay.regionguard"
AGENT_PLIST="$HOME/Library/LaunchAgents/$AGENT_LABEL.plist"

# The daemon we patch. It is a LaunchAgent in gui/<uid>, running as the user,
# so none of this needs root.
DOMAIN="com.apple.networkserviceproxy"
DAEMON_LABEL="gui/$(id -u)/com.apple.networkserviceproxy"

# Optional live re-fetch through Clash. Empty = use the bundled payload only.
CLASH_SOCK="/var/run/clash-verge-service/users/$(id -u)/verge-mihomo.sock"
CLASH_PORT="7897"
CLASH_GROUP="${CLASH_GROUP:-}"

log() {
    mkdir -p "$INSTALL_DIR"
    printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$LOG"
}

# Prints the number of tier-2 subscriber policies in a raw config protobuf.
# 0 means the daemon will report "Subscriber Unsupported Region".
tier2_count() {
    "$TIERS_BIN" "$1" 2>/dev/null || echo 0
}

clash_up() {
    [ -n "$CLASH_GROUP" ] && [ -S "$CLASH_SOCK" ] || return 1
    curl -s -m 3 --unix-socket "$CLASH_SOCK" http://localhost/version >/dev/null 2>&1
}
