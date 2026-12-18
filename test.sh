#!/bin/bash
# The plain-logic tests: everything in Sources/Core (no AppKit, no app) with the checks in Tests/.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/glasskit-watch-tests.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
CORE=("$HERE"/Sources/Core/*.swift)
CHECKS=("$HERE"/Tests/*Checks.swift)
xcrun swiftc -swift-version 5 "${CORE[@]}" "${CHECKS[@]}" "$HERE/Tests/main.swift" -o "$WORK/watch-tests"
"$WORK/watch-tests"
