#!/bin/bash
# Makes the release files in build/release: the zipped app, the source of the bundled components, and checksums. Usage: release.sh 0.1.0
set -euo pipefail
cd "$(dirname "$0")/.."
version=${1:?version, such as 0.1.0}; out=build/release
rm -rf "$out"; mkdir -p "$out"
VERSION=$version ./scripts/build-app.sh
ditto -c -k --keepParent build/Satchel.app "$out/Satchel-$version-arm64.zip"

# GPL and LGPL ask for the exact source next to the program: the original archives, plus Homebrew's recipe with its patches.
name=Satchel-$version-third-party-sources; src=build/$name; rm -rf "$src"; mkdir -p "$src"
for f in libimobiledevice libimobiledevice-glue libplist libusbmuxd openssl@4; do
  mkdir "$src/$f"; cp "$(brew --prefix "$f")"/.brew/*.rb "$src/$f/"
  # Every url in the recipe that is followed by its checksum: the archive and any patches.
  awk '/^ *(bottle|head|livecheck) do/{skip=1} !skip&&/^ *url "/{split($0,a,"\"");u=a[2]} !skip&&u!=""&&/^ *sha256 "/{split($0,a,"\"");print u,a[2];u=""} skip&&/^ *end/{skip=0}' "$src/$f"/*.rb > "$src/list"
  [ -s "$src/list" ] || { echo "no source address for $f"; exit 1; }
  while read -r url sum; do
    file=$src/$f/$(basename "${url%%\?*}"); curl -fsSL -o "$file" "$url"
    echo "$sum  $file" | shasum -a 256 -c - >/dev/null || { echo "$url doesn't match its checksum"; exit 1; }
  done < "$src/list"
  rm "$src/list"
done
cp scripts/build-app.sh "$src/"
tar -czf "$out/$name.tar.gz" -C build "$name"; rm -rf "$src"
(cd "$out" && shasum -a 256 -- *.zip *.tar.gz > SHA256SUMS.txt)
ls -lh "$out"
