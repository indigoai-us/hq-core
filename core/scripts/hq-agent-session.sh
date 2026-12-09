#!/usr/bin/env bash
# hq-core: public
# Compat forwarder to native `hq core agent-session` (hq-cli >=5.345.338).
set -euo pipefail
exec hq core agent-session "$@"
