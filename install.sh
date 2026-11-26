#!/bin/bash
# Installer. Safe to re-run (idempotent).
#
#   ./install.sh                     install using the bundled payload
#   ./install.sh --fetch             fetch a fresh config first (direct, or via Clash if CLASH_GROUP is set)
#   ./install.sh --country "Spain Auto"   ...egressing from that country
#   ./install.sh --direct            fetch without Clash, over your own VPN
set -eu

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SELF/bin/common.sh"

FETCH=0
FETCH_MODE=clash
while [ $# -gt 0 ]; do
    case "$1" in
        --fetch) FETCH=1; shift ;;
        --country) CLASH_GROUP="${2:?}"; shift 2 ;;
        --direct) FETCH=1; FETCH_MODE=direct; shift ;;
        -h|--help)
            sed -n '/^#!/d; /^#$/d; s/^# \{0,1\}//p' "${BASH_SOURCE[0]}" | head -5
            exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done

say() { printf '  %s\n' "$*"; }

echo "PrivateRelayFix installer"
echo
if [ "$(uname -m)" != "arm64" ]; then
    echo "! not arm64 — the bundled payload came from an arm64 Mac; still worth trying"
fi

mkdir -p "$INSTALL_DIR"
chmod 755 "$INSTALL_DIR"

say "installing helpers into $INSTALL_DIR"
install -m 755 "$SELF/bin/common.sh" "$INSTALL_DIR/common.sh"
install -m 755 "$SELF/bin/status.sh" "$INSTALL_DIR/status.sh"
install -m 755 "$SELF/bin/guard.sh" "$INSTALL_DIR/guard.sh"
if command -v clang >/dev/null 2>&1; then
    say "building nsp-tiers"
    clang -fobjc-arc -O1 -o "$TIERS_BIN" "$SELF/src/tiercount.m" -framework Foundation 2>/dev/null \
        || { say "compile failed, using prebuilt"; install -m 755 "$SELF/bin/nsp-tiers-prebuilt" "$TIERS_BIN"; }
else
    say "no clang, using prebuilt nsp-tiers"
    install -m 755 "$SELF/bin/nsp-tiers-prebuilt" "$TIERS_BIN"
fi

PAYLOAD="$SELF/payload/good.plist"
# --fetch with no Clash group named: nothing to pin, so fetch directly.
if [ "$FETCH" = 1 ] && [ -z "${CLASH_GROUP:-}" ]; then
    FETCH_MODE=direct
fi
if [ "$FETCH" = 1 ] || [ -n "${CLASH_GROUP:-}" ]; then
    if [ "$FETCH_MODE" = direct ]; then
        say "fetching a fresh signed config directly (your VPN must be connected)"
    else
        say "fetching a fresh signed config through Clash (${CLASH_GROUP:-default group})"
    fi
    if FETCH_MODE="$FETCH_MODE" CLASH_GROUP="${CLASH_GROUP:-}" "$SELF/bin/fetch-remote.sh" "$INSTALL_DIR/good.plist.tmp"; then
        mv "$INSTALL_DIR/good.plist.tmp" "$INSTALL_DIR/good.plist"
        PAYLOAD="$INSTALL_DIR/good.plist"
    else
        rm -f "$INSTALL_DIR/good.plist.tmp"
        say "fetch failed, keeping the existing payload (bundled one on a first install)"
    fi
fi

if [ ! -f "$INSTALL_DIR/good.plist" ]; then
    say "storing bundled payload"
    install -m 644 "$SELF/payload/good.plist" "$INSTALL_DIR/good.plist"
fi

say "verifying payload"
CHECK="$(mktemp)"
trap 'rm -f "$CHECK"' EXIT
/usr/bin/python3 - "$INSTALL_DIR/good.plist" "$CHECK" <<'PY'
import plistlib, sys
d = plistlib.load(open(sys.argv[1], "rb"))
a = plistlib.loads(d["NSPConfiguration"]); t = a["$top"]; o = a["$objects"]
open(sys.argv[2], "wb").write(o[t["ProxyConfigurationData"].data])
PY
COUNT="$(tier2_count "$CHECK")"
if [ "${COUNT:-0}" -lt 1 ]; then
    echo "! payload has no tier-2 policies — aborting so the daemon isn't disturbed" >&2
    exit 1
fi
say "payload OK ($COUNT tier-2 policies)"

say "backing up current preferences"
defaults export "$DOMAIN" "$INSTALL_DIR/backup-$(date +%Y%m%d-%H%M%S).plist" 2>/dev/null || say "no existing prefs"

say "installing payload"
defaults import "$DOMAIN" "$INSTALL_DIR/good.plist"

say "restarting the proxy daemon"
pkill -x networkserviceproxy 2>/dev/null || true
sleep 2
launchctl kickstart "$DAEMON_LABEL" 2>/dev/null || true
sleep 6

say "installing login agent"
mkdir -p "$(dirname "$AGENT_PLIST")"
sed "s|__INSTALL_DIR__|$INSTALL_DIR|g" "$SELF/launchd/$AGENT_LABEL.plist" >"$AGENT_PLIST"
launchctl bootout "gui/$(id -u)/$AGENT_LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$AGENT_PLIST" 2>/dev/null \
    || say "agent not loaded yet — it will load at next login"

sleep 4
echo
if STATE="$("$INSTALL_DIR/status.sh")"; then
    echo "Done. $STATE"
    echo "Open Safari to a site and check your egress IP; it should no longer be your ISP's."
else
    echo "Installed, but status is still: ${STATE:-unreadable}"
    echo "Give it a moment, then run: $INSTALL_DIR/status.sh"
fi
echo
echo "Log: $LOG    Docs: $SELF/README.md"
