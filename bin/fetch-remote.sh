#!/bin/bash
# Fetches a fresh, genuinely Apple-signed config through a working egress and
# writes an installable prefs file.
#
# The signature covers the config, so a byte-patched config is rejected and
# re-fetched. The only reliable route is a config that Apple actually signed for
# a region that ships subscriber policies — any working egress supplies that.
#
# Usage: fetch-remote.sh <out.plist>
#
# FETCH_MODE=clash  (default) pin CLASH_GROUP and fetch through the Clash proxy
# FETCH_MODE=direct plain fetch over whatever the system routes curl through,
#                   i.e. your own VPN, which must already be connected
set -u
. "$(dirname "$0")/common.sh"

OUT="${1:?usage: fetch-remote.sh <out.plist>}"
MODE="${FETCH_MODE:-clash}"
PROXY_OPT=""

case "$MODE" in
    direct) ;;
    clash)
        clash_up || { echo "Clash not reachable (set CLASH_GROUP, need TUN or a live group)" >&2; exit 1; }
        # Pin the group so the fetch egresses from the chosen country.
        curl -s -m 5 --unix-socket "$CLASH_SOCK" -X PUT -H 'Content-Type: application/json' \
            -d "{\"name\":\"$CLASH_GROUP\"}" http://localhost/proxies/PROXY >/dev/null
        PROXY_OPT="--proxy http://127.0.0.1:$CLASH_PORT"
        ;;
    *) echo "unknown FETCH_MODE: $MODE" >&2; exit 2 ;;
esac

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# shellcheck disable=SC2086  # PROXY_OPT is intentionally word-split
curl -sS -f -m 30 -o "$TMP/body.bin" $PROXY_OPT \
    "https://mask-api.icloud.com/v6_2/fetchConfigFile" \
    -H "X-Mask-Client-Info: $(sysctl -n hw.model) macOS;$(sw_vers -productVersion);$(sw_vers -buildVersion)" \
    -H "X-Mask-User-Tier: SUBSCRIBER_UNLIMITED" || exit 1

# body = field1 config, field2 signature, repeated field3 certs
/usr/bin/python3 - "$TMP" "$TMP/out.plist" "$DOMAIN" <<'PY' || exit 1
import plistlib, subprocess, sys
tmp, out, domain = sys.argv[1], sys.argv[2], sys.argv[3]

def vi(b, i):
    r = s = 0
    while True:
        c = b[i]; i += 1; r |= (c & 0x7F) << s; s += 7
        if not c & 0x80:
            return r, i

d = open(f"{tmp}/body.bin", "rb").read()
i = 0; cfg = sig = None; certs = []
while i < len(d):
    k, i = vi(d, i); f, wt = k >> 3, k & 7
    if wt == 2:
        n, i = vi(d, i); v = d[i:i + n]; i += n
        if f == 1: cfg = v
        elif f == 2: sig = v
        elif f == 3: certs.append(v)
    elif wt == 0:
        _, i = vi(d, i)
if not cfg or not sig or not certs:
    sys.exit("response was not a signed config wrapper")
open(f"{tmp}/cfg.pb", "wb").write(cfg)

cur = plistlib.loads(subprocess.run(["defaults", "export", domain, "-"],
                                    capture_output=True).stdout)
a = plistlib.loads(cur["NSPConfiguration"]); t = a["$top"]; o = a["$objects"]
o[t["ProxyConfigurationData"].data] = cfg
for k in ("UserTier", "UserPreferredTier"):
    if isinstance(t[k], plistlib.UID):
        o[t[k].data] = 2
    else:
        t[k] = 2
t["ProxyAccountType"] = 2
cur["NSPConfiguration"] = plistlib.dumps(a, fmt=plistlib.FMT_BINARY)

s = plistlib.loads(cur["NSPSignatureInfo"]); st = s["$top"]; so = s["$objects"]
so[st["signature"].data] = sig
arr = so[st["certificates"].data]
for j, u in enumerate(arr["NS.objects"]):
    so[u.data] = certs[j]
cur["NSPSignatureInfo"] = plistlib.dumps(s, fmt=plistlib.FMT_BINARY)

plistlib.dump(cur, open(out, "wb"), fmt=plistlib.FMT_BINARY)
print("fetched signed config:", len(cfg), "bytes,", len(certs), "certs")
PY

# Refuse a config the daemon would reject as "Subscriber Unsupported Region",
# so a fetch from a bad egress never replaces a working payload.
if [ ! -x "$TIERS_BIN" ]; then
    echo "missing $TIERS_BIN — run install.sh once first" >&2
    exit 1
fi
COUNT="$(tier2_count "$TMP/cfg.pb")"
if [ "${COUNT:-0}" -lt 1 ]; then
    if [ "$MODE" = direct ]; then
        echo "fetched config has 0 tier-2 policies — the VPN is off, does not carry curl's traffic, or exits in an unsupported region" >&2
    else
        echo "fetched config has 0 tier-2 policies — egress is in an unsupported region" >&2
    fi
    exit 1
fi
echo "tier-2 policies: $COUNT"
mv "$TMP/out.plist" "$OUT"
