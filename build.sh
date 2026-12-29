#!/bin/bash
# Local, ad hoc signed build. Run from a checkout or the source ZIP.
set -euo pipefail

output="${1:-}"
if [[ -n "$output" && "$output" != /* ]]; then
    output="$PWD/$output"
fi
cd "$(dirname "$0")"
output="${output:-$(mktemp -d "$PWD/.build-app.XXXXXXXX")}"
mkdir -p "$output"
output="$(cd "$output" && pwd)"
name="Markintosh"
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
app="$output/$name.app"
zip="$output/Markintosh-$version-macOS-$(uname -m).zip"
if [[ -e "$app" || -e "$zip" ]]; then
    echo "Choose an output directory without a previous build." >&2
    exit 1
fi

swift build --disable-automatic-resolution -c release
bin="$(swift build -c release --show-bin-path)"
plutil -lint Info.plist
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
cp "$bin/Markintosh" "$app/Contents/MacOS/"
strip -x "$app/Contents/MacOS/Markintosh"
cp Resources/Markintosh.icns "$app/Contents/Resources/Markintosh.icns"
cp LICENSE "$app/Contents/Resources/License.txt"
cp .build/checkouts/ZIPFoundation/LICENSE "$app/Contents/Resources/ZIPFoundation-License.txt"
ditto "$bin/ZIPFoundation_ZIPFoundation.bundle" "$app/Contents/Resources/ZIPFoundation_ZIPFoundation.bundle"
codesign --force --timestamp=none --sign - "$app"
codesign --verify --deep --strict "$app"
ditto -ck --norsrc --noextattr --keepParent "$app" "$zip"
(
    cd "$output"
    archive="$(basename "$zip")"
    shasum -a 256 "$archive" > "$archive.sha256"
)
printf '%s\n' "$app" "$zip" "$zip.sha256"
