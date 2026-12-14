# Design note: moving Privacy Pools v1 notes into a new pool

This note describes the migration this kit implements on Privacy Pools v1 (`0xbow-io/privacy-pools-core` at
`df4bf730`, 2026-10-24), the choices behind it, and a design for a pool that is built to be migrated later. Facts
about v1 are READ from that commit; numbers are in [RESULTS.md](../RESULTS.md) with their tags.

## 1. Goal

Move a v1 note into a new pool so that:

1. the new pool admits a note only on a proof in the new proof system, made against a state the new pool froze
   itself, so what the new pool holds does not rest on the old verifier after that moment;
2. a note can move once, and a note that moved cannot also leave through the old pool (and the reverse);
3. the label, and with it the association-set standing of the deposit, carries over;
4. the anonymity set is counted before and after, so a team can see what each policy costs in privacy.

## 2. What v1 provides (READ)

- A note is `commitment = Poseidon3(value, label, Poseidon2(nullifier, secret))`, its spend tag is
  `nullifierHash = Poseidon1(nullifier)` (`packages/circuits/circuits/commitment.circom`). Poseidon is circomlib's
  over the BN254 scalar field.
- `label = keccak256(SCOPE, nonce) mod p`, set by the pool at deposit, and `depositors[label]` records the depositor
  (`PrivacyPool.sol`, `deposit`).
- State lives in a LeanIMT (zk-kit) of depth up to 32 with a 64-root history (`State.sol`). Deposit leaves are
  computed on chain from `msg.value`; withdrawals insert a change leaf whose value only the proof vouches for.
- `withdraw` requires `msg.sender == processooor`, binds the `Withdrawal` struct through
  `context = keccak256(abi.encode(withdrawal, SCOPE)) mod p`, and requires the association-set root to be the
  Entrypoint's latest one. `ragequit` lets the original depositor exit with a commitment proof.
- `windDown` stops deposits for good; withdraw and ragequit stay open. Pools are immutable; only the Entrypoint is
  upgradeable (UUPS).

## 3. The migration statement (`circuits/migrate`)

Public inputs, in this order: `old_state_root`, `asp_root`, `old_nullifier_hash`, `value`, `new_commitment`.
Private inputs: `label`, `nullifier`, `secret`, the state path (index and 32 siblings), the association-set path,
`new_nullifier`, `new_secret`.

Constraints:

1. `value < 2^128` (the v1 range).
2. The old commitment, recomputed from the private inputs, sits under `old_state_root` (LeanIMT with v1's layout: a
   zero sibling passes the node up unhashed). Each level selects the ordered pair by the index bit and hashes once;
   constrained Noir evaluates both arms of an `if`, so a hash in each arm would double the Poseidon cost.
3. `label` sits under `asp_root`.
4. `Poseidon1(nullifier) == old_nullifier_hash`.
5. `new_nullifier != nullifier`, and `new_commitment = Poseidon3(value, label, Poseidon2(new_nullifier, new_secret))`.

Fresh secrets keep the new note independent of anything the old system ever saw. The new commitment keeps the v1
format here because step 2 runs on the same field; a new pool with another format changes only constraint 5.

An index bit on a level whose sibling is zero is free (as in v1's circuit, and covered by a test); the v1 nullifier
hash does not include the leaf index, so a free bit changes nothing that is spent.

## 4. Mode A: v1 as deployed (implemented)

v1 funds leave a pool only through its Groth16 verifiers, so in mode A one transaction carries two proofs:

```
MigrationPool.migrate(withdrawal, v1Proof, migrationProof, publicInputs)
  1. window open, old_state_root == frozen snapshot root, asp_root == Entrypoint.latestRoot()
  2. withdrawal.processooor == MigrationPool, withdrawal.data == abi.encode(new_commitment)
  3. v1Proof.existingNullifierHash == old_nullifier_hash, v1Proof.withdrawnValue == value
  4. migration verifier accepts (UltraHonk, ZK, keccak transcript in step 2)
  5. oldPool.withdraw(withdrawal, v1Proof): spends the nullifier hash in v1, pays `value` to MigrationPool
  6. balance delta == value, then insert new_commitment into the new tree
```

What each proof is trusted for:

- The migration proof decides what enters the new tree. It is checked against the snapshot root, which the new pool
  read from the old pool's own storage when the window opened.
- The v1 proof only releases the escrowed funds and spends the nullifier in v1. Because `data` carries the new
  commitment, the v1 proof is bound to this migration; a mempool observer who copies both proofs can only submit the
  same migration.
- The old pool's nullifier set is the single spent-set for both pools: migrate twice, migrate after a ragequit, or
  ragequit after a migration all stop at `NullifierAlreadySpent` in v1 (tests in `contracts/test/Migration.t.sol`).
- Each new commitment is backed by funds received in the same transaction, checked by balance delta.

The value is public in mode A, because v1 publishes `withdrawnValue`. Section 7 shows what that costs.

Every migration inserts one change leaf of value 0 into the old tree, as every v1 withdraw does. It is harmless and
visible in the demo (33 leaves at the snapshot, 37 after four migrations). It has one operational effect: v1 accepts
a withdraw proof only against one of its last 64 state roots (`ROOT_HISTORY_SIZE = 64`, `State.sol:35`), and each
migration adds a root. A v1 proof made more than 64 migrations before it lands fails with `UnknownStateRoot` and
must be re-proven against a recent root. Wallets in a busy window should build the v1 proof last, right before
submission (about 1.3 s on 16 cores here), and a batching relayer should refresh proofs per batch.

## 5. The snapshot

`openWindow()` is permissionless once the old pool is dead. It copies `currentRoot()` and `currentTreeSize()` from
the old pool, so the snapshot needs no trusted input. Why freeze at all:

- Deposit leaves are proof-free: the pool computes them on chain from `msg.value`.
- Change leaves are as sound as the old verifier was when it accepted the withdrawal that inserted them.
- A frozen root bounds the new pool's contents to leaves that existed while the old system was trusted. The earlier
  the snapshot follows wind-down, the smaller that trust window. The test `test_revert_postSnapshotNote` shows a
  later leaf refused; with the root check removed the same migration goes through (the recipe is in REPRODUCE.md
  section 5).

## 6. Window, late users, ragequit, association set

- **Window.** `WINDOW_LENGTH` (30 days in the demo) bounds when the new pool accepts migrations. In mode A the v1
  pool keeps its withdraw and ragequit paths for its whole life, so late users keep the exits they have today. The
  window limits what the new pool accepts; the v1 Groth16 verifier still guards the old pool's custody for as long
  as that pool holds funds. Retiring the old verifier on a schedule needs the mode B hook (section 8).
- **Notes created after the snapshot** (change leaves of post-snapshot withdrawals) exit through v1 withdraw or
  ragequit; they keep their label, so the original depositor can still ragequit them.
- **Labels outside the association set.** The migration proof checks the live association-set root, the same rule
  as a v1 withdraw, so a label approved during the window can migrate. A label that stays outside exits by ragequit,
  as in v1 today. A proof against a self-made association set is refused (`StaleASPRoot`).
- **Association-set carry-over.** The label rides inside the new commitment unchanged, so the new pool's ASP can
  publish the same label set and the new pool can keep label-scoped rules (for example a ragequit keyed on
  `depositors[label]`, which the new pool can read from v1 on demand). The label stays private in the migration.

## 7. Anonymity-set accounting

`js/anonymity.mjs` reads the chain and counts, for an observer holding public data only, how many snapshot leaves
could be the source of a given exit or migration. Deposit leaves carry a public value and label; change leaves carry
neither, so they always stay candidates; ragequits are public and linked; the association set is the label list the
ASP publishes. The demo pool (32 deposits from 8 accounts, 4 labels left out, 1 ragequit, 1 partial withdraw) gives
the table in RESULTS.md.

The transaction sender is public too. The counts below hold when the submitting address has no deposit and no v1
withdrawal in the pool; the demo meets this with a relayer account, and the script checks it per migration. When a
depositor submits from its own address, the observer keeps only that address's leaves: in the demo each depositor
made 4 deposits, so every migration falls to between 1 and 4 candidates in every mode (RESULTS.md section 5). In
short, for an unlinked submitter:

- **Mode A, full value public**: a migration's candidate set is the deposits of exactly that value plus the change
  leaves. Denominated notes keep a useful set (15 for 1 ETH, 7 for 0.5 ETH in the demo); an odd amount collapses to
  the single deposit of that amount plus the change leaf (2), and the 0.75 ETH change note to 1 leaf.
- **Mode A with denomination splits** (the next milestone for the circuit: migrate `m <= value`, keep the change in
  v1): the candidate set becomes every approved deposit with value at least `m`, the same as a v1 withdraw today.
- **Mode B, private value** (section 8): every live approved leaf is a candidate (28 in the demo) for every
  migration.
- **New pool**: its set is the number of migrated commitments and grows with each migration; deposits that stay
  outside the association set exit by ragequit in every policy (4 in the demo).

For odd amounts, mode B (value hidden) keeps 28 candidates in the demo against 1 to 2 with the value public, and
splits into common denominations with randomised timing, in the spirit of Zcash ZIP 308, keep 5 to 8 (both DERIVED,
RESULTS.md section 5).

## 8. Mode B: a pool built to be migrated (design for the next pool)

A pool that plans for this from day one can ship a migration hook so the old verifier can be retired on a schedule:

1. At window open the old pool hands its custody to the migrator in one transaction and switches its own withdraw
   path off; ragequit stays.
2. A migration needs only the new-system proof against the snapshot root, with `value` private. The new pool
   tracks migrated nullifier hashes itself.
3. Solvency: if the old verifier was sound up to the snapshot, the values of the unspent snapshot leaves sum to the
   custody balance, so private-value mints cannot exceed it.
4. Late users exit through a new-system proof of the same statement (a ragequit against the snapshot), so the old
   verifier is retired at window open and the time limit Kobi Gurkan's post asks for becomes a contract property.

v1 pools are immutable, so mode B applies to pools that add the hook before deployment. The Privacy Pools v2
Entrypoint, PoolVault and ASPRegistry use UUPS upgradeability (READ, `privacy-pools-v2-monorepo` at `61fac03a`,
`packages/contracts/src/contracts/`), and its design overview asks for v2 to support future changes "without forcing
another reset" (`docs/tech-design/overview.md:9`); an upgradeable contract set of this kind can add such a hook by
upgrade.

## 9. Swapping the new pool's proof system (step 3 hook)

`MigrationPool` depends on the proof system only through:

```solidity
interface IMigrationVerifier {
  function verify(bytes calldata proof, bytes32[] calldata publicInputs) external view returns (bool);
}
```

with the five public inputs of section 3. Step 3 targets Groth16 over BLS12-381 (EIP-2537 precompiles) from
a Noir-to-Groth16 path over BLS12-381 (`nbls` in `hisoka-io/noir-groth16-bls12-381` at `acee1e7` is one, listed in
SOURCES.md):

- An adapter contract implements `IMigrationVerifier`, decodes `proof` into the Groth16 points and calls the
  BLS12-381 verifier; `MigrationPool` and the tests stay as they are, and the tests already run against two
  verifiers (`MigrationVerifier` and `MigrationVerifierOptimized`).
- Each public input is a BN254 scalar; the BLS12-381 scalar field is larger, so each fits in one BLS12-381 public
  input with a range check `< BN254 r` in the circuit.
- Poseidon over the BN254 field becomes non-native arithmetic inside a BLS12-381 circuit (69 Poseidon hashes in
  this statement, each evaluated once; 66,982 UltraHonk gates for the whole statement on BN254). Its constraint
  count is the number the migration-circuit idea leaves open, and the main measurement of step 3.
- The new note's own commitment can switch to a native hash at the same time (constraint 5 only).

## 10. Next milestones

- Relayed migrations: in mode A anyone may submit a migration (both proofs are bound to the new commitment), and the
  demo uses a relayer account for that reason. A relayer fee needs the fee bound in `withdrawal.data` and the
  migration's public inputs, and funding a fresh submitting address must not itself link it to a depositor.
- The new pool's own spend circuit, and the mode B hook, are the next milestones.
- Gas is measured with forge on a local EVM; a public-network simulation is the next step for transaction gas.
