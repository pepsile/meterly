#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
output="${1:-$root/.build/Meterly-Windows-Collector.zip}"
mkdir -p "$(dirname -- "$output")"
output="$(cd "$(dirname -- "$output")" && pwd)/$(basename -- "$output")"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

cp "$root/scripts/collector_update.py" "$root/scripts/install-collector.py" "$root/scripts/windows/install-collector.ps1" "$root/usage.30s.py" \
    "$root/pricing.json" "$root/pricing_overrides.json" "$stage/"
(
    cd "$stage"
    zip -q bundle.zip collector_update.py install-collector.py install-collector.ps1 usage.30s.py pricing.json pricing_overrides.json
)
mv -f "$stage/bundle.zip" "$output"
printf '%s\n' "$output"
