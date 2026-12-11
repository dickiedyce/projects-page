#!/usr/bin/env bash
# Regenerates docs/screenshot.png for the README from the template + synthetic
# demo data (scripts/demo-data.json). No real project data is used.
#
# Run this whenever template.html's design changes — ideally as part of a
# release (see README / the release skill). Safe to run any time.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(dirname "$here")"
template="$root/template.html"
data="$here/demo-data.json"
out="$root/docs/screenshot.png"

mkdir -p "$root/docs"

# Ensure Playwright + Chromium are available (install once if missing).
if ! node -e "require.resolve('playwright')" >/dev/null 2>&1; then
  echo "installing playwright locally (dev dependency for the screenshot)..."
  npm install --no-save playwright >/dev/null 2>&1
fi
if ! npx playwright install chromium >/dev/null 2>&1; then
  echo "warning: 'playwright install chromium' returned non-zero; continuing" >&2
fi

node "$here/screenshot.mjs" "$template" "$data" "$out"
echo "updated $out"
