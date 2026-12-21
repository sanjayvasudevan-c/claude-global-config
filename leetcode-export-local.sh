#!/usr/bin/env bash
# Run this on YOUR computer (not a cloud server: Cloudflare blocks those).
# Usage: LEETCODE_SESSION='...' CSRFTOKEN='...' ./leetcode-export-local.sh
set -euo pipefail
: "${LEETCODE_SESSION:?set LEETCODE_SESSION}"
: "${CSRFTOKEN:?set CSRFTOKEN}"
pip install --user -q leetcode-export
"$HOME/.local/bin/leetcode-export" \
  --cookies "LEETCODE_SESSION=${LEETCODE_SESSION}; csrftoken=${CSRFTOKEN}" \
  --folder my-leetcode
echo "Done: ./my-leetcode"
