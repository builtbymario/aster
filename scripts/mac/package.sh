#!/usr/bin/env bash
# Puts dist/Aster.app in a disk image and a zip, with their checksums.
# Notarises when ASTER_NOTARY_KEY, ASTER_NOTARY_KEY_ID and ASTER_NOTARY_ISSUER (App Store Connect
# key file, id and issuer) are set and the app is signed with a Developer ID; says so when it does not.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=${OUT:-dist} app="${OUT:-dist}/Aster.app"
[ -d "$app" ] || { echo "$app does not exist: run scripts/mac/build-app.sh first" >&2; exit 1; }
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
name="Aster-${version:?}"
work=$(mktemp -d); trap 'rm -rf "${work:?}"' EXIT

notarise() { xcrun notarytool submit "$1" --key "$ASTER_NOTARY_KEY" --key-id "$ASTER_NOTARY_KEY_ID" --issuer "$ASTER_NOTARY_ISSUER" --wait; }
if [ -n "${ASTER_NOTARY_KEY:-}" ] && [ -n "${ASTER_SIGN_IDENTITY:-}" ]; then
  ditto -c -k --keepParent "$app" "$work/submit.zip"; notarise "$work/submit.zip"; xcrun stapler staple "$app"; notarised=1
else
  echo "Not notarised: there is no Developer ID identity and notary key in the environment. macOS will ask the person to confirm the first opening."
fi

mkdir "$work/disk"; cp -R "$app" "$work/disk/"; ln -s /Applications "$work/disk/Applications"
# hdiutil fails now and then on busy machines with "Resource busy".
for try in 1 2 3; do hdiutil create -quiet -volname Aster -srcfolder "$work/disk" -ov -format UDZO "$out/$name.dmg" && break; [ "$try" = 3 ] && exit 1; sleep 3; done
if [ -n "${notarised:-}" ]; then codesign --sign "$ASTER_SIGN_IDENTITY" --timestamp "$out/$name.dmg"; notarise "$out/$name.dmg"; xcrun stapler staple "$out/$name.dmg"; fi
ditto -c -k --keepParent "$app" "$work/$name.zip"; mv -f "$work/$name.zip" "$out/$name.zip"
(cd "$out" && for file in "$name.dmg" "$name.zip"; do shasum -a 256 "$file" > "$file.sha256"; cat "$file.sha256"; done)
