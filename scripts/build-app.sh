#!/bin/zsh
set -e
cd "${0:A:h:h}"
bundle="$PWD/.build/Rulebook Converter.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
# Remove the launcher used by early versions of the generated bundle.
rm -f "$bundle/Contents/MacOS/launch"
rm -f "$bundle/Contents/cli-path" "$bundle/Contents/codex-path"
cache="$(mktemp -d "${TMPDIR:-/tmp}/rulebook-swift.XXXXXX")"
trap 'rm -rf "$cache"' EXIT
swiftc -module-cache-path "$cache" app/Sources/*.swift -o "$bundle/Contents/MacOS/RulebookApp"
iconset="$cache/AppIcon.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" app/Resources/AppIcon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    retina=$((size * 2))
    sips -z "$retina" "$retina" app/Resources/AppIcon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$bundle/Contents/Resources/AppIcon.icns"
cp app/Resources/Info.plist "$bundle/Contents/Info.plist"
# Capture the installed CLI and PATH for Finder launches.
printf '%s\n' "$PATH" > "$bundle/Contents/Resources/cli-path"
printf '%s\n' "$(command -v codex || true)" > "$bundle/Contents/Resources/codex-path"
codesign --force --sign - "$bundle"
echo "$bundle"
