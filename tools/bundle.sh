#!/bin/bash
# Makes OUTDIR/Stapes.app from a built binary, and signs it.
#
#   tools/bundle.sh BINARY OUTDIR [ENGINE_BINARY]
#
# ENGINE_BINARY is llama-blood-server from https://github.com/Heman10x-NGU/llama.blood. Without it
# the app opens but can't load a model.
# SIGN_IDENTITY is the certificate to sign with, as `security find-identity -v -p codesigning` shows it.
# Without it the app is signed for this Mac only (ad hoc). `tools/release.sh` makes the public download.
# A Stapes.app already in OUTDIR is replaced. Anything else with that name is left alone, and
# nothing outside OUTDIR/Stapes.app is changed.
set -euo pipefail
unset CDPATH

die() { echo "bundle.sh: $*" >&2; exit 1; }

[[ $# -ge 2 && $# -le 3 ]] || die "usage: tools/bundle.sh BINARY OUTDIR [ENGINE_BINARY]"
root=$(cd "$(dirname "$0")/.." && pwd -P)
binary=$1
engine=${3:-}
bundle_id=app.stapes.Stapes
sign=(codesign --force --sign "${SIGN_IDENTITY:--}")
# Apple only notarizes apps with the hardened runtime and a signed time.
[[ -z ${SIGN_IDENTITY:-} ]] || sign+=(--options runtime --timestamp)

# Check everything before touching anything, so that a mistake can't cost a working app.
for program in "$binary" ${engine:+"$engine"}; do
    [[ -f $program ]] || die "no such file: $program"
    file -b "$program" | grep -q '^Mach-O .*executable arm64' || die "not a program for Apple Silicon Macs: $program"
done
version=$(sed -nE 's/^[[:space:]]*version:[[:space:]]*"([^"]*)".*/\1/p' "$root/app/package.blood" | head -1)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "app/package.blood needs a version like \"1.2.3\", found \"$version\""
for file in LICENSE THIRD-PARTY.md tools/icon/Stapes.icns; do
    [[ -s $root/$file ]] || die "missing file: $file"
done
if [[ -n $engine ]]; then
    grep -q "Copyright (c) 2026 Hemant" "$root/THIRD-PARTY.md" || die "THIRD-PARTY.md has lost the license of llama.blood"
fi

mkdir -p "$2"
final=$(cd "$2" && pwd -P)/Stapes.app
[[ ${final%/*}/ != *.app/* ]] || die "refusing to write inside another app: ${final%/*}"
if [[ -e $final || -L $final ]]; then
    [[ -d $final && ! -L $final ]] || die "refusing to replace $final: it is not an app bundle"
    found=$(plutil -extract CFBundleIdentifier raw -o - "$final/Contents/Info.plist" 2>/dev/null) || found="no bundle id"
    [[ $found == "$bundle_id" ]] || die "refusing to replace $final: it is not Stapes ($found)"
fi

# Built beside the old app and swapped in at the end, so a failure or Ctrl-C keeps the old one.
work=$(mktemp -d "${final%/*}/.stapes-bundle.XXXXXX")
cleanup() {
    # Stopped between the two moves of the swap: put the old app back.
    if [[ -d $work/old.app && ! -e $final ]]; then mv "$work/old.app" "$final"; fi
    rm -rf "$work"
}
trap cleanup EXIT
# Not called .app yet: in a folder that iCloud Drive syncs, such as the Desktop, macOS marks every .app
# folder with an attribute that codesign refuses.
app=$work/new
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleDisplayName</key><string>Stapes</string>
    <key>CFBundleExecutable</key><string>Stapes</string>
    <key>CFBundleIconFile</key><string>Stapes</string>
    <key>CFBundleIdentifier</key><string>$bundle_id</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Stapes</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
    <key>CFBundleVersion</key><string>$version</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>Copyright (c) 2026 The Stapes authors. MIT License.</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
plutil -lint -s "$app/Contents/Info.plist"

# -X leaves extended attributes behind. codesign rejects some of them.
cp -X "$root/tools/icon/Stapes.icns" "$root/LICENSE" "$root/THIRD-PARTY.md" "$app/Contents/Resources/"
cp -X "$binary" "$app/Contents/MacOS/Stapes"
chmod 755 "$app/Contents/MacOS/Stapes"

# Inside out: the app's signature covers the engine, so the engine is signed first.
if [[ -n $engine ]]; then
    server=$app/Contents/Resources/llama-blood-server
    cp -X "$engine" "$server"
    chmod 755 "$server"
    "${sign[@]}" --identifier "$bundle_id.llama-blood-server" "$server"
    codesign --verify --strict "$server"
fi
"${sign[@]}" "$app"
codesign --verify --strict --deep "$app"

if [[ -d $final ]]; then mv "$final" "$work/old.app"; fi
mv "$app" "$final"
app=$final

echo "made $app"
echo "     version $version, $(du -sk "$app" | awk '{ printf "%.1f MB", $1 * 1024 / 1000000 }'), $([[ -n $engine ]] && echo "engine included" || echo "no engine")"

# In a folder that iCloud Drive syncs, macOS soon marks the finished app as downloaded and then won't
# open it. That mark comes late, but the sync service's own one is there at once.
sleep 1
if xattr "$app" | grep -qE '^com\.apple\.(fileprovider|quarantine)'; then
    echo "bundle.sh: warning: iCloud Drive syncs this folder, so macOS will treat the app as a download" >&2
    echo "           and refuse to open it. Use another folder, such as ~/Applications." >&2
fi
