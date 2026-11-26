#!/bin/bash
# Reads the installed NSP configuration and reports whether it is healthy.
#
# Healthy means: user tier is SUBSCRIBER (2) AND the config carries at least one
# tier-2 subscriber policy. Anything else means Private Relay is inert.
#
# Exit 0 = healthy, 1 = degraded, 2 = unreadable.
set -u
. "$(dirname "$0")/common.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

defaults export "$DOMAIN" "$TMP/cur.plist" 2>/dev/null || exit 2

/usr/bin/python3 - "$TMP" <<'PY' || exit 2
import plistlib, sys
d = plistlib.load(open(f"{sys.argv[1]}/cur.plist", "rb"))
a = plistlib.loads(d["NSPConfiguration"]); t = a["$top"]; o = a["$objects"]
def g(u):
    while isinstance(u, plistlib.UID):
        u = o[u.data]
    return u
open(f"{sys.argv[1]}/cur.pb", "wb").write(o[t["ProxyConfigurationData"].data])
open(f"{sys.argv[1]}/tier", "w").write(str(g(t.get("UserTier", 0))))
PY

TIER="$(cat "$TMP/tier")"
COUNT="$(tier2_count "$TMP/cur.pb")"

echo "tier=$TIER tier2Policies=$COUNT"
[ "$TIER" = "2" ] && [ "$COUNT" -gt 0 ]
