@echo off
rem The tracked Codex Windows entry point launches the stable Rust hook engine.
rem Codex passes the event as argv[1] and streams its hook payload on stdin.
rem Keep LF line endings and avoid labels so cmd.exe works with the checkout.
setlocal EnableExtensions DisableDelayedExpansion
set "HQ_CODEX_EVENT=%~1"
rem Only registered event names reach the engine. On an unlabeled call read
rem stdin as data using a fixed program, never through cmd expansion.
set "HQ_CODEX_REGISTERED_EVENT="
for %%E in (PreToolUse SessionStart UserPromptSubmit PostToolUse Stop PreCompact SessionEnd SubagentStop) do if /i "%HQ_CODEX_EVENT%"=="%%E" set "HQ_CODEX_REGISTERED_EVENT=1"
if not defined HQ_CODEX_REGISTERED_EVENT (
  if not defined SystemRoot (
    echo HQ Codex hook could not read its event - run hq rescue -y ^&^& hq reindex 1>&2
    exit /b 2
  )
  "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -NonInteractive -Command "try { $payload = [Console]::In.ReadToEnd(); $quote = [string][char]34; foreach ($marker in 'tool_name', 'toolName', 'PreToolUse', 'pre_tool_use') { if ($payload.Contains($quote + $marker + $quote)) { exit 2 } }; try { $body = ConvertFrom-Json -InputObject $payload -ErrorAction Stop } catch { if ($payload -match 'tool|pre|\\u') { exit 2 }; exit 0 }; if ($null -ne $body) { foreach ($field in 'tool_name', 'toolName', 'tool_input', 'toolInput') { if ($null -ne $body.PSObject.Properties[$field]) { exit 2 } }; if ($body.hook_event_name -eq 'PreToolUse' -or $body.hook_event_name -eq 'pre_tool_use' -or $body.hookEventName -eq 'PreToolUse' -or $body.hookEventName -eq 'pre_tool_use') { exit 2 } }; exit 0 } catch { exit 2 }" 2>nul
  if errorlevel 1 (
    echo HQ Codex hook could not verify a non-tool event - run hq rescue -y ^&^& hq reindex 1>&2
    exit /b 2
  )
  echo HQ Codex hook is missing a registered event - run hq rescue -y ^&^& hq reindex 1>&2
  exit /b 0
)
set "HQ_CODEX_FAULT=0"
if /i "%HQ_CODEX_EVENT%"=="PreToolUse" set "HQ_CODEX_FAULT=2"
if defined HQ_LEGACY_HOOK_FORWARDER (
  echo HQ codex hook: native launcher re-entered - run hq rescue -y ^&^& hq reindex 1>&2
  exit /b %HQ_CODEX_FAULT%
)
set "HQ_LEGACY_HOOK_FORWARDER=1"
for %%D in ("%~dp0..\..") do set "HQ_CODEX_ROOT=%%~fD"
rem Avoid a trailing backslash before the closing argv quote. Keep drive roots absolute.
if "%HQ_CODEX_ROOT:~-2%"==":\" (
  set "HQ_CODEX_ROOT=%HQ_CODEX_ROOT%."
) else if "%HQ_CODEX_ROOT:~-1%"=="\" (
  set "HQ_CODEX_ROOT=%HQ_CODEX_ROOT:~0,-1%"
)
if not exist "%HQ_CODEX_ROOT%\core\core.yaml" (
  echo HQ codex hook: HQ core marker missing in the launcher checkout 1>&2
  exit /b %HQ_CODEX_FAULT%
)
if not defined USERPROFILE (
  echo HQ codex hook: USERPROFILE is unset and the stable hook engine cannot be located 1>&2
  exit /b %HQ_CODEX_FAULT%
)
set "HQ_CODEX_ENGINE=%USERPROFILE%\.hq\bin\hq-hook\stable\hq-hook.exe"
if not exist "%HQ_CODEX_ENGINE%" (
  echo HQ codex hook: stable hq-hook.exe is missing - run hq rescue -y ^&^& hq reindex 1>&2
  exit /b %HQ_CODEX_FAULT%
)
"%HQ_CODEX_ENGINE%" run --host codex "%HQ_CODEX_EVENT%" --hq-root "%HQ_CODEX_ROOT%"
if not errorlevel 0 (
  echo HQ codex hook: the native hook engine ended unexpectedly - run hq rescue -y ^&^& hq reindex 1>&2
  exit /b %HQ_CODEX_FAULT%
)
if errorlevel 3 (
  echo HQ codex hook: the native hook engine failed - run hq rescue -y ^&^& hq reindex 1>&2
  exit /b %HQ_CODEX_FAULT%
)
if errorlevel 2 exit /b 2
if errorlevel 1 (
  echo HQ codex hook: the native hook engine failed - run hq rescue -y ^&^& hq reindex 1>&2
  exit /b %HQ_CODEX_FAULT%
)
exit /b 0
