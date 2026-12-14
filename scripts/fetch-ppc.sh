#!/usr/bin/env bash
# Fetch privacy-pools-core (Apache-2.0; its generated verifiers and circomlib are GPL-3.0 and stay in vendor/, never
# in this repo) at a pinned commit, install its JavaScript dependencies and build its contracts.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
PPC_COMMIT=df4bf730214bf9d0c717a9258f7a74861758c269
dest=${PPC_DIR:-$here/vendor/privacy-pools-core}
mkdir -p "$here/vendor"
if [ ! -d "$dest/.git" ]; then
  mkdir -p "$dest"
  git -C "$dest" init -q
  git -C "$dest" remote add origin https://github.com/0xbow-io/privacy-pools-core
fi
git -C "$dest" fetch -q --depth 1 origin "$PPC_COMMIT"
git -C "$dest" checkout -q --detach "$PPC_COMMIT"
[ "$(git -C "$dest" rev-parse HEAD)" = "$PPC_COMMIT" ] || { echo "fetch-ppc: wrong commit" >&2; exit 1; }
# Upstream tracks two .env.example templates; remove them by name, unread, so no tool ever loads one.
rm -f "$dest/packages/contracts/.env.example" "$dest/packages/sdk/.env.example"
if find "$dest" -maxdepth 4 -name '.env*' -not -path '*/node_modules/*' | grep -q .; then
  echo "fetch-ppc: upstream tree carries an .env file; refusing to continue" >&2; exit 1; fi
sha() { sha256sum "$dest/$1" | cut -d' ' -f1; }
check() { [ "$(sha "$1")" = "$2" ] || { echo "fetch-ppc: sha256 mismatch on $1" >&2; exit 1; }; }
check packages/circuits/trusted-setup/final-keys/withdraw.zkey   2a893b42174c813566e5c40c715a8b90cd49fc4ecf384e3a6024158c3d6de677
check packages/circuits/trusted-setup/final-keys/commitment.zkey 494ae92d64098fda2a5649690ddc5821fcd7449ca5fe8ef99ee7447544d7e1f3
check packages/circuits/build/withdraw/withdraw_js/withdraw.wasm 36cda22791def3d520a55c0fc808369cd5849532a75fab65686e666ed3d55c10
check packages/circuits/build/commitment/commitment_js/commitment.wasm 254d2130607182fd6fd1aee67971526b13cfe178c88e360da96dce92663828d8
(cd "$dest" && SKIP_DOTENV=1 yarn install --frozen-lockfile --ignore-scripts --network-timeout 600000)
# forge mangles a remapping target that ends in ".sol/"; give lean-imt.sol a plain alias next to the clone.
ln -sfn "$dest/node_modules/@zk-kit/lean-imt.sol" "$here/vendor/lean-imt-sol"
[ "$dest" = "$here/vendor/privacy-pools-core" ] || ln -sfn "$dest" "$here/vendor/privacy-pools-core"
echo "fetch-ppc: privacy-pools-core $PPC_COMMIT ready in $dest"
