Retire the Claude machine-check owner helper and session-title hook wrapper.
On dispatcher v2 roots, hq-hook decides machine-check ownership and handles
SessionStart and UserPromptSubmit titles natively. Both session-title registry
entries stay enabled.
