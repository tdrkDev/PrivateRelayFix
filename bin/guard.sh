#!/bin/bash
# Guard: restores the known-good config whenever the daemon regresses.
#
# Why this is needed: the config server geolocates the source IP and, for some
# regions, ships a config whose tier-2 subscriber policy is empty. When that
# happens the daemon sets "Subscriber Unsupported Region" and stops diverting
# traffic. The server also mints a fresh ETag each fetch, so it always wins over
# an injected config.
#
# This runs from launchd at login and every 10 minutes. It is idempotent: it
# only touches a healthy install's daemon when the config is actually broken.
set -u
. "$(dirname "$0")/common.sh"

[ -f "$GOOD" ] || { log "guard: missing payload $GOOD"; exit 1; }

STATE="$("$INSTALL_DIR/status.sh")" || rc=$?
rc=${rc:-0}
[ "$rc" = "2" ] && { log "guard: could not read current state"; exit 1; }
[ "$rc" = "0" ] && exit 0

log "guard: degraded ($STATE) — restoring"

defaults import "$DOMAIN" "$GOOD" 2>/dev/null || { log "guard: import failed"; exit 1; }

# Nudge the payload's tier fields to 2 in case an older copy drifted.
/usr/bin/python3 - "$GOOD" "$DOMAIN" <<'PY' 2>/dev/null
import plistlib, subprocess, sys
d = plistlib.load(open(sys.argv[1], "rb"))
a = plistlib.loads(d["NSPConfiguration"]); t = a["$top"]; o = a["$objects"]
def g(u):
    while isinstance(u, plistlib.UID):
        u = o[u.data]
    return u
if g(t.get("UserTier", 0)) == 2 and g(t.get("UserPreferredTier", 0)) == 2:
    sys.exit(0)
for k in ("UserTier", "UserPreferredTier"):
    if isinstance(t[k], plistlib.UID):
        o[t[k].data] = 2
    else:
        t[k] = 2
d["NSPConfiguration"] = plistlib.dumps(a, fmt=plistlib.FMT_BINARY)
subprocess.run(["defaults", "import", sys.argv[2], sys.argv[1]], check=True)
PY

pkill -x networkserviceproxy 2>/dev/null
sleep 2
launchctl kickstart "$DAEMON_LABEL" 2>/dev/null
log "guard: restored and restarted daemon"
