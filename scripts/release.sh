#!/bin/bash
# Builds, signs, packages, and (with credentials) notarizes a MetalCast release.
#
#   scripts/release.sh                      ad-hoc signed; users must approve the first launch
#   DEVELOPER_ID="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=metalcast scripts/release.sh
#
# NOTARY_PROFILE names a keychain item, so no secret is ever stored in the repository. Create it once:
#   xcrun notarytool store-credentials metalcast --apple-id <id> --team-id <team>
#
# Publishes nothing. Output goes to build/release-<version>/.
set -euo pipefail
cd "$(dirname "$0")/.."

version=$(sed -n 's/.*MARKETING_VERSION: "\(.*\)"/\1/p' project.yml)
[[ -n "$version" ]] || { echo "No MARKETING_VERSION in project.yml" >&2; exit 1; }
if [[ -n "${DEVELOPER_ID:-}" && -z "${NOTARY_PROFILE:-}" ]]; then
  echo "DEVELOPER_ID is set but NOTARY_PROFILE is not. A signed app still needs notarization." >&2
  exit 1
fi

out="build/release-$version"
[[ ! -e "$out" ]] || { echo "$out already exists. Move it away first." >&2; exit 1; }
mkdir -p "$out/dmg"
app="$out/dmg/MetalCast.app"
dmg="$out/MetalCast-$version-macOS.dmg"
zip="$out/MetalCast-$version-macOS.zip"

echo "Building MetalCast $version (universal)…"
xcodebuild -project MetalCast.xcodeproj -scheme MetalCast -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$out/DerivedData" \
  ONLY_ACTIVE_ARCH=NO build > "$out/build.log" 2>&1 || { tail -30 "$out/build.log" >&2; exit 1; }
ditto "$out/DerivedData/Build/Products/Release/MetalCast.app" "$app"
if otool -l "$app/Contents/MacOS/MetalCast" | grep -c __llvm_prf > /dev/null; then
  echo "The build contains test-coverage instrumentation. Not packaging it." >&2
  exit 1
fi

sign() { codesign --force --sign "${DEVELOPER_ID:--}" ${DEVELOPER_ID:+--timestamp} "$@"; }
sign --options runtime --entitlements MetalCast/MetalCast.entitlements "$app"
codesign --verify --deep --strict "$app"

notarize() { xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait; }
if [[ -n "${DEVELOPER_ID:-}" ]]; then
  # Staple the app itself too, so the copy in the zip opens offline.
  ditto -c -k --keepParent "$app" "$out/notarize.zip"
  notarize "$out/notarize.zip"
  xcrun stapler staple "$app"
  rm "$out/notarize.zip"
fi

ditto -c -k --keepParent "$app" "$zip"
ln -s /Applications "$out/dmg/Applications"
hdiutil create -quiet -volname MetalCast -srcfolder "$out/dmg" -format UDZO "$dmg"
sign "$dmg"

if [[ -n "${DEVELOPER_ID:-}" ]]; then
  notarize "$dmg"
  xcrun stapler staple "$dmg"
  xcrun stapler validate "$dmg"
  spctl --assess --type execute --verbose "$app"
else
  echo "Ad-hoc signed: Gatekeeper will block the first launch. Set DEVELOPER_ID to notarize."
fi

sha=$(shasum -a 256 "$dmg" | cut -d' ' -f1)
sed -e "s/@VERSION@/$version/" -e "s/@SHA256@/$sha/" packaging/metalcast.rb.template > "$out/metalcast.rb"

echo "Done:"
echo "  $dmg"
echo "  $zip"
echo "  $out/metalcast.rb   (Homebrew cask; publish after uploading this exact DMG)"
