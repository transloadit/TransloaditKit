#!/usr/bin/env bash
# Compares the requests TransloaditKit sends with Transloadit's public OpenAPI document.
# Usage: Tests/APICoverage/run.sh [--update]
#   --update             rewrite Tests/APICoverage/baseline.txt
#   TRANSLOADIT_OPENAPI  path to a local copy of the document; downloaded when unset
set -euo pipefail
[[ "${TRANSLOADIT_OPENAPI:-/}" == /* ]] || export TRANSLOADIT_OPENAPI="$PWD/$TRANSLOADIT_OPENAPI"
cd "$(dirname "$0")/../.."

case "${1:-}" in
  "") unset API_COVERAGE_UPDATE ;;
  --update) export API_COVERAGE_UPDATE=1 ;;
  *) echo "Usage: $0 [--update]" >&2; exit 2 ;;
esac

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

if [[ -z "${TRANSLOADIT_OPENAPI:-}" ]]; then
  export TRANSLOADIT_OPENAPI="$tmp/openapi.json"
  curl --fail --silent --show-error --location --max-time 60 \
    https://api2.transloadit.com/openapi.json --output "$TRANSLOADIT_OPENAPI"
fi

# Swift's Mirror cannot list methods, so the compiler lists the public API instead.
# The command can fail on SwiftPM's generated test modules after writing the SDK's file,
# so look at what happened to the SDK's module instead of the exit code.
swift package dump-symbol-graph --skip-synthesized-members >"$tmp/log" 2>&1 || true
symbols="$(sed -n 's/^Files written to //p' "$tmp/log")"
if [[ -z "$symbols" ]] || grep -q "Failed to emit symbol graph for 'TransloaditKit'" "$tmp/log"; then
  cat "$tmp/log" >&2
  exit 1
fi
export API_COVERAGE_SYMBOLS="$symbols/TransloaditKit.symbols.json"

swift test --filter APICoverageTests
