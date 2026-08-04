#!/bin/bash
#
# Install the SaBiSysWidget so it keeps running after you close Terminal
# and comes back automatically when you log in.
#
#   ./install.sh
#
# What it does:
#   1. compiles the widget
#   2. packages it as ~/Applications/SaBiSysWidget.app  (no Dock icon)
#   3. installs a LaunchAgent at ~/Library/LaunchAgents/local.sabisyswidget.plist
#   4. starts it
#
# Undo with ./uninstall.sh
#
#   --closed-lid      also set up the closed-lid keep-awake grant, no prompt
#   --no-closed-lid   skip that step entirely
#
set -euo pipefail

cd "$(dirname "$0")"

if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
  echo "Run this as your normal user, not with sudo."
  echo "(It asks for a password only if you opt into closed-lid keep-awake.)"
  exit 1
fi

# NOTE: bash 3.2 (what macOS ships) treats "$@" as unset under `set -u`, so a
# `for arg in "$@"` loop would abort the script when run with no arguments.
CLOSED_LID="ask"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --closed-lid)    CLOSED_LID="yes" ;;
    --no-closed-lid) CLOSED_LID="no" ;;
  esac
  shift
done

LABEL="local.sabisyswidget"
SUDOERS="/etc/sudoers.d/sabisyswidget"
BIN="SaBiSysWidget"
APP="$HOME/Applications/$BIN.app"
EXEC="$APP/Contents/MacOS/$BIN"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG_DIR="$HOME/Library/Logs"
LOG="$LOG_DIR/$LABEL.log"
UID_NUM="$(id -u)"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc not found. Install the Xcode Command Line Tools first:"
  echo "  xcode-select --install"
  exit 1
fi

# Stop anything already running first — otherwise swiftc would try to overwrite
# a currently-mapped executable.
echo "1/4  Stopping any running copy ..."
launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
pkill -x "$BIN" 2>/dev/null || true

# This widget used to be called SystemStatsWidget. Retire the old install so two
# copies don't end up on screen at once.
LEGACY_LABEL="local.systemstatswidget"
LEGACY_BIN="SystemStatsWidget"
if launchctl print "gui/$UID_NUM/$LEGACY_LABEL" >/dev/null 2>&1 \
   || [ -e "$HOME/Applications/$LEGACY_BIN.app" ] \
   || [ -e "$HOME/Library/LaunchAgents/$LEGACY_LABEL.plist" ] \
   || [ -d "$HOME/Library/Application Support/$LEGACY_BIN" ]; then
  echo "     retiring the old $LEGACY_BIN install"
  launchctl bootout "gui/$UID_NUM/$LEGACY_LABEL" 2>/dev/null || true
  pkill -x "$LEGACY_BIN" 2>/dev/null || true
  rm -f "$HOME/Library/LaunchAgents/$LEGACY_LABEL.plist"
  rm -rf "$HOME/Applications/$LEGACY_BIN.app"
  # Carry the old window position/size across so it reappears where you left it.
  OLD_SUPPORT="$HOME/Library/Application Support/$LEGACY_BIN"
  NEW_SUPPORT="$HOME/Library/Application Support/$BIN"
  if [ -d "$OLD_SUPPORT" ]; then
    if [ ! -d "$NEW_SUPPORT" ]; then
      mkdir -p "$NEW_SUPPORT"
      # Only drop the old copy if the migration actually succeeded.
      if cp "$OLD_SUPPORT"/* "$NEW_SUPPORT"/ 2>/dev/null; then
        rm -rf "$OLD_SUPPORT"
      fi
    else
      rm -rf "$OLD_SUPPORT"
    fi
  fi
  # The old sudoers rule grants the same two pmset commands, so just rename it.
  if [ -f "/etc/sudoers.d/systemstatswidget" ] && [ ! -f "$SUDOERS" ]; then
    echo "     moving the closed-lid sudo rule to its new name (needs your password)"
    sudo mv "/etc/sudoers.d/systemstatswidget" "$SUDOERS" 2>/dev/null || true
  fi
fi
sleep 1

echo "2/4  Compiling ..."
swiftc -O "$BIN.swift" -o "$BIN"

echo "3/4  Packaging $APP ..."
mkdir -p "$APP/Contents/MacOS"
rm -f "$EXEC"
cp "$BIN" "$EXEC"

cat > "$APP/Contents/Info.plist" <<PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key>
	<string>SaBiSysWidget</string>
	<key>CFBundleDisplayName</key>
	<string>SaBiSysWidget</string>
	<key>CFBundleExecutable</key>
	<string>$BIN</string>
	<key>CFBundleIdentifier</key>
	<string>$LABEL</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>1.1</string>
	<key>CFBundleVersion</key>
	<string>2</string>
	<key>LSMinimumSystemVersion</key>
	<string>12.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSHighResolutionCapable</key>
	<true/>
</dict>
</plist>
PLIST_EOF

# Ad-hoc sign so macOS launches it without complaint. Not fatal if it fails —
# the linker's own ad-hoc arm64 signature is usually enough — but say so.
codesign --force --sign - "$APP" || echo "     warning: ad-hoc codesign failed, continuing"

echo "4/4  Installing LaunchAgent and starting ..."
mkdir -p "$(dirname "$PLIST")" "$LOG_DIR"
cat > "$PLIST" <<PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$EXEC</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<dict>
		<key>SuccessfulExit</key>
		<false/>
	</dict>
	<key>ProcessType</key>
	<string>Interactive</string>
	<key>StandardOutPath</key>
	<string>$LOG</string>
	<key>StandardErrorPath</key>
	<string>$LOG</string>
</dict>
</plist>
PLIST_EOF

# Clear any lingering "disabled" override from a previous uninstall, or
# bootstrap will report success while launchd quietly refuses to start it.
launchctl enable "gui/$UID_NUM/$LABEL" 2>/dev/null || true

if ! launchctl bootstrap "gui/$UID_NUM" "$PLIST" 2>/dev/null; then
  launchctl load "$PLIST"          # fallback for older macOS
fi

for _ in 1 2 3 4 5 6 7 8 9 10; do
  pgrep -x "$BIN" >/dev/null && break
  sleep 0.5
done

# ---------------------------------------------------------------------------
# Optional: allow the widget to keep the Mac awake with the LID CLOSED.
#
# That needs the kernel's SleepDisabled flag, which needs root. Rather than a
# background helper we add one narrow sudoers rule permitting exactly two
# commands and nothing else. sudoers matches arguments literally, with no
# wildcards, so this cannot be widened into general root access.
# ---------------------------------------------------------------------------
setup_closed_lid() {
  local rule
  rule="$(id -un) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"

  RULE_TMP="$(mktemp)"
  trap 'rm -f "$RULE_TMP"' EXIT INT TERM
  printf '%s\n' "$rule" > "$RULE_TMP"

  if ! sudo visudo -c -f "$RULE_TMP" >/dev/null 2>&1; then
    echo "     Could not set up the sudo rule (wrong password, or you're not an"
    echo "     admin user). Nothing was changed."
    return 1
  fi

  if sudo install -m 440 -o root -g wheel "$RULE_TMP" "$SUDOERS"; then
    echo "     Closed-lid keep-awake enabled. Undo with: sudo rm $SUDOERS"
    return 0
  fi
  return 1
}

if [[ -f "$SUDOERS" ]]; then
  CLOSED_LID_STATE="already set up"
elif [[ "$CLOSED_LID" == "no" ]]; then
  CLOSED_LID_STATE="skipped (--no-closed-lid)"
else
  if [[ "$CLOSED_LID" != "yes" ]]; then
    if [[ -t 0 ]]; then
      echo
      echo "Optional: keep the Mac awake even with the lid CLOSED?"
      echo "  This needs one 'sudo' rule allowing only:"
      echo "    /usr/bin/pmset -a disablesleep 0|1"
      echo "  You'll be asked for your password once. Skip it and Keep Awake still"
      echo "  works, but only while the lid is open."
      printf "  Set it up now? [y/N] "
      read -r reply || reply=""
      case "$reply" in
        [yY]*) CLOSED_LID="yes" ;;
        *)     CLOSED_LID="no" ;;
      esac
    else
      CLOSED_LID="no"
    fi
  fi

  if [[ "$CLOSED_LID" == "yes" ]]; then
    if setup_closed_lid; then
      CLOSED_LID_STATE="enabled"
    else
      CLOSED_LID_STATE="failed — Keep Awake will be lid-open only"
    fi
  else
    CLOSED_LID_STATE="not set up — Keep Awake will be lid-open only"
  fi
fi

if pgrep -x "$BIN" >/dev/null; then
  if launchctl print "gui/$UID_NUM/$LABEL" >/dev/null 2>&1; then
    AUTOSTART="YES — registered with launchd, starts at every login"
  else
    AUTOSTART="NO — the LaunchAgent is not registered; re-run this script"
  fi

  cat <<EOF

Running. The widget is on screen.

  Starts automatically: $AUTOSTART
  Closed-lid awake:     $CLOSED_LID_STATE
  App:         $APP
  LaunchAgent: $PLIST
  Log:         $LOG

Verify any time with:
  launchctl print "gui/\$(id -u)/$LABEL" | head -5

Quit it from the widget's right-click menu; it stays quit until next login.
Remove it completely with ./uninstall.sh
EOF
else
  echo
  echo "It did not come up. Check the log:"
  echo "  cat \"$LOG\""
  exit 1
fi
