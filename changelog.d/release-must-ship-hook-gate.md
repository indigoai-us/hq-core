### Fixed

- A release can no longer go out without `.claude/hooks/hook-gate.sh`. The promote workflow now checks the release tree and stops if the file is missing, empty, not executable or a symlink. v17.1.0 shipped without it, and agent boxes on the older hook adapter blocked every tool call until their next update.
