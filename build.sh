#!/bin/bash
#
# Build the SystemStatsWidget.
#
#   ./build.sh          -> compiles ./SystemStatsWidget (run it from Terminal)
#   ./build.sh --app    -> also packages ./SystemStatsWidget.app (double-clickable)
#
set -euo pipefail

cd "$(dirname "$0")"

SRC="SystemStatsWidget.swift"
BIN="SystemStatsWidget"
APP="SystemStatsWidget.app"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc not found. Install the Xcode Command Line Tools first:"
  echo "  xcode-select --install"
  exit 1
fi

echo "Compiling $SRC ..."
swiftc -O "$SRC" -o "$BIN"
echo "Built ./$BIN"

if [[ "${1:-}" == "--app" ]]; then
  echo "Packaging $APP ..."
  rm -rf "$APP"
  mkdir -p "$APP/Contents/MacOS"
  cp "$BIN" "$APP/Contents/MacOS/$BIN"

  cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key>
	<string>System Stats Widget</string>
	<key>CFBundleDisplayName</key>
	<string>System Stats Widget</string>
	<key>CFBundleExecutable</key>
	<string>SystemStatsWidget</string>
	<key>CFBundleIdentifier</key>
	<string>local.systemstatswidget</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>1.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSMinimumSystemVersion</key>
	<string>12.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSHighResolutionCapable</key>
	<true/>
</dict>
</plist>
PLIST

  # Ad-hoc sign so macOS is happy launching it locally.
  codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true

  echo "Built ./$APP  (double-click it, or drag it into System Settings > General > Login Items)"
fi

echo "Done."
