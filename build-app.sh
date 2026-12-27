#!/bin/zsh
set -e
cd "${0:A:h}"
bundle="$PWD/.build/Rulebook Converter.app"
mkdir -p "$bundle/Contents/MacOS"
cache="$(mktemp -d "${TMPDIR:-/tmp}/rulebook-swift.XXXXXX")"
trap 'rm -rf "$cache"' EXIT
swiftc -module-cache-path "$cache" RulebookApp.swift -o "$bundle/Contents/MacOS/RulebookApp"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>RulebookApp</string>
<key>CFBundleIdentifier</key><string>local.rulebook.converter</string>
<key>CFBundleName</key><string>Rulebook Converter</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
# Capture the installed CLI and PATH for Finder launches.
printf '%s\n' "$PATH" > "$bundle/Contents/cli-path"
printf '%s\n' "$(command -v codex || true)" > "$bundle/Contents/codex-path"
echo "$bundle"
