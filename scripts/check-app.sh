#!/bin/bash
# Check the actual app the user gets after unpacking the ZIP.
set -euo pipefail

app="${1:?Pass the path to Markintosh.app}"
samples="$(cd "$(dirname "$0")/../docs/samples" && pwd)"
plist="$app/Contents/Info.plist"
executable="$app/Contents/MacOS/Markintosh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

codesign --verify --deep --strict "$app"
test "$(plutil -extract CFBundleExecutable raw "$plist")" = Markintosh
test "$(plutil -extract CFBundleIdentifier raw "$plist")" = com.imadreamerboy.markintosh
test -s "$app/Contents/Resources/$(plutil -extract CFBundleIconFile raw "$plist")"
test -s "$app/Contents/Resources/ZIPFoundation-License.txt"

convert() {
    env -i HOME="$scratch" CFFIXED_USER_HOME="$scratch" LANG=en_US.UTF-8 PATH=/nonexistent \
        "$executable" --print-markdown "$@" > "$scratch/actual.md"
}

for file in "Survey notes.docx" Weather.csv; do
    convert "$samples/$file"
    cmp "$samples/${file%.*}.md" "$scratch/actual.md"
done

# The example PDF is a scan. Disabling recognition must leave no text.
if convert --text-only --pages 1 "$samples/Harbour log.pdf" 2> "$scratch/error"; then
    echo "Expected text-only mode to reject an image-only page." >&2
    exit 1
fi
test ! -s "$scratch/actual.md"
grep -Fq 'No selectable text' "$scratch/error"

# Vision can change between OS releases. Check the reading, not exact spacing.
convert --pages 1 "$samples/Harbour log.pdf"
grep -Fiq 'Low tide' "$scratch/actual.md"
grep -Fq '17:30' "$scratch/actual.md"
echo "Verified the app bundle, Office and CSV output, page selection and OCR."
