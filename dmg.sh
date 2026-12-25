#!/bin/sh
# Builds the app and packs it into dist/Keyboard36.dmg.
set -eu
cd "$(dirname "$0")"
./build.sh
stage=$(mktemp -d)
cp -R build/Keyboard36.app "$stage/"
ln -s /Applications "$stage/Applications"
mkdir -p dist
hdiutil create -volname Keyboard36 -srcfolder "$stage" -ov -format UDZO dist/Keyboard36.dmg
rm -rf "$stage"
