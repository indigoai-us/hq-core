#!/usr/bin/env bash
# hq-core: public
# Compat forwarder to native `hq core detect-stale-review-base` (hq-cli >=5.345.338, DEV-9960/DEV-9963).
set -euo pipefail
HQ_ROOT="${HQ_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)}"
HQ_BIN=""
if [ -f "$HQ_ROOT/core/scripts/lib/resolve-hq-bin.sh" ]; then
  . "$HQ_ROOT/core/scripts/lib/resolve-hq-bin.sh"
  resolve_hq_bin || true
fi
if [ -z "$HQ_BIN" ]; then
  HQ_BIN="$(command -v hq 2>/dev/null || true)"
fi
if [ -z "$HQ_BIN" ]; then
  echo "hq-core: hq CLI not found on PATH; cannot run detect-stale-review-base" >&2
  exit 1
fi
exec "$HQ_BIN" core --hq-root "$HQ_ROOT" detect-stale-review-base "$@"
