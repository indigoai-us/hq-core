#!/usr/bin/env bash
# hq-core: public
# Compat forwarder to native `hq core git-hooks-dispatcher` (hq-cli >=5.345.338, DEV-9960).
set -euo pipefail
HQ_ROOT="${HQ_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)}"
HQ_BIN=""
if [ -f "$HQ_ROOT/core/scripts/lib/resolve-hq-bin.sh" ]; then
  . "$HQ_ROOT/core/scripts/lib/resolve-hq-bin.sh"
  HQ_BIN="$(hq_resolve_bin 2>/dev/null || true)"
fi
if [ -z "$HQ_BIN" ]; then
  for d in /opt/homebrew/bin /usr/local/bin "$HOME/.local/bin" "$HOME/.hq/bin"; do
    if [ -x "$d/hq" ]; then HQ_BIN="$d/hq"; break; fi
  done
fi
if [ -z "$HQ_BIN" ]; then
  HQ_BIN="$(command -v hq 2>/dev/null || true)"
fi
if [ -z "$HQ_BIN" ]; then
  echo "hq-core: hq CLI not found on PATH; cannot run git-hooks-dispatcher" >&2
  exit 1
fi
exec "$HQ_BIN" core --hq-root "$HQ_ROOT" git-hooks-dispatcher "$@"
