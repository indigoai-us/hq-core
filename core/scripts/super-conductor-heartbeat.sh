#!/usr/bin/env bash
# hq-core: public
# Compat forwarder to native `hq core super-conductor-heartbeat` (hq-cli >=5.345.338, DEV-9960/DEV-9963/DEV-9983/DEV-10006).
set -euo pipefail
HQ_ROOT="${HQ_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)}"
MIN_VER="5.345.338"

_hq_ver_ge() {
  local a="$1" b="$2" ap bp
  a="${a#v}"; b="${b#v}"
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

_hq_bin_version() {
  local bin="$1"
  [ -x "$bin" ] || return 1
  "$bin" --version 2>/dev/null | head -n 1 || true
}

_hq_bin_meets_min() {
  local v
  v="$(_hq_bin_version "$1" || true)"
  [ -n "$v" ] && _hq_ver_ge "$v" "$MIN_VER"
}

_hq_is_windows() {
  case "$(uname -s 2>/dev/null || true)" in
    MINGW*|MSYS*|CYGWIN*) return 0 ;;
    *) return 1 ;;
  esac
}

_hq_path_safe() {
  _hq_is_windows && return 0
  if declare -F hq_bin_path_is_safe >/dev/null 2>&1; then
    hq_bin_path_is_safe "$1"
  else
    return 0
  fi
}

HQ_BIN=""
if [ -f "$HQ_ROOT/core/scripts/lib/resolve-hq-bin.sh" ]; then
  . "$HQ_ROOT/core/scripts/lib/resolve-hq-bin.sh"
  resolve_hq_bin || true
fi
if [ -z "$HQ_BIN" ]; then
  HQ_BIN="$(command -v hq 2>/dev/null || true)"
fi

# If the first hq on PATH is older than 5.345.338 (e.g. stale ~/.hq/bin/hq,
# Homebrew, or npm global binary while the Desktop App toolchain has
# >=5.345.338), prefer a safe install directory carrying >=5.345.338
# across macOS, Linux, and Windows (DEV-9983, DEV-10006).
if [ -z "$HQ_BIN" ] || ! _hq_bin_meets_min "$HQ_BIN"; then
  for _dir in \
    "${HOME:+$HOME/Library/Application Support/Indigo HQ/toolchain/npm-global/bin}" \
    "${HOME:+$HOME/AppData/Local/IndigoHQ/toolchain/npm-prefix}" \
    "${HOME:+$HOME/AppData/Local/Indigo HQ/toolchain/npm-prefix}" \
    "${HOME:+$HOME/AppData/Roaming/npm}" \
    "${HOME:+$HOME/.local/bin}" \
    "${HOME:+$HOME/.npm-global/bin}" \
    "/opt/homebrew/bin" \
    "/usr/local/bin"; do
    [ -n "$_dir" ] && [ -x "$_dir/hq" ] || continue
    _hq_path_safe "$_dir" && _hq_path_safe "$_dir/hq" || continue
    _try_path="$PATH"
    case "$_dir" in
      */npm-global/bin)
        _tnode="${_dir%/npm-global/bin}/node/bin"
        if [ -x "$_tnode/node" ] && _hq_path_safe "$_tnode" && _hq_path_safe "$_tnode/node"; then
          _try_path="$_tnode:$_dir:$_try_path"
        else
          _try_path="$_dir:$_try_path"
        fi
        ;;
      */npm-prefix)
        _tnode="${_dir%/npm-prefix}/node"
        if ([ -x "$_tnode/node.exe" ] || [ -x "$_tnode/node" ]) && _hq_path_safe "$_tnode"; then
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
  echo "hq-core: hq CLI not found on PATH; cannot run super-conductor-heartbeat." >&2
  echo "Install or upgrade HQ CLI (>=$MIN_VER): npm install -g @indigoai-us/hq-cli@latest  (or run: hq updates)" >&2
  exit 1
fi
if ! _hq_bin_meets_min "$HQ_BIN"; then
  _found_ver="$(_hq_bin_version "$HQ_BIN" || true)"
  echo "hq-core: super-conductor-heartbeat requires hq CLI >=$MIN_VER, but found ${_found_ver:-unknown} at $HQ_BIN (no >=$MIN_VER install found)." >&2
  echo "Upgrade with: npm install -g @indigoai-us/hq-cli@latest  (or run: hq updates)" >&2
  exit 1
fi
exec "$HQ_BIN" core --hq-root "$HQ_ROOT" super-conductor-heartbeat "$@"
