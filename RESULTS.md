# Results

Tags: **MEASURED** (run here; command and log named), **DERIVED** (arithmetic on measured inputs, formula shown),
**READ** (cited source with date), **INFERRED** (reasoning), **ESTIMATE** (local anvil receipts).
Machine: 16 cores, Linux (WSL2). Toolchain: forge and anvil 1.3.2, solc 0.8.28 (evm cancun, optimizer 10,000 runs),
nargo 1.0.0 (`275d3ab`), bb 5.3.0, Node 25, snarkjs 0.7.5 (from the fetched upstream, run as an external program).
Upstream: `0xbow-io/privacy-pools-core` at `df4bf730214bf9d0c717a9258f7a74861758c269`.

## 1. Scenario (MEASURED, `scripts/test.sh` and `scripts/demo-anvil.sh`)

Privacy Pools v1 (Entrypoint behind an ERC1967 proxy, `PrivacyPoolSimple` for ETH, the upstream Groth16 verifiers
from the ceremony keys) with 32 deposits from 8 accounts: 16 x 1 ETH, 8 x 0.5 ETH, 4 x 10 ETH, 4 odd amounts. The ASP
publishes an association set of 28 labels (labels 4, 13, 22, 31 left out). Before wind-down: one ragequit (note 5)
and one partial withdraw of 0.25 ETH from note 6, which leaves a 0.75 ETH change note. Then `windDownPool`, a
`MigrationPool` opens its window and freezes the root of the 33-leaf tree.

Real proofs throughout: v1 withdraw and ragequit proofs come from the upstream ceremony keys and verify in the
upstream verifier contracts; migration proofs come from `nargo execute` and `bb prove` and verify in the generated
UltraHonk verifiers.

## 2. Gas per migrated note

Execution gas, measured as the `gasleft()` difference around the call inside forge (no intrinsic or calldata gas).
Log: `runs/forge-test.log` (`scripts/test.sh`).

| Item | Gas | Tag |
|---|---:|---|
| `migrate`, optimized UltraHonk verifier, into an empty new tree | 1,224,823 | MEASURED |
| `migrate`, optimized UltraHonk verifier, into a tree of one | 1,192,870 | MEASURED |
| `migrate`, standard UltraHonk verifier, into an empty new tree | 2,866,832 | MEASURED |
| `migrate`, standard UltraHonk verifier, into a tree of one | 2,814,772 | MEASURED |
| migration proof verify alone, optimized verifier | 718,488 | MEASURED |
| migration proof verify alone, standard verifier | 2,347,777 | MEASURED |
| v1 full-value withdraw alone (the escrow-release part) | 424,894 | MEASURED |
| rest of `migrate` (checks, balance check, new-tree insert) with the optimized verifier | 81,441 | DERIVED: 1,224,823 - 718,488 - 424,894 |

The three-way split is approximate: the 424,894 comes from a direct depositor call with empty `data`, a different
call context from the v1 withdraw inside `migrate`.

These gas figures are unchanged by the Merkle select rewrite of section 3 (66,982 gates, down from 126,438). The
UltraHonk verifier's cost follows the power-of-two circuit size, and both counts round up to 2^17 (DERIVED:
65,536 < 66,982 <= 126,438 <= 131,072).

Transaction gas on the local anvil chain (receipt `gasUsed`, includes intrinsic and calldata gas; the four demo
migrations, optimized verifier): 1,404,639 to 1,438,071 over 4 demo runs, 16 migrations (ESTIMATE,
`scripts/demo-anvil.sh`). The bound is calldata-dependent: each migration carries 10,052 calldata bytes, the proof
bytes are freshly randomised, and each byte costs 4 gas when zero and 16 otherwise, so the zero-byte count (871 to 908
in these runs) moves a transaction by a few hundred gas between runs (DERIVED). The larger spread between the four
migrations of one run comes from execution (the note's tree path and the new-tree insert): `gasUsed` minus 21,000
minus calldata gas is 1,233,703 to 1,266,883. Deploying the optimized verifier: 3,773,218; `MigrationPool`:
1,328,341 (ESTIMATE).

## 3. Circuit and proof

| Item | Value | Tag |
|---|---:|---|
| ACIR opcodes (`bb gates`) | 22,454 | MEASURED, `scripts/build-circuit.sh` |
| circuit size, UltraHonk gates (`bb gates`) | 66,982 | MEASURED |
| Poseidon hashes in the statement, each evaluated once | 69 | DERIVED: 2 + 32 + 32 + 1 + 2 (old note, two paths, nullifier hash, new note) |
| migration proof size, ZK, keccak transcript | 9,152 bytes | MEASURED (`test_verifierGasAlone`) |
| migration proof generation, wall clock incl. process start | median 1,310 ms and 1,289 ms (two sets of 5 runs, 1,277 to 1,325, load average about 8 from other jobs) | MEASURED, `node js/bench.mjs` |
| v1 withdraw proof generation (snarkjs), same method and load | median 1,272 ms and 1,286 ms (1,260 to 1,295) | MEASURED |
| verifier runtime size, standard / optimized | 19,121 / 17,242 bytes | MEASURED, `forge build --sizes` |
| verification key sha256 | `d568dbca...268e764` | MEASURED |

Each LeanIMT level selects the ordered pair by the index bit and then hashes once. Constrained Noir evaluates both
arms of an `if`, so hashing inside each arm would cost two Poseidon permutations per level. Proof times are
load-dependent; the machine is shared with other jobs.

## 4. Correctness checks (MEASURED)

Circuit, `nargo test`: 14 of 14 pass. Poseidon matches circomlib on fixed vectors; the v1 commitment matches a
known answer from `poseidon-lite` (the field order `value, label, precommitment` is pinned in the circuit's own
tests); a valid witness passes; wrong
state root, wrong index on a level with a sibling, index above 32 bits, label outside the association set, wrong
nullifier hash, changed value, changed label, reused nullifier, value of 2^128 are each refused; an index bit on a
level with a zero sibling is free (as in v1, harmless because the v1 nullifier hash has no index).

Contracts, `forge test`: 23 of 23 pass.

| Check | Test |
|---|---|
| on-chain v1 state root and ASP root equal the off-chain LeanIMT roots | `test_snapshotMatchesOffchainTree` |
| a deposit note and a change note migrate; funds move; v1 nullifier spent | `test_migrateDepositNote`, `test_migrateChangeNote` |
| migrating twice is refused (`NullifierAlreadySpent` in v1) | `test_revert_doubleMigration` |
| a ragequit note cannot migrate; a migrated note cannot ragequit | `test_revert_ragequitNoteCannotMigrate`, `test_revert_migratedNoteCannotRagequit` |
| a proof against a self-made association set is refused | `test_revert_selfMadeAssociationSet` |
| a note created after the snapshot is refused | `test_revert_postSnapshotNote` |
| window closed, window opened twice, window on a live pool | `test_revert_windowClosed`, `test_revert_openWindowTwice`, `test_revert_openWindowWhileOldPoolLive` |
| migration before the window opens | `test_revert_windowNotOpen` |
| a flipped proof byte; each of the five public inputs and the processooor, tampered one at a time (refused by the contract's pre-checks) | `test_revert_tamperedProofAndInputs` |
| a v1 proof and withdrawal of one note with the migration proof of another | `test_revert_mixedProofs` |
| a valid migration proof for one note with a valid v1 proof of another note of the same value, carrying the migrating note's commitment | `test_revert_crossNoteNullifier` |
| a valid full-value migration proof with a valid partial v1 withdraw of the same note | `test_revert_partialV1Withdraw` |
| a lower value on both proofs (`SumcheckFailed` in the migration verifier, which binds the value) | `test_revert_valueChangedOnBothProofs` |
| public inputs equal modulo the field but shifted by the field order | `test_revert_fieldOverflow` |
| ETH sent from any address other than the old pool | `test_revert_ethFromOtherThanOldPool` |

Each check was shown able to fail: 12 of 12 planted faults turn their tests red, and the byte-identical restore
(sha256) turns them green. The 12 plants: dropping the snapshot-root check (the post-snapshot note then migrates),
the commitment binding, the association-set constraint, the fresh-nullifier constraint, the 128-bit range check, the
nullifier coupling (the cross-note pairing then succeeds: note 0 migrates while note 2's nullifier is spent), the
value coupling (refused one step later by the balance-delta check, `FundsNotReceived`), the field-overflow guard
(refused one step later by the verifier's own `ValueGeFieldOrder`), the window-open check or the `receive()` sender
guard; and swapping the commitment field order or the Merkle pair order.

Defence in depth: the balance-delta check has no single-fault test, because the value check before it refuses every
case it covers; it fires when the value check is removed (plant above). The field-overflow guard is likewise backed by
the verifier's own range check.

On anvil, replaying a confirmed migration is refused with `NullifierAlreadySpent` (selector `0xb115d857`).

## 5. Anonymity-set accounting (MEASURED from the anvil chain by `js/anonymity.mjs`)

Unit: snapshot leaves an observer with public data cannot rule out as the source (method in
[docs/DESIGN.md](docs/DESIGN.md) section 7). Sender assumption: the submitting address has no deposit and no v1
withdrawal in the pool. The demo meets it: a relayer account that never deposited submits all four migrations, and
the script checks each migration's tx.from against every depositor and withdrawal recipient. Snapshot: 33 leaves =
32 deposits + 1 change leaf; 1 ragequit; 4 labels outside the association set; 27 live approved deposits. The script
checks that the rebuilt snapshot root and the published association-set root equal the on-chain values before it
counts.

| value (ETH) | deposits | v1 withdraw of this amount | mode A, full value public | mode A, split denominations | mode B, private value |
|---:|---:|---:|---:|---:|---:|
| 0.5 | 8 | 28 | 7 | 28 | 28 |
| 1 | 16 | 22 | 15 | 22 | 28 |
| 1.1096 | 1 | 8 | 2 | 8 | 28 |
| 1.2192 | 1 | 7 | 2 | 7 | 28 |
| 1.3288 | 1 | 6 | 2 | 6 | 28 |
| 1.4384 | 1 | 5 | 1 | 5 | 28 |
| 10 | 4 | 5 | 5 | 5 | 28 |

The four demo migrations (mode A, implemented, relayer-submitted): 1 ETH -> 15 candidate leaves, 0.5 ETH -> 7,
1.1096 ETH -> 2, 0.75 ETH change note -> 1. Deposits outside the association set exit by ragequit under every
policy: 4.

If instead each note's own depositor submitted its migration (DERIVED, same chain data, `*IfDepositorSubmits` in
`runs/anonymity.json`), the observer keeps only that address's leaves: 1 ETH -> 4 (mode A) / 4 (mode B), 0.5 ETH -> 4
/ 4, 1.1096 ETH -> 1 / 3, 0.75 ETH change note -> 1 / 4. A private value does not protect a migration sent from a
linked address, so every mode needs an unlinked submitter; how a fresh address is funded is itself a possible link.

Columns "v1 withdraw" and "mode A" are the implemented paths. "Split denominations" and "mode B" apply the same
observer model to designs described in DESIGN.md and are projections (DERIVED from the same chain data, the paths
themselves are the next milestones). The 1.4384 ETH deposit is outside the association set, so only the change leaf
remains as a candidate for that value.

## 6. What this adds (INFERRED from the prior-art search, 2026-12-13)

The kit runs a migration out of an EVM Groth16 pool that proves against a frozen snapshot in the new system,
carries the label, and counts the anonymity set. The closest work the search found (GitHub, ethresear.ch, Ethereum
Magicians, the EIPs and arXiv) is the migration-circuit idea in prose (Kobi Gurkan, zkSecurity, 2026-12-09),
wallet-side key migration inside one Privacy Pools v1 pool (SDK PRs 131 and 133), and the Zcash Sprout-to-Sapling
and Orchard-to-Ironwood patterns on another stack. Search scope and links are in SOURCES.md.
