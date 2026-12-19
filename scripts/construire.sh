#!/bin/bash
# Compile ForgeDisk et fabrique build/ForgeDisk.app
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
app=build/ForgeDisk.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/fr.lproj"
cp .build/release/ForgeDisk "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
cp Resources/fiches.json "$app/Contents/Resources/"
# Ce dossier suffit pour que macOS affiche ses propres fenêtres en français.
echo '"CFBundleName" = "ForgeDisk";' > "$app/Contents/Resources/fr.lproj/InfoPlist.strings"
if [ ! -f Resources/ForgeDisk.icns ]; then
  tmp=$(mktemp -d)
  mkdir "$tmp/ForgeDisk.iconset"
  swift scripts/icone.swift "$tmp/ForgeDisk.iconset"
  iconutil -c icns "$tmp/ForgeDisk.iconset" -o Resources/ForgeDisk.icns
  rm -rf "$tmp"
fi
cp Resources/ForgeDisk.icns "$app/Contents/Resources/"
codesign --force --sign - "$app"
echo "Prêt : $PWD/$app"
