#!/bin/bash
# Compile Burin et fabrique build/Burin.app
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
app=build/Burin.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/fr.lproj"
cp .build/release/Burin "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
# Ce dossier suffit pour que macOS affiche ses propres fenêtres en français.
echo '"CFBundleName" = "Burin";' > "$app/Contents/Resources/fr.lproj/InfoPlist.strings"
if [ ! -f Resources/Burin.icns ]; then
  tmp=$(mktemp -d)
  mkdir "$tmp/Burin.iconset"
  swift scripts/icone.swift "$tmp/Burin.iconset"
  iconutil -c icns "$tmp/Burin.iconset" -o Resources/Burin.icns
  rm -rf "$tmp"
fi
cp Resources/Burin.icns "$app/Contents/Resources/"
codesign --force --sign - "$app"
echo "Prêt : $PWD/$app"
