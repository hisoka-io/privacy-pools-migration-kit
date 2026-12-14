# Reproduce

From a fresh clone, on Linux with the tools listed in the README. Every command writes its log under `runs/`
(ignored by git) or prints to the terminal.

## 1. Setup (about 6 minutes, network)

```bash
bash scripts/setup.sh
```

- `scripts/fetch-ppc.sh` clones `0xbow-io/privacy-pools-core` at `df4bf730214bf9d0c717a9258f7a74861758c269` into
  `vendor/privacy-pools-core` (set `PPC_DIR` to put it elsewhere; a symlink is made in `vendor/`), checks the sha256
  of the ceremony keys and circuit wasm it uses, removes the two tracked `.env.example` templates unread, and runs
  `yarn install --frozen-lockfile --ignore-scripts`.
- `npm ci` in `js/` installs `poseidon-lite` 0.3.0, `@zk-kit/lean-imt` 2.2.2 and `viem` 2.22.14 from the lock file.
- `scripts/build-circuit.sh` runs `nargo compile`, `bb write_vk -t evm`, and writes `MigrationVerifier.sol` and
  `MigrationVerifierOptimized.sol` (`--optimized`) into `contracts/src/generated/`. It prints the gate count
  (expect 66,982) and the sha256 of the verification key (expect `d568dbca21f3...`).

## 2. Tests and gas

```bash
bash scripts/test.sh
```

Expect `14 tests passed` from nargo and `23 passed; 0 failed` from forge, then the gas lines:

```
gas migrate (optimized verifier, empty tree): 1224823
gas migrate (optimized verifier, tree of one): 1192870
gas migrate (standard verifier, empty tree): 2866832
gas migrate (standard verifier, tree of one): 2814772
gas verify (standard): 2347777
gas verify (optimized): 718488
gas v1 full withdraw alone: 424894
migration proof bytes: 9152
```

"Empty tree" and "tree of one" name the new pool's tree before the migration. The proofs are randomised on
every run, and the execution gas figures above repeated exactly across our runs.

## 3. Anvil demo and anonymity accounting

```bash
bash scripts/demo-anvil.sh          # optional port argument, default 31517
```

Starts anvil (11 funded accounts: owner, ASP postman, 8 depositors, a relayer), broadcasts the scenario of
`contracts/script/Demo.s.sol` (v1 deployment, 32 deposits, association set, ragequit, partial withdraw, wind-down,
`MigrationPool` with the optimized verifier, four migrations submitted by the relayer), prints the receipt gas of
the proof-carrying transactions and each migration's calldata zero-byte count and calldata gas, replays the opening
migration and shows the revert (`0xb115d857`, `NullifierAlreadySpent()`), then runs `js/anonymity.mjs`, which
rebuilds the snapshot and association-set roots from the chain, checks them against the contracts, and prints the
table of RESULTS.md section 5 (also written to `runs/anonymity.json`). It stops anvil on exit.

## 4. Proof generation time

```bash
node js/bench.mjs 5
```

Prints the median, minimum and maximum wall clock of 5 migration proofs and 5 v1 withdraw proofs (each run
includes the process start).

## 5. Showing a test can fail

Delete one check and re-run the tests named in RESULTS.md section 4, for example remove the line
`if (_pub.oldStateRoot != snapshotRoot) revert SnapshotRootMismatch();` from `contracts/src/MigrationPool.sol`: then
`forge test --mt test_revert_postSnapshotNote` fails because the post-snapshot note migrates. Restore with
`git checkout -- contracts/src/MigrationPool.sol`.
