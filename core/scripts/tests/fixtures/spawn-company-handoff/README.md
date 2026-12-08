# Legacy hook session writer fixture

The spawn handoff and first-prompt company binding tests check legacy shell
routing and its metadata and capability effects on temporary checkouts.
They use the real legacy session writer captured from
hq-core-staging commit 16d020f85efbec39ef2aae1b876bec07856a7122, path core/scripts/hq-session.sh.
SHA-256 is 5e144ba5350b715280438d8dea6a7caa78db660a06137bd79d083e69cd2fb47a.

The fixture keeps the shell implementation previously used by both tests.
Production session forwarding now requires a newer native CLI. The fixture
allows the legacy hook assertions to run under the older CI CLI and a test-owned
PATH. Forwarder coverage and released CLI compatibility are verified separately.
