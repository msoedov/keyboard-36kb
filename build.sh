#!/bin/sh
# Builds build/Keyboard36.app. Needs the weights in Models/ (fetch-models.sh).
set -eu
cd "$(dirname "$0")"
app=build/Keyboard36.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -O -suppress-warnings -target arm64-apple-macos13.0 Sources/Core/*.swift Sources/App/*.swift \
    -o "$app/Contents/MacOS/Keyboard36"
cp -R Models/s0 Models/s4 Models/uk Models/words.txt extra-dictionary.txt "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.keyboard36</string>
<key>CFBundleName</key><string>Keyboard36</string>
<key>CFBundleExecutable</key><string>Keyboard36</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
# A stable identity keeps the Accessibility permission across rebuilds; ad hoc if there is none.
identities=$(security find-identity -v -p codesigning)
identity=$(echo "$identities" | awk -F'"' '/Developer ID Application/ {print $2; exit}')
[ -n "$identity" ] || identity=$(echo "$identities" | awk -F'"' '/Apple Development/ {print $2; exit}')
codesign --force --sign "${identity:--}" "$app"
echo "$app"
