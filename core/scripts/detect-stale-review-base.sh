#!/usr/bin/env bash
# hq-core: public
# Compat forwarder to native `hq core detect-stale-review-base` (DEV-9961).
set -euo pipefail
exec hq core detect-stale-review-base "$@"
