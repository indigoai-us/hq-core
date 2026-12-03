# US-027 retired hook test-only fixtures

Frozen pre-US-027 copies kept strictly under core/scripts/tests/fixtures/ so tests for still-live libraries (hook-lib.sh, hook-timeout-watchdog.sh, mandatory-scope-authorizer.sh, hq-agent-session.sh, etc.) can exercise their harness behavior without weakening assertions. Never shipped in installed core.
