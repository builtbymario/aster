#!/usr/bin/env bash
# Builds Aster.app from the Swift package.
#   scripts/mac/build-app.sh                  release, this Mac's architecture, in dist/
#   CONFIGURATION=debug …                     debug build
#   UNIVERSAL=1 …                             arm64 and x86_64
#   ASTER_SIGN_IDENTITY="Developer ID …" …    signs for distribution; ad hoc otherwise
set -euo pipefail
cd "$(dirname "$0")/../.."
configuration=${CONFIGURATION:-release} out=${OUT:-dist}
app="$out/Aster.app"
work=$(mktemp -d); trap 'rm -rf "${work:?}"' EXIT
if [ -n "${UNIVERSAL:-}" ]; then archs="arm64 x86_64"; else archs=$(uname -m); fi

for arch in $archs; do
  for product in AsterApp aster; do swift build -c "$configuration" --arch "$arch" --product "$product"; done
  built=$(swift build -c "$configuration" --arch "$arch" --show-bin-path)
  mkdir -p "$work/$arch"; cp "$built/AsterApp" "$built/aster" "$work/$arch/"
done

rm -rf "${app:?}"; mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
lipo -create "$work"/*/AsterApp -output "$app/Contents/MacOS/Aster"
lipo -create "$work"/*/aster -output "$app/Contents/Helpers/aster"
[ "$configuration" = debug ] || strip -rSTx "$app/Contents/MacOS/Aster" "$app/Contents/Helpers/aster"
cp apps/mac/Info.plist "$app/Contents/Info.plist"
cp -R apps/mac/es.lproj apps/mac/en.lproj "$app/Contents/Resources/"
find "$built" -maxdepth 1 -name 'Aster_*.bundle' ! -name '*Tests.bundle' -exec cp -R {} "$app/Contents/Resources/" \;
swift scripts/mac/icon.swift "$work/Aster.iconset"
iconutil -c icns "$work/Aster.iconset" -o "$app/Contents/Resources/Aster.icns"

# Inner code first: signing the app seals it.
sign=(codesign --force --options runtime --sign "${ASTER_SIGN_IDENTITY:--}")
[ -z "${ASTER_SIGN_IDENTITY:-}" ] || sign+=(--timestamp)
"${sign[@]}" --identifier com.aster.cli "$app/Contents/Helpers/aster"
"${sign[@]}" --entitlements apps/mac/Aster.entitlements "$app"
codesign --verify --deep --strict "$app"
echo "$app"
