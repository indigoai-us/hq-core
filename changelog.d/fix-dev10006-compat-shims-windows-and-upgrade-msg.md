---
type: fix
---
- Added Windows Desktop App toolchain (`$HOME/AppData/Local/IndigoHQ/toolchain/npm-prefix`, `$HOME/AppData/Local/Indigo HQ/toolchain/npm-prefix` + sibling `node/`) and npm global (`$HOME/AppData/Roaming/npm`) fallback paths to all 10 `hq core` compat shims, and replaced the cryptic `unknown command` failure when no local `hq` meets `>=5.345.338` with a clear version-mismatch error pointing to `npm install -g @indigoai-us/hq-cli@latest` / `hq updates` (DEV-10006).
