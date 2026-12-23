#!/bin/bash
# Build a locally signed release with the macOS Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")/.."
project=GitX/GitX.xcodeproj/project.pbxproj
setting() { awk -v key="$1" '$1==key {gsub(/[";]/,"",$3); print $3; exit}' "$project"; }
version=${RELEASE_VERSION:-$(setting MARKETING_VERSION)}
build=${RELEASE_BUILD:-$(setting CURRENT_PROJECT_VERSION)}
identifier=$(setting PRODUCT_BUNDLE_IDENTIFIER)
arch=$(uname -m)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[0-9]+$ && -n "$identifier" ]]
mkdir -p build/release
out=$(mktemp -d "$PWD/build/release/v$version.XXXXXX")
app="$out/GitX-Pro.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" "$out/AppIcon.iconset"
cp GitX/GitX/Assets.xcassets/AppIcon.appiconset/*.png "$out/AppIcon.iconset/"
iconutil -c icns "$out/AppIcon.iconset" -o "$contents/Resources/AppIcon.icns"
sources=()
while IFS= read -r -d '' file; do sources+=("$file"); done < <(find GitX/GitX -name '*.swift' -print0)
swiftc -O -j 5 -target "$arch-apple-macosx15.5" -swift-version 5 -parse-as-library \
  -module-name GitX "${sources[@]}" -o "$contents/MacOS/GitX-Pro"
python3 - "$contents/Info.plist" "$version" "$build" "$identifier" <<'PY'
import plistlib, sys
_, path, version, build, identifier = sys.argv
with open(path, 'wb') as plist:
    plistlib.dump(dict(
        CFBundleName='GitX-Pro', CFBundleDisplayName='GitX-Pro', CFBundleExecutable='GitX-Pro',
        CFBundleIconFile='AppIcon', CFBundleIdentifier=identifier, CFBundlePackageType='APPL',
        CFBundleShortVersionString=version, CFBundleVersion=build, LSMinimumSystemVersion='15.5',
        NSPrincipalClass='NSApplication', NSHighResolutionCapable=True
    ), plist)
PY
cp LICENSE "$contents/Resources/"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
archive="$out/GitX-Pro-v$version-$arch.zip"
ditto -c -k --keepParent --norsrc "$app" "$archive"
ditto -x -k "$archive" "$out/verify"
verified="$out/verify/GitX-Pro.app"
codesign --verify --deep --strict "$verified"
plist="$verified/Contents/Info.plist"
[[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == "com.github.lijun-muzi.GitX-Pro" ]]
[[ "$(plutil -extract CFBundleShortVersionString raw "$plist")" == "$version" ]]
[[ "$(plutil -extract CFBundleVersion raw "$plist")" == "$build" ]]
lipo "$verified/Contents/MacOS/GitX-Pro" -verify_arch "$arch"
shasum -a 256 "$archive"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'archive=%s\n' "$archive" >> "$GITHUB_OUTPUT"
fi
