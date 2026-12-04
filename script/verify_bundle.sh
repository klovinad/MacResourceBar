#!/usr/bin/env bash
set -euo pipefail

app=${1:?Pass a Release app bundle}
settings=$(xcodebuild -project NetworkMenuMonitor.xcodeproj -scheme NetworkMenuMonitor \
  -configuration Release -destination 'generic/platform=macOS' -showBuildSettings)
for pair in MARKETING_VERSION:CFBundleShortVersionString CURRENT_PROJECT_VERSION:CFBundleVersion; do
  key=${pair%%:*}
  field=${pair#*:}
  expected=$(awk -v key="$key" '$1 == key && $2 == "=" {print $3}' <<< "$settings" | sort -u)
  actual=$(/usr/libexec/PlistBuddy -c "Print :$field" "$app/Contents/Info.plist")
  if [[ -z "$expected" || "$actual" != "$expected" ]]; then
    echo "$field is '$actual', expected '$expected' from $key" >&2
    exit 1
  fi
done
archs=$(lipo -archs "$app/Contents/MacOS/MacResourceBar")
for required in arm64 x86_64; do
  if [[ " $archs " != *" $required "* ]]; then
    echo "Missing $required in $archs" >&2
    exit 1
  fi
done
