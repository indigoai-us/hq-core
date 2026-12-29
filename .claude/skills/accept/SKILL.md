---
name: accept
description: Accept HQ membership invites from a magic link or raw token.
allowed-tools: Bash, Read
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity. Requires hq CLI."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
  hq_requires: "hq-cli"
---

# /accept — Accept a Membership Invite

Accept a vault-backed membership invite using a magic link or raw token.

**Usage:**
```
/accept <token-or-magic-link>
```

## Process

1. **Parse token** — extracts raw token from `hq://accept/<token>` or raw input
2. **Resolve caller** — reads the Cognito session from `~/.hq/cognito-tokens.json`
3. **Call vault-service** — via `VaultClient.acceptInvite()` from `@indigoai-us/hq-cloud`
4. **Print result** — company details, role, and sync hint

## Implementation

```typescript
import { accept } from "@indigoai-us/hq-cloud";

const result = await accept({
  tokenOrLink: "hq://accept/tok_abc123",
  callerUid: "<caller-person-uid>",
  vaultConfig: { apiUrl, authToken },
});

console.log(`Joined ${result.companySlug} as ${result.membership.role}`);
```

## Output Format

### On success:
```
Invite accepted!

Company: Acme Corp (acme)
UID: cmp_abc123
Role: member

The company's files arrive on this computer by themselves. Run /hq-sync if they do not.
```

### On error:
```
This invite was already accepted.
```
```
Invite not found or expired.
```
```
This invite was for a different person.
```

## Notes

- Accepts both `hq://accept/<token>` magic links and raw tokens
- Caller's Cognito identity is verified against the invite target
- After accepting, the company's files arrive by themselves while HQ is running. If `companies/<slug>/` is not there after a few minutes, run `/hq-sync`

## See also

- `/onboard` — set up your own company
- `/hq-whoami` — confirm which identity accepted
