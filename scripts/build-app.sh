#!/bin/bash
# Builds build/Satchel.app with the device libraries inside, so it runs without Homebrew.
set -euo pipefail
cd "$(dirname "$0")/.."
brew=$(brew --prefix)
version=${VERSION:-0.1.0}
app=build/Satchel.app; c=$app/Contents
swift build -c release --product Satchel 2>&1 | grep -E "error:|Compiling|Build" | tail -5
[ -f Resources/AppIcon.icns ] || {
  t=$(mktemp -d); swift scripts/icon.swift "$t/icon.png"; mkdir "$t/AppIcon.iconset"
  for n in 16 32 128 256 512; do
    sips -z $n $n "$t/icon.png" --out "$t/AppIcon.iconset/icon_${n}x$n.png" >/dev/null
    sips -z $((n*2)) $((n*2)) "$t/icon.png" --out "$t/AppIcon.iconset/icon_${n}x$n@2x.png" >/dev/null
  done
  iconutil -c icns "$t/AppIcon.iconset" -o Resources/AppIcon.icns; rm -r "$t"
}
rm -rf "$app"; mkdir -p $c/{MacOS,Helpers,Frameworks,Resources}
cp .build/release/Satchel $c/MacOS/; cp Resources/AppIcon.icns $c/Resources/
cp "$brew/opt/libimobiledevice/bin/idevicebackup2" $c/Helpers/
chmod u+w $c/Helpers/*

# Copy every Homebrew library the binaries need, following their own dependencies, and point references into the bundle.
relocate() {
  otool -L "$1" | awk 'NR>1{print $1}' | { grep "^$brew" || true; } | while read -r lib; do
    name=$(basename "$lib")
    install_name_tool -change "$lib" "@rpath/$name" "$1" 2>/dev/null
    if [ ! -f "$c/Frameworks/$name" ]; then
      cp "$lib" "$c/Frameworks/$name"; chmod u+w "$c/Frameworks/$name"
      install_name_tool -id "@rpath/$name" "$c/Frameworks/$name" 2>/dev/null
      relocate "$c/Frameworks/$name"
    fi
  done
}
for b in $c/MacOS/Satchel $c/Helpers/idevicebackup2; do relocate "$b"; install_name_tool -add_rpath @executable_path/../Frameworks "$b" 2>/dev/null; done

cat > $c/Info.plist <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Satchel</string><key>CFBundleDisplayName</key><string>Satchel</string>
<key>CFBundleIdentifier</key><string>app.satchel.mac</string><key>CFBundleExecutable</key><string>Satchel</string>
<key>CFBundleIconFile</key><string>AppIcon</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>APPVERSION</string><key>CFBundleVersion</key><string>APPVERSION</string>
<key>LSMinimumSystemVersion</key><string>MINOS</string><key>NSHighResolutionCapable</key><true/>
<key>NSCameraUsageDescription</key><string>Shows the screen of an iPhone or iPad connected by cable. macOS treats that picture as a camera.</string>
<key>NSMicrophoneUsageDescription</key><string>Records the sound of the connected iPhone or iPad along with its screen.</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
</dict></plist>
P
# Homebrew builds its libraries for the current macOS, which sets the real minimum.
minos=$(for f in $c/Frameworks/* $c/MacOS/*; do otool -l "$f" | awk '/minos/{print $2}'; done | sort -V | tail -1)
sed -i '' "s/MINOS/$minos/; s/APPVERSION/$version/g" $c/Info.plist
# The bundled components keep their own licences.
for f in libimobiledevice libimobiledevice-glue libplist libusbmuxd openssl@4; do
  mkdir -p "$c/Resources/Licenses/$f"; cp "$brew/opt/$f"/{COPYING,COPYING.LESSER,LICENSE.txt} "$c/Resources/Licenses/$f/" 2>/dev/null || true
  [ -n "$(ls "$c/Resources/Licenses/$f")" ] || { echo "no licence text for $f"; exit 1; }
done
cp LICENSE "$c/Resources/Licenses/Satchel.txt"
codesign --force -s - $c/Frameworks/*.dylib $c/Helpers/* 2>/dev/null; codesign --force -s - "$app" 2>/dev/null
codesign --verify --deep --strict "$app"
! otool -L $c/MacOS/* $c/Helpers/* $c/Frameworks/* | grep "^[[:space:]]*$brew" || { echo "a library still points outside the app"; exit 1; }
echo "$app ($(du -sh "$app" | cut -f1)), needs macOS $minos or later"
