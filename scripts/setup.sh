#!/usr/bin/env bash
# One-time setup: fetch privacy-pools-core at its pinned commit, install the kit's JavaScript dependencies, compile
# the migration statement and generate its verifiers.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
export SKIP_DOTENV=1
bash "$here/scripts/fetch-ppc.sh"
(cd "$here/js" && npm ci --ignore-scripts --no-audit --no-fund)
bash "$here/scripts/build-circuit.sh"
