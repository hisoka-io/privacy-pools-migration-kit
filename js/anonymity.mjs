#!/usr/bin/env node
// Anonymity-set accounting for a v1 pool before and after a migration, read from a chain over RPC.
//
// Observer model (public data only): deposit leaves carry a public value and label (Deposited events); change leaves
// from withdrawals carry neither (Withdrawn events publish only the withdrawn amount); ragequits are public and
// linked; the association set is the label list the ASP publishes. The unit is a snapshot leaf: a migration's
// candidate set is the number of snapshot leaves the observer cannot rule out as its source. Change leaves always
// stay candidates because their value is hidden.
//
// Sender model: tx.from of a migration is public. If it equals an address that deposited into the pool or received a
// v1 withdrawal, the observer keeps only the leaves linked to that address. `candidateLeaves*` use the actual
// submitter; `*IfDepositorSubmits` is the counterfactual where the note's own depositor submits the migration.
//
// Usage: anonymity.mjs --rpc <url> --demo <runs/demo.json> [--out <file>]
import { readFileSync, writeFileSync } from 'node:fs';
import { createPublicClient, http, parseAbi, formatEther } from 'viem';
import { poseidon2 } from 'poseidon-lite';
import { LeanIMT } from '@zk-kit/lean-imt';

const args = Object.fromEntries(
  process.argv.slice(2).reduce((acc, v, i, a) => (v.startsWith('--') ? [...acc, [v.slice(2), a[i + 1]]] : acc), []),
);
if (!args.rpc || !args.demo) {
  process.stderr.write('usage: anonymity.mjs --rpc <url> --demo <demo.json> [--out <file>]\n');
  process.exit(2);
}
const demo = JSON.parse(readFileSync(args.demo, 'utf8'));
const client = createPublicClient({ transport: http(args.rpc) });

const poolAbi = parseAbi([
  'event Deposited(address indexed _depositor, uint256 _commitment, uint256 _label, uint256 _value, uint256 _precommitmentHash)',
  'event Withdrawn(address indexed _processooor, uint256 _value, uint256 _spentNullifier, uint256 _newCommitment)',
  'event Ragequit(address indexed _ragequitter, uint256 _commitment, uint256 _label, uint256 _value)',
  'event LeafInserted(uint256 _index, uint256 _leaf, uint256 _root)',
]);
const migAbi = parseAbi([
  'event Migrated(uint256 indexed oldNullifierHash, uint256 newCommitment, uint256 value, uint256 leafIndex, uint256 root)',
  'function snapshotRoot() view returns (uint256)',
  'function snapshotSize() view returns (uint256)',
  'function windowOpenedAt() view returns (uint256)',
]);
const epAbi = parseAbi(['function latestRoot() view returns (uint256)']);

const logs = async (address, abi, eventName) =>
  client.getContractEvents({ address, abi, eventName, fromBlock: 0n, toBlock: 'latest' });

const H = (a, b) => poseidon2([a, b]);
const deposits = await logs(demo.pool, poolAbi, 'Deposited');
const withdrawals = await logs(demo.pool, poolAbi, 'Withdrawn');
const ragequits = await logs(demo.pool, poolAbi, 'Ragequit');
const inserted = await logs(demo.pool, poolAbi, 'LeafInserted');
const migrated = await logs(demo.migrationPool, migAbi, 'Migrated');
const read = (address, abi, functionName) => client.readContract({ address, abi, functionName });
const snapshotRoot = await read(demo.migrationPool, migAbi, 'snapshotRoot');
const snapshotSize = Number(await read(demo.migrationPool, migAbi, 'snapshotSize'));
const aspRootOnChain = await read(demo.entrypoint, epAbi, 'latestRoot');

const snapshotLeaves = inserted.slice(0, snapshotSize).map((l) => l.args._leaf);
const stateRoot = new LeanIMT(H, snapshotLeaves).root;
if (stateRoot !== snapshotRoot) throw new Error(`snapshot root mismatch: ${stateRoot} vs ${snapshotRoot}`);
const aspLabels = demo.aspLabels.map(BigInt);
const aspRoot = new LeanIMT(H, aspLabels).root;
if (aspRoot !== aspRootOnChain) throw new Error(`ASP root mismatch: ${aspRoot} vs ${aspRootOnChain}`);
const approved = new Set(aspLabels);

const snapshotSet = new Set(snapshotLeaves);
const ragequitted = new Set(ragequits.map((r) => r.args._commitment));
const changeLeaves = withdrawals.map((w) => w.args._newCommitment).filter((c) => snapshotSet.has(c));
const lower = (a) => a.toLowerCase();
const changeOwner = new Map(
  withdrawals.filter((w) => snapshotSet.has(w.args._newCommitment)).map((w) => [w.args._newCommitment, lower(w.args._processooor)]),
);
const dep = deposits.map((d) => ({
  commitment: d.args._commitment, label: d.args._label, value: d.args._value, from: lower(d.args._depositor),
  approved: approved.has(d.args._label), ragequitted: ragequitted.has(d.args._commitment),
}));
const live = dep.filter((d) => !d.ragequitted);
const liveApproved = live.filter((d) => d.approved);
const nChange = changeLeaves.length;

const classes = [...new Set(dep.map((d) => d.value))].sort((a, b) => (a < b ? -1 : 1));
const exact = (v) => liveApproved.filter((d) => d.value === v).length + nChange;
const atLeast = (v) => liveApproved.filter((d) => d.value >= v).length + nChange;
const hidden = liveApproved.length + nChange;

const perClass = classes.map((v) => ({
  valueEth: formatEther(v),
  depositsOfValue: dep.filter((d) => d.value === v).length,
  v1WithdrawOfThisAmount: atLeast(v),
  modeAFullValue: exact(v),
  modeASplitDenomination: atLeast(v),
  modeBPrivateValue: hidden,
}));

const linkedAddresses = new Set([...dep.map((d) => d.from), ...changeOwner.values()]);
const linked = (sender, v) => {
  if (!linkedAddresses.has(sender)) return { modeA: exact(v), modeB: hidden, senderLinked: false };
  const own = liveApproved.filter((d) => d.from === sender);
  const ownChange = changeLeaves.filter((c) => changeOwner.get(c) === sender).length;
  return { modeA: own.filter((d) => d.value === v).length + ownChange, modeB: own.length + ownChange, senderLinked: true };
};
const depositorsBehind = (demo.migratedNoteDepositors || []).map(lower);
const demoMigrations = [];
for (const [k, m] of migrated.entries()) {
  const tx = await client.getTransaction({ hash: m.transactionHash });
  const actual = linked(lower(tx.from), m.args.value);
  const row = {
    valueEth: formatEther(m.args.value),
    submitter: tx.from,
    submitterLinkedToPool: actual.senderLinked,
    candidateLeavesModeA: actual.modeA,
    candidateLeavesModeB: actual.modeB,
  };
  if (depositorsBehind[k]) {
    const cf = linked(depositorsBehind[k], m.args.value);
    row.candidateLeavesModeAIfDepositorSubmits = cf.modeA;
    row.candidateLeavesModeBIfDepositorSubmits = cf.modeB;
  }
  demoMigrations.push(row);
}

const report = {
  observerModel: 'snapshot leaves an observer cannot rule out; change leaves stay candidates (hidden value); a submitter that deposited or received a v1 withdrawal narrows the set to its own leaves',
  checks: { snapshotRootMatchesChain: true, aspRootMatchesChain: true },
  snapshot: {
    leaves: snapshotSize,
    deposits: dep.length,
    changeLeaves: nChange,
    ragequitted: ragequitted.size,
    excludedFromAssociationSet: dep.filter((d) => !d.approved).length,
    liveApprovedDeposits: liveApproved.length,
    withdrawalsBeforeSnapshot: nChange,
    oldPoolLeavesAfterMigrations: inserted.length,
  },
  lateOrExcludedExits: {
    note: 'deposits outside the association set can only ragequit, which is public and linked in every policy',
    count: live.filter((d) => !d.approved).length,
  },
  perValueClass: perClass,
  demoMigrations,
  newPool: { commitments: migrated.length, note: 'a later new-pool spend hides among these commitments' },
};

const md = [
  '| value (ETH) | deposits | v1 withdraw of this amount | mode A full value | mode A split denominations | mode B private value |',
  '|---:|---:|---:|---:|---:|---:|',
  ...perClass.map((c) => `| ${c.valueEth} | ${c.depositsOfValue} | ${c.v1WithdrawOfThisAmount} | ${c.modeAFullValue} | ${c.modeASplitDenomination} | ${c.modeBPrivateValue} |`),
].join('\n');
process.stdout.write(`${JSON.stringify(report.snapshot)}\nper value class, submitter not linked to the pool (relayer or fresh address):\n${md}\n`);
process.stdout.write(`demo migrations: ${JSON.stringify(demoMigrations)}\n`);
process.stdout.write(`late or excluded exits (ragequit only): ${report.lateOrExcludedExits.count}\n`);
if (args.out) writeFileSync(args.out, JSON.stringify(report, null, 2) + '\n');
