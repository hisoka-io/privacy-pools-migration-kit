#!/usr/bin/env bash
# End-to-end demo on a local anvil chain: Privacy Pools v1 with 32 deposits, wind-down, a frozen snapshot and four
# migrations into MigrationPool, then the anonymity-set accounting read back from the chain.
# Usage: scripts/demo-anvil.sh [port]   (default 31517). Gas from anvil receipts is an estimate, not a measurement.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
port=${1:-31517}
rpc=http://127.0.0.1:$port
export SKIP_DOTENV=1
export FOUNDRY_ALLOW_PATHS="[$(realpath "$here/vendor/privacy-pools-core")]"
mkdir -p "$here/runs"
if ss -ltn | grep -q ":$port "; then echo "demo: port $port is in use" >&2; exit 1; fi
anvil --port "$port" --chain-id 31337 --accounts 11 --silent &
anvil_pid=$!
trap 'kill $anvil_pid 2>/dev/null || true; wait $anvil_pid 2>/dev/null || true' EXIT
echo "demo: anvil pid $anvil_pid on $rpc"
for _ in $(seq 50); do cast chain-id --rpc-url "$rpc" >/dev/null 2>&1 && break; sleep 0.2; done

cd "$here/contracts"
forge script script/Demo.s.sol:Demo --rpc-url "$rpc" --broadcast --slow --ffi -q
run_json=broadcast/Demo.s.sol/31337/run-latest.json

echo "demo: transactions (receipt gasUsed, ESTIMATE on anvil)"
node -e '
const r = require(process.argv[1]);
const rows = r.transactions.map((t, i) => [
  t.transactionType === "CREATE" ? "create " + t.contractName : (t.function || "call " + t.contractName),
  r.receipts[i].gasUsed, t.hash]);
const count = {};
for (const [f] of rows) count[f] = (count[f] || 0) + 1;
for (const [f, g, h] of rows) if (/migrate|withdraw|ragequit|openWindow|create Migration|create HonkVerifier/.test(f))
  console.log(f.padEnd(70), BigInt(g).toString().padStart(9), h);
console.log("transaction count by function:", JSON.stringify(count));
for (const [i, t] of r.transactions.entries()) {
  if (!(t.function || "").startsWith("migrate(")) continue;
  const b = Buffer.from(t.transaction.input.slice(2), "hex");
  const zero = b.filter((x) => x === 0).length;
  const calldataGas = 4 * zero + 16 * (b.length - zero);
  const used = Number(BigInt(r.receipts[i].gasUsed));
  console.log("migrate calldata: bytes", b.length, "zero", zero, "calldata gas", calldataGas,
    "gasUsed - 21000 - calldata gas", used - 21000 - calldataGas);
}
' "$here/contracts/$run_json"

mig=$(node -e 'console.log(require(process.argv[1]).migrationPool)' "$here/runs/demo.json")
first=$(node -e '
const r = require(process.argv[1]);
const t = r.transactions.find((t) => (t.function || "").startsWith("migrate("));
console.log(t.hash);' "$here/contracts/$run_json")
input=$(cast tx "$first" input --rpc-url "$rpc")
from=$(cast tx "$first" from --rpc-url "$rpc")
echo "demo: replaying the first migration (expect a revert: the v1 nullifier is already spent)"
if out=$(cast call "$mig" "$input" --from "$from" --rpc-url "$rpc" 2>&1); then
  echo "demo: replay was accepted, which is wrong" >&2; exit 1
fi
echo "$out" | grep -o 'custom error 0x[0-9a-f]*\|NullifierAlreadySpent\|execution reverted[^\n]*' | head -1
echo "demo: NullifierAlreadySpent selector $(cast sig 'NullifierAlreadySpent()')"

node "$here/js/anonymity.mjs" --rpc "$rpc" --demo "$here/runs/demo.json" --out "$here/runs/anonymity.json"
