#!/usr/bin/env bash
# Prints docs/report/report.html to docs/REPORT.pdf with headless Chrome
# (or Chromium: set CHROME=/path/to/chrome). The report shows docs/ER.png.
set -euo pipefail
cd "$(dirname "$0")"
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
"$CHROME" --headless=new --disable-gpu --no-pdf-header-footer \
  --print-to-pdf="$PWD/../REPORT.pdf" "file://$PWD/report.html" 2>/dev/null
echo "wrote docs/REPORT.pdf"
