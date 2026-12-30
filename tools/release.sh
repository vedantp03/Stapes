#!/bin/bash
# Makes the public download: builds the app, signs it, has Apple check it (notarization) and zips it.
#
#   SIGN_IDENTITY=... NOTARY_PROFILE=... tools/release.sh ENGINE_BINARY
#
# SIGN_IDENTITY   a "Developer ID Application" certificate, see `security find-identity -v -p codesigning`
# NOTARY_PROFILE  a name saved with `xcrun notarytool store-credentials NAME`
#
# Writes build/release/Stapes.zip and build/release/SHA256SUMS.txt. It uploads the app to Apple, and
# publishes nothing.
set -euo pipefail
unset CDPATH

die() { echo "release.sh: $*" >&2; exit 1; }

[[ $# -eq 1 && -f $1 ]] || die "usage: SIGN_IDENTITY=... NOTARY_PROFILE=... tools/release.sh ENGINE_BINARY"
[[ -n ${SIGN_IDENTITY:-} && -n ${NOTARY_PROFILE:-} ]] || die "set SIGN_IDENTITY and NOTARY_PROFILE"
engine=$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")
cd "$(dirname "$0")/.."
[[ -z $(git status --porcelain) ]] || die "commit your changes first, so that the release is what the repository says"

out=build/release
work=$(mktemp -d "${TMPDIR:-/tmp}/stapes-release.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$out"
rm -f "$out/Stapes.zip" "$out/SHA256SUMS.txt"

blood build app.main --release -o build/stapes
SIGN_IDENTITY=$SIGN_IDENTITY tools/bundle.sh build/stapes "$work" "$engine"

# ditto keeps what a signature needs, which `zip` doesn't.
ditto -c -k --keepParent "$work/Stapes.app" "$work/upload.zip"
xcrun notarytool submit "$work/upload.zip" --keychain-profile "$NOTARY_PROFILE" --wait --timeout 30m | tee "$work/answer.txt"
grep -q 'status: Accepted' "$work/answer.txt" || die "Apple did not accept the app. \`xcrun notarytool log ID\` says why"

# The ticket goes into the app, so that it also opens on a Mac that is offline.
xcrun stapler staple -q "$work/Stapes.app"
xcrun stapler validate -q "$work/Stapes.app"
spctl --assess --type execute "$work/Stapes.app" || die "macOS would not open this app"

ditto -c -k --keepParent "$work/Stapes.app" "$out/Stapes.zip"
(cd "$out" && shasum -a 256 Stapes.zip > SHA256SUMS.txt && cat SHA256SUMS.txt)
echo "made $out/Stapes.zip from $(git rev-parse --short HEAD)"
