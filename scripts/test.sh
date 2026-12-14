#!/usr/bin/env bash
# Circuit tests (nargo) and the v1 scenario tests with gas logs (forge). Logs go to runs/.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
export SKIP_DOTENV=1
export FOUNDRY_ALLOW_PATHS="[$(realpath "$here/vendor/privacy-pools-core")]"
NARGO=${NARGO:-$HOME/.nargo-versions/1.0.0/bin/nargo}
mkdir -p "$here/runs"
(cd "$here/circuits/migrate" && "$NARGO" test) 2>&1 | tee "$here/runs/nargo-test.log"
(cd "$here/contracts" && forge test -vv) 2>&1 | tee "$here/runs/forge-test.log"
grep -E '^\s+gas |proof bytes' "$here/runs/forge-test.log"
