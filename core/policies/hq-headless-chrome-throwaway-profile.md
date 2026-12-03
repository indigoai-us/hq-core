---
id: hq-headless-chrome-throwaway-profile
title: Headless Chrome screenshot runs use a throwaway profile
when: screenshot || chrome || headless
on: [PreToolUse, AssistantIntent]
enforcement: soft
public: true
version: 1
---

## Rule

Headless Chrome screenshot, print-to-pdf, and dump-dom runs must pass `--user-data-dir` to a directory created for that run, plus `--no-first-run`, and must delete that directory when the run ends. Do not use the default Chrome-headless cache profile. Prefer `core/scripts/hq-headless-screenshot.sh` for screenshots.

## Rationale

Default headless Chrome writes a new scoped_dir cache per run that is never deleted.
