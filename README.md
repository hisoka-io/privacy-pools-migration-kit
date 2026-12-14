# privacy-pools-migration-kit

A working kit for moving notes out of a Privacy Pools v1 pool (Groth16 over BN254) into a new pool with a
time-limited migration circuit. The new pool admits a note only on a proof in its own proof system, made against a
state root it froze from the old pool at wind-down; the old pool's nullifier set stays the single spent-set, so a
note moves once and cannot also leave the old way; the label rides along, so the association set carries over. The
kit runs on Privacy Pools' own open code (`0xbow-io/privacy-pools-core`), deployed on a local anvil chain with 32
deposits and real v1 proofs from the upstream ceremony keys, and it counts the anonymity set before and after.

**Headline.** Moving one v1 note costs 1,192,870 to 1,224,823 execution gas with the optimized UltraHonk verifier
(forge, MEASURED); the full transaction on anvil, calldata included, is 1,404,639 to 1,438,071 gas (ESTIMATE, local
chain). On the demo chain a migrated 1 ETH note keeps 15 candidate leaves with its value public (MEASURED) and 28
with the value private (DERIVED for the mode B design), when an address with no link to the pool submits it. Scope:
Privacy Pools v1 at `df4bf730` on a local anvil chain, step 2 of 3.

**Status: experimental, step 2 of 3.** The migration statement is written in Noir and proven with UltraHonk
(BN254) so the statement, the nullifier coupling and the gas plumbing are checked end to end. Step 3 swaps the new
pool's proof system to Groth16 over BLS12-381 behind the same verifier interface
([docs/DESIGN.md](docs/DESIGN.md) section 9); that is the next milestone. This is research code for local chains.

## Run it

Needs Foundry 1.3.2 (forge, anvil, cast), Node with npm (tested with Node 25) and yarn 1.22, nargo 1.0.0 and bb 5.3.0
(paths via `NARGO` and `BB`, defaults `~/.nargo-versions/1.0.0/bin/nargo` and `~/.bb-versions/5.3.0/bb`), `flock`
and `git`. About 1.5 GB of disk, most of it upstream `node_modules`.

```bash
bash scripts/setup.sh         # fetch privacy-pools-core at df4bf730, install, compile the circuit, generate verifiers
bash scripts/test.sh          # nargo tests, then forge tests with the gas lines
bash scripts/demo-anvil.sh    # anvil on port 31517: v1 + 32 deposits, wind-down, 4 migrations, anonymity table
```

The forge tests run with `ffi = true` (`contracts/foundry.toml`): they call `node js/kit.mjs`, which runs nargo, bb and
snarkjs to build the proofs.
[REPRODUCE.md](REPRODUCE.md) lists what each step prints and where.

## Headline numbers

| What | Result | Tag |
|---|---:|---|
| gas per migrated note, `migrate` with the optimized UltraHonk verifier | 1,192,870 to 1,224,823 | MEASURED (forge, execution gas) |
| of which, empty tree: migration proof verify / v1 escrow release / the rest | 718,488 / 424,894 / 81,441 | MEASURED / MEASURED / DERIVED |
| gas per migrated note with the standard UltraHonk verifier | 2,814,772 to 2,866,832 | MEASURED |
| transaction gas of the four demo migrations on anvil (calldata-dependent, 4 runs) | 1,404,639 to 1,438,071 | ESTIMATE |
| migration circuit | 66,982 UltraHonk gates, 69 Poseidon hashes, 9,152-byte proof, about 1.3 s to prove on 16 cores, lightly loaded | MEASURED |
| checks | 14 of 14 circuit tests, 23 of 23 contract tests, 12 of 12 planted faults caught | MEASURED |
| anonymity set of a 1 ETH note at migration, full value public / value private, submitted by an address with no link to the pool | 15 / 28 snapshot leaves | MEASURED on the demo chain (a relayer account submits), DERIVED for the private-value column |
| anonymity set of an odd-amount note, same conditions | 2 / 28 snapshot leaves | same |
| the same two notes if the depositor's own address submits the migration | 4 / 4 and 1 / 3 | DERIVED from the same chain data |

Every anonymity figure assumes the submitting address carries no link to the pool: tx.from is public, and a
depositor who submits from its own address narrows the set to its own deposits (last row). In mode A the v1 Groth16
verifier stays live for the old pool's whole life; the window bounds what the new pool accepts, and the mode B design
is where the old verifier's time limit becomes a contract property.

Details, methods and logs: [RESULTS.md](RESULTS.md). Design: [docs/DESIGN.md](docs/DESIGN.md).

## How it works

One migration is one transaction carrying two proofs (mode A, for v1 pools as deployed):

1. a v1 full-value withdraw whose processooor is `MigrationPool` and whose `data` is the new commitment: it spends
   the nullifier hash in v1 and releases the funds, the only way v1 lets funds leave;
2. a migration proof (`circuits/migrate`) that the same note, with the same nullifier hash and value, sits under the
   frozen snapshot root, that its label sits under the live association-set root, and that the new commitment holds
   the same value and label under fresh secrets.

`MigrationPool` inserts the new commitment only when the migration proof verifies against its own snapshot. The
design note covers the window, late users, the ragequit path, association-set carry-over, a private-value variant
for pools built with a migration hook (mode B), and the step-3 interface.

## Layout

```
circuits/migrate/        Noir migration statement and its tests
contracts/src/           MigrationPool.sol (verifiers are generated into src/generated/ by build-circuit.sh)
contracts/script/        KitFlow.sol (the shared v1 scenario), Demo.s.sol (anvil broadcast)
contracts/test/          Migration.t.sol
js/                      kit.mjs (LeanIMT paths, v1 and migration proving), anonymity.mjs, bench.mjs
scripts/                 setup, fetch (pinned commit, sha256-checked keys), build, test, demo
docs/DESIGN.md           design note
```

## Builds on

- Privacy Pools v1 by 0xbow and Wonderland: `0xbow-io/privacy-pools-core` (Apache-2.0), fetched at a pinned commit.
  Its generated Groth16 verifiers and circomlib are GPL-3.0; setup fetches them and they stay outside this
  repository.
- Kobi Gurkan, "Migrating from BN254, Without Panicking" (zkSecurity, 2026-12-09), for the time-limited migration
  circuit idea.
- Zcash ZIP 308 (Sprout to Sapling migration) and the Ironwood quantum-recoverability design, for migration
  policy.
- `noir-lang/poseidon` (Apache-2.0), zk-kit LeanIMT by Privacy and Scaling Explorations (MIT),
  `poseidon-solidity` by Chance Hudson (MIT), `poseidon-lite` (MIT), viem (MIT), Aztec's barretenberg `bb` for the
  UltraHonk verifiers (Apache-2.0), snarkjs by iden3 (GPL-3.0, run as an external program), Foundry.

Full list with links and what was taken from each: [SOURCES.md](SOURCES.md).

## Licence

Apache-2.0 ([LICENSE](LICENSE)), matching the base it builds on. Third-party notices: [NOTICE](NOTICE).
