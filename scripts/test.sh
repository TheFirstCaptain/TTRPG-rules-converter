#!/bin/zsh
set -e
cd "${0:A:h:h}"
export PYTHONDONTWRITEBYTECODE=1
cache="$(mktemp -d "${TMPDIR:-/tmp}/rulebook-test.XXXXXX")"
trap 'rm -rf "$cache"' EXIT
export RULEBOOK_TEST_MODULE_CACHE="$cache/modules"
python3 -m unittest discover -s tests -v
swiftc -module-cache-path "$RULEBOOK_TEST_MODULE_CACHE" -typecheck app/Sources/*.swift
swiftc -module-cache-path "$RULEBOOK_TEST_MODULE_CACHE" -typecheck tools/progress.swift
swiftc -module-cache-path "$RULEBOOK_TEST_MODULE_CACHE" app/Sources/ProjectPaths.swift app/Sources/ProjectImporter.swift app/Sources/ProjectState.swift app/Sources/BackendClient.swift tests/swift/main.swift -o "$cache/import-tests"
"$cache/import-tests"
