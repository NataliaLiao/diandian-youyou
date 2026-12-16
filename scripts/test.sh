#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Works with Command Line Tools: no XCTest / full Xcode installation required.
OPTIONS=()
if [[ "${PETDUO_DISABLE_SWIFT_SANDBOX:-0}" == 1 ]]; then OPTIONS+=(--disable-sandbox); fi
swift build ${OPTIONS[@]+"${OPTIONS[@]}"}
BIN_PATH="$(swift build ${OPTIONS[@]+"${OPTIONS[@]}"} --show-bin-path)"
SOURCES=()
while IFS= read -r source; do SOURCES+=("$source"); done < <(find Sources/PetDuo -name '*.swift' ! -name PetDuoApp.swift | sort)
mkdir -p .build/checks
swiftc -D SWIFT_PACKAGE -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx13.0" \
  "${SOURCES[@]}" "$BIN_PATH/PetDuo.build/DerivedSources/resource_bundle_accessor.swift" \
  Tests/checks.swift -o .build/checks/PetDuoChecks
.build/checks/PetDuoChecks
for test in reading photo-ui; do
  swiftc -D SWIFT_PACKAGE -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx13.0" \
    "${SOURCES[@]}" "$BIN_PATH/PetDuo.build/DerivedSources/resource_bundle_accessor.swift" \
    "Tests/$test.swift" -o ".build/checks/$test"
  ".build/checks/$test"
done
python3 Tests/test-installer.py
