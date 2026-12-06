#!/bin/zsh
# Builds CarChip.app (release) and installs it in /Applications.
#   Tools/make-app.sh            build and install
#   Tools/make-app.sh --no-install   build into .build/CarChip.app only
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product CarChipApp
BIN="$(swift build -c release --show-bin-path)/CarChipApp"
VERSION="$(git describe --tags --always 2>/dev/null || echo 0)"

APP=".build/CarChip.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/CarChip"
# Icon made from Apps/macOS/AppIcon-source.jpg (1024×1024, rounded-square mask).
cp Apps/macOS/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>CarChip</string>
    <key>CFBundleDisplayName</key><string>CarChip</string>
    <key>CFBundleIdentifier</key><string>com.vought.CarChip</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleExecutable</key><string>CarChip</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

# Ad-hoc signature so macOS will launch it locally (not notarized; for this Mac only).
codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" != "--no-install" ]]; then
    rm -rf /Applications/CarChip.app
    cp -R "$APP" /Applications/CarChip.app
    echo "Installed /Applications/CarChip.app"
fi
