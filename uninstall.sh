#!/bin/bash
# Uninstaller. Removes the guard, the daemon override and the helpers.
#   ./uninstall.sh              remove everything, keep a prefs backup
#   ./uninstall.sh --purge      also delete backups and the log
set -eu
. "$(dirname "$0")/bin/common.sh"

case "${1:-}" in
    -h|--help)
        sed -n '/^#!/d; /^#$/d; s/^# \{0,1\}//p' "${BASH_SOURCE[0]}" | head -3
        exit 0 ;;
esac

launchctl bootout "gui/$(id -u)/$AGENT_LABEL" 2>/dev/null || true
rm -f "$AGENT_PLIST"

if [ ! -d "$INSTALL_DIR" ]; then
    echo "Nothing installed at $INSTALL_DIR"
    exit 0
fi

echo "Restoring the preferences captured before installation (newest backup)"
BACKUP="$(ls -t "$INSTALL_DIR"/backup-*.plist 2>/dev/null | head -1 || true)"
if [ -n "$BACKUP" ]; then
    defaults import "$DOMAIN" "$BACKUP"
    pkill -x networkserviceproxy 2>/dev/null || true
    sleep 2
    launchctl kickstart "$DAEMON_LABEL" 2>/dev/null || true
    echo "  restored $(basename "$BACKUP")"
else
    echo "  no backup found; the daemon will re-fetch on its own"
fi

if [ "${1:-}" = "--purge" ]; then
    rm -rf "$INSTALL_DIR"
    echo "  purged $INSTALL_DIR"
else
    rm -f "$INSTALL_DIR"/common.sh "$INSTALL_DIR"/status.sh "$INSTALL_DIR"/guard.sh "$INSTALL_DIR"/nsp-tiers "$INSTALL_DIR"/good.plist
    echo "  kept backups and log in $INSTALL_DIR"
fi

echo "Done. Private Relay is back to stock behaviour for this region."
