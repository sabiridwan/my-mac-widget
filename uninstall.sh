#!/bin/bash
#
# Remove the SaBiSysWidget: stop it, unload the LaunchAgent, delete the app.
#
set -uo pipefail

LABEL="local.sabisyswidget"
BIN="SaBiSysWidget"
APP="$HOME/Applications/$BIN.app"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
SUPPORT="$HOME/Library/Application Support/SaBiSysWidget"
UID_NUM="$(id -u)"

SUDOERS="/etc/sudoers.d/sabisyswidget"

echo "Stopping ..."
launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || launchctl unload "$PLIST" 2>/dev/null || true
pkill -x "$BIN" 2>/dev/null || true

# Never leave the Mac unable to sleep — check the real kernel state, not just
# whether our sudo rule happens to still be there.
if /usr/bin/pmset -g 2>/dev/null | awk '$1=="SleepDisabled" && $2=="1"{f=1} END{exit !f}'; then
  echo "Re-enabling sleep (may ask for your password) ..."
  sudo /usr/bin/pmset -a disablesleep 0 \
    || echo "  WARNING: your Mac still cannot sleep. Run: sudo pmset -a disablesleep 0"
fi
rm -f "$HOME/Library/Application Support/SaBiSysWidget/kernel-sleep-flag"

if [[ -f "$SUDOERS" ]]; then
  echo "Removing the closed-lid sudo rule (may ask for your password) ..."
  sudo rm -f "$SUDOERS" || echo "  could not remove $SUDOERS — delete it manually"
fi

echo "Removing files ..."
rm -f "$PLIST"
rm -rf "$APP"
rm -rf "$SUPPORT"
rm -f "$HOME/Library/Logs/$LABEL.log"
rm -rf "$HOME/Library/Logs/SaBiSysWidget"       # the memory log

echo "Done. (The source folder is untouched — delete it yourself if you want.)"
