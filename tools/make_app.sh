#!/bin/bash
# Construit build/Bricolo.app (arm64/x86_64 selon la machine) avec la base de pièces embarquée.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
APP=build/Bricolo.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Bricolo "$APP/Contents/MacOS/Bricolo"
cp Resources/parts.sqlite "$APP/Contents/Resources/"
# Moteur Pixal3D (voir tools/build_pixal3d.sh) : embarqué s'il a été compilé.
if [ -x build/pixal3d-helper/trellis-cli ]; then
  mkdir -p "$APP/Contents/Helpers"; cp -R build/pixal3d-helper "$APP/Contents/Helpers/pixal3d"
fi
ICON=build/icon
rm -rf $ICON.iconset; mkdir -p $ICON.iconset
swift tools/make_icon.swift $ICON.png
for s in 16 32 128 256 512; do
  sips -z $s $s $ICON.png --out $ICON.iconset/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) $ICON.png --out $ICON.iconset/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns $ICON.iconset -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Bricolo</string>
<key>CFBundleDisplayName</key><string>Bricolo</string>
<key>CFBundleIdentifier</key><string>com.wudstyz.bricolo</string>
<key>CFBundleExecutable</key><string>Bricolo</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.1.0</string>
<key>CFBundleVersion</key><string>2</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleDevelopmentRegion</key><string>fr</string>
<key>CFBundleLocalizations</key><array><string>fr</string><string>en</string></array>
<key>LSApplicationCategoryType</key><string>public.app-category.graphics-design</string>
<key>NSHumanReadableCopyright</key><string>© Wudstyz — LDraw (CC BY 4.0), Rebrickable</string>
</dict></plist>
P
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "→ $APP"
