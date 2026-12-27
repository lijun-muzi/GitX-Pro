#!/bin/bash
# Build a locally signed release with the macOS Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")/.."
project=GitX/GitX.xcodeproj/project.pbxproj
setting() { awk -v key="$1" '$1==key {gsub(/[";]/,"",$3); print $3; exit}' "$project"; }
version=${RELEASE_VERSION:-$(setting MARKETING_VERSION)}
build=${RELEASE_BUILD:-$(setting CURRENT_PROJECT_VERSION)}
identifier=$(setting PRODUCT_BUNDLE_IDENTIFIER)
# Keep local builds native. CI always sets the target, independently of the host.
arch=${RELEASE_ARCH:-$(uname -m)}
case "$arch" in
  arm64|x86_64) ;;
  *) echo "Unsupported release architecture: $arch" >&2; exit 1 ;;
esac
if [[ "${GITHUB_ACTIONS:-}" == true && "$arch" != arm64 ]]; then
  echo "Only arm64 releases can be published." >&2
  exit 1
fi
# macOS Bash 3.2 does not reliably apply errexit to a standalone [[ ... ]].
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[0-9]+$ && -n "$identifier" ]] ||
  { echo "Invalid version, build or bundle identifier." >&2; exit 1; }
mkdir -p build/release
out=$(mktemp -d "$PWD/build/release/v$version.XXXXXX")
app="$out/GitX-Pro.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" "$out/AppIcon.iconset"
cp GitX/GitX/Assets.xcassets/AppIcon.appiconset/*.png "$out/AppIcon.iconset/"
iconutil -c icns "$out/AppIcon.iconset" -o "$contents/Resources/AppIcon.icns"
sources=()
while IFS= read -r -d '' file; do sources+=("$file"); done < <(find GitX/GitX -name '*.swift' -print0)
sdk=$(xcrun --sdk macosx --show-sdk-path)
printf 'Host %s, target %s-apple-macosx15.5, SDK %s\n' "$(uname -m)" "$arch" "$sdk"
xcrun --sdk macosx swiftc -O -j 5 -sdk "$sdk" -target "$arch-apple-macosx15.5" -swift-version 5 -parse-as-library \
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
unzip -tq "$archive"
ditto -x -k "$archive" "$out/verify"
verified="$out/verify/GitX-Pro.app"
codesign --verify --deep --strict "$verified"
plist="$verified/Contents/Info.plist"
check_plist() {
  local actual
  actual=$(plutil -extract "$1" raw "$plist")
  [[ "$actual" == "$2" ]] || { echo "Mismatched $1 in packaged app." >&2; exit 1; }
}
check_plist CFBundleIdentifier com.github.lijun-muzi.GitX-Pro
check_plist CFBundleShortVersionString "$version"
check_plist CFBundleVersion "$build"
check_plist CFBundleExecutable GitX-Pro
check_plist LSMinimumSystemVersion 15.5
binary="$verified/Contents/MacOS/GitX-Pro"
actual_arch=$(lipo -archs "$binary")
minos=$(otool -l "$binary" | awk '$1 == "minos" { print $2 }')
[[ "$actual_arch" == "$arch" && "$minos" == 15.5 ]] ||
  { echo "Unexpected binary target: $actual_arch macOS $minos" >&2; exit 1; }
checksum=$(shasum -a 256 "$archive")
printf '%s\n' "$checksum"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'archive=%s\ndigest=sha256:%s\n' "$archive" "${checksum%% *}" >> "$GITHUB_OUTPUT"
fi
