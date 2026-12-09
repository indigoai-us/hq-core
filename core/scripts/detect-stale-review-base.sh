#!/usr/bin/env bash
# hq-core: public
# Compat forwarder to native `hq core detect-stale-review-base` (hq-cli >=5.345.338, DEV-9960/DEV-9963/DEV-9983).
set -euo pipefail
HQ_ROOT="${HQ_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)}"
MIN_VER="5.345.338"

_hq_ver_ge() {
  local a="$1" b="$2" ap bp
  a="${a%%[-+]*}"; b="${b%%[-+]*}"
  while [ -n "$a" ] || [ -n "$b" ]; do
    ap="${a%%.*}"; bp="${b%%.*}"
    case "$a" in *.*) a="${a#*.}" ;; *) a="" ;; esac
    case "$b" in *.*) b="${b#*.}" ;; *) b="" ;; esac
    ap="${ap:-0}"; bp="${bp:-0}"
    case "$ap" in *[!0-9]*) return 1 ;; esac
    case "$bp" in *[!0-9]*) return 1 ;; esac
    if [ "$((10#$ap))" -gt "$((10#$bp))" ]; then return 0; fi
    if [ "$((10#$ap))" -lt "$((10#$bp))" ]; then return 1; fi
  done
  return 0
}

_hq_bin_meets_min() {
  local bin="$1" v
  [ -x "$bin" ] || return 1
  v="$("$bin" --version 2>/dev/null | head -n 1 || true)"
  [ -n "$v" ] && _hq_ver_ge "$v" "$MIN_VER"
}

HQ_BIN=""
if [ -f "$HQ_ROOT/core/scripts/lib/resolve-hq-bin.sh" ]; then
  . "$HQ_ROOT/core/scripts/lib/resolve-hq-bin.sh"
  resolve_hq_bin || true
fi
if [ -z "$HQ_BIN" ]; then
  HQ_BIN="$(command -v hq 2>/dev/null || true)"
fi

# If the first hq on PATH is older than 5.345.338 (e.g. stale ~/.hq/bin/hq or
# Homebrew binary while Desktop App toolchain has 5.345.338+), prefer a safe
# install directory carrying >= 5.345.338 (DEV-9983).
if [ -z "$HQ_BIN" ] || ! _hq_bin_meets_min "$HQ_BIN"; then
  for _dir in     "${HOME:+$HOME/Library/Application Support/Indigo HQ/toolchain/npm-global/bin}"     "${HOME:+$HOME/.local/bin}"     "${HOME:+$HOME/.npm-global/bin}"     "/opt/homebrew/bin"     "/usr/local/bin"; do
    [ -n "$_dir" ] && [ -x "$_dir/hq" ] || continue
    if declare -F hq_bin_path_is_safe >/dev/null 2>&1; then
      hq_bin_path_is_safe "$_dir" && hq_bin_path_is_safe "$_dir/hq" || continue
    fi
    _try_path="$PATH"
    case "$_dir" in
      */npm-global/bin)
        _tnode="${_dir%/npm-global/bin}/node/bin"
        if [ -x "$_tnode/node" ] && (! declare -F hq_bin_path_is_safe >/dev/null 2>&1 || (hq_bin_path_is_safe "$_tnode" && hq_bin_path_is_safe "$_tnode/node")); then
          _try_path="$_tnode:$_dir:$_try_path"
        else
          _try_path="$_dir:$_try_path"
        fi
        ;;
      *) _try_path="$_dir:$_try_path" ;;
    esac
    if PATH="$_try_path" _hq_bin_meets_min "$_dir/hq"; then
      HQ_BIN="$_dir/hq"
      PATH="$_try_path"
      export PATH
      break
    fi
  done
fi

if [ -z "$HQ_BIN" ]; then
  echo "hq-core: hq CLI not found on PATH; cannot run detect-stale-review-base" >&2
  exit 1
fi
exec "$HQ_BIN" core --hq-root "$HQ_ROOT" detect-stale-review-base "$@"
