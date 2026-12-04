#!/usr/bin/env bash
set -euo pipefail

# Even a broken guard must never reach a real build or submission.
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
printf '#!/bin/sh\nexit 99\n' > "$scratch/xcodebuild"
chmod +x "$scratch/xcodebuild"
ln -s xcodebuild "$scratch/swift"
reject() {
  local expected=$1 status=0 output
  shift
  output=$(env -i PATH="$scratch:/usr/bin:/bin" RELEASE_MODE=public \
    BUILD_DIR="$scratch/build" RELEASE_DIR="$scratch/release" "$@" \
    /bin/bash script/package_dmg.sh 2>&1) || status=$?
  if [[ $status != 2 || "$output" != *"$expected"* || -e "$scratch/release" ]]; then
    echo "Expected rejection for $expected, got $status ($output)" >&2
    exit 1
  fi
}
reject DEVELOPER_ID_APPLICATION
reject DEVELOPER_ID_APPLICATION DEVELOPER_ID_APPLICATION=- NOTARYTOOL_PROFILE=fixture
reject 'notarization credentials' DEVELOPER_ID_APPLICATION='Developer ID Application: Fixture' APP_STORE_CONNECT_KEY_ID=partial
reject 'Application identity' DEVELOPER_ID_APPLICATION=invalid NOTARYTOOL_PROFILE=fixture
reject RELEASE_MODE RELEASE_MODE=unknown
