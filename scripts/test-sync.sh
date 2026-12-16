#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
OPTIONS=()
if [[ "${PETDUO_DISABLE_SWIFT_SANDBOX:-0}" == 1 ]]; then OPTIONS+=(--disable-sandbox); fi
swift build ${OPTIONS[@]+"${OPTIONS[@]}"}
BIN_PATH="$(swift build ${OPTIONS[@]+"${OPTIONS[@]}"} --show-bin-path)"
SOURCES=()
while IFS= read -r source; do SOURCES+=("$source"); done < <(find Sources/PetDuo -name '*.swift' ! -name PetDuoApp.swift | sort)
mkdir -p .build/checks
swiftc -D SWIFT_PACKAGE -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx13.0" \
 "${SOURCES[@]}" "$BIN_PATH/PetDuo.build/DerivedSources/resource_bundle_accessor.swift" \
 Tests/sync-integration.swift -o .build/checks/SyncIntegration
(cd server/cloudflare-worker && npm run typecheck && npm test && node test/native-integration.mjs)
swiftc -D SWIFT_PACKAGE -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx13.0" \
  "${SOURCES[@]}" "$BIN_PATH/PetDuo.build/DerivedSources/resource_bundle_accessor.swift" \
  Tests/photos.swift -o .build/checks/PhotoTests
(cd server/cloudflare-worker && node test/photo-native.mjs)
