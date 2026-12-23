#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
dest="${1:-$HOME/gta-vi/GTA VI Launcher.app}"
[[ $dest = /*.app && ! -e "$dest" ]] || { echo "Choose an unused absolute .app path." >&2; exit 1; }
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
app="$temp/GTA VI Launcher.app"
exe="$app/Contents/MacOS/GTA VI Launcher"
mkdir -p "$app/Contents/"{Resources,MacOS} "$temp/VODKA.iconset"
# --verify-options resolves the checkout from #filePath even when invoked elsewhere.
xcrun swiftc -swift-version 5 -target arm64-apple-macosx14.0 -parse-as-library -O "$PWD"/*.swift -o "$exe"
"$exe" --icon "$temp/art.png"
for size in 16 32 128 256 512; do
    for scale in 1 2; do
        pixels=$((size*scale))
        suffix=""
        if [[ $scale == 2 ]]; then suffix="@2x"; fi
        sips -z "$pixels" "$pixels" "$temp/art.png" --out "$temp/VODKA.iconset/icon_${size}x${size}${suffix}.png" >/dev/null
    done
done
iconutil -c icns "$temp/VODKA.iconset" -o "$app/Contents/Resources/VODKA.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>GTA VI Launcher</string>
<key>CFBundleDisplayName</key><string>GTA VI Launcher</string>
<key>CFBundleExecutable</key><string>GTA VI Launcher</string>
<key>CFBundleIdentifier</key><string>work.rolo.vodka.drive</string>
<key>CFBundleIconFile</key><string>VODKA</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>2</string>
<key>CFBundleShortVersionString</key><string>1.1</string>
<key>LSUIElement</key><true/>
<key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
mv "$app" "$dest"
