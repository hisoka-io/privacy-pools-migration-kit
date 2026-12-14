#!/usr/bin/env bash
# Compile the migration statement and generate its UltraHonk Solidity verifiers (standard and --optimized, both with
# the ZK evm target). Toolchain: nargo 1.0.0 and bb 5.3.0, called by path (NARGO, BB override).
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
NARGO=${NARGO:-$HOME/.nargo-versions/1.0.0/bin/nargo}
BB=${BB:-$HOME/.bb-versions/5.3.0/bb}
"$NARGO" --version | head -1
"$BB" --version
cd "$here/circuits/migrate"
"$NARGO" compile
"$BB" write_vk -b target/migrate.json -o target -t evm
gen="$here/contracts/src/generated"
mkdir -p "$gen"
"$BB" write_solidity_verifier -k target/vk -o "$gen/MigrationVerifier.sol" -t evm
"$BB" write_solidity_verifier -k target/vk -o "$gen/MigrationVerifierOptimized.sol" -t evm --optimized
"$BB" gates -b target/migrate.json -t evm 2>/dev/null || "$BB" gates -b target/migrate.json
sha256sum target/vk "$gen"/*.sol
