#!/usr/bin/env node
// Off-chain helpers for the migration kit: LeanIMT paths with the v1 circuit's layout, v1 Groth16 proofs through the
// snarkjs CLI (GPL-3.0, run as an external program from the fetched privacy-pools-core tree), and migration proofs
// through nargo and bb. Every command takes one ABI-encoded hex argument and prints ABI-encoded hex, so forge can call
// it through ffi.
import { execFileSync } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync, rmSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { randomBytes } from 'node:crypto';
import { poseidon1, poseidon2, poseidon3 } from 'poseidon-lite';
import { LeanIMT } from '@zk-kit/lean-imt';
import { decodeAbiParameters, encodeAbiParameters, toHex } from 'viem';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const PPC = process.env.PPC_DIR ?? join(ROOT, 'vendor', 'privacy-pools-core');
const CIRCUITS = join(PPC, 'packages', 'circuits');
const MIGRATE = join(ROOT, 'circuits', 'migrate');
const NARGO = process.env.NARGO ?? join(process.env.HOME, '.nargo-versions', '1.0.0', 'bin', 'nargo');
const BB = process.env.BB ?? join(process.env.HOME, '.bb-versions', '5.3.0', 'bb');
const MAX_DEPTH = 32;

export const commitmentOf = (value, label, nullifier, secret) =>
  poseidon3([value, label, poseidon2([nullifier, secret])]);

// Per-level siblings (zero where the node has no sibling) and the real leaf index: the layout the v1 circuit and
// circuits/migrate read. The root is cross-checked against @zk-kit/lean-imt.
export function leanPath(leaves, leaf) {
  const index = leaves.findIndex((l) => l === leaf);
  if (index < 0) throw new Error(`leaf ${leaf} not in tree of ${leaves.length} leaves`);
  let level = leaves.slice();
  let idx = index;
  const siblings = [];
  while (level.length > 1) {
    const sib = idx ^ 1;
    siblings.push(sib < level.length ? level[sib] : 0n);
    const next = [];
    for (let i = 0; i < level.length; i += 2) {
      next.push(i + 1 < level.length ? poseidon2([level[i], level[i + 1]]) : level[i]);
    }
    level = next;
    idx >>= 1;
  }
  const root = level[0];
  const ref = new LeanIMT((a, b) => poseidon2([a, b]), leaves);
  if (ref.root !== root) throw new Error(`LeanIMT root mismatch: ${root} vs zk-kit ${ref.root}`);
  const depth = siblings.length;
  while (siblings.length < MAX_DEPTH) siblings.push(0n);
  return { root, index: BigInt(index), depth: BigInt(depth), siblings };
}

function runDir() {
  const dir = join(ROOT, 'runs', `${process.pid}-${randomBytes(4).toString('hex')}`);
  mkdirSync(dir, { recursive: true });
  return dir;
}

function run(cmd, args, opts = {}) {
  return execFileSync(cmd, args, { stdio: ['ignore', 'pipe', 'pipe'], maxBuffer: 1 << 26, ...opts });
}

function groth16(circuit, input) {
  const dir = runDir();
  writeFileSync(join(dir, 'input.json'), JSON.stringify(input, (_, v) => (typeof v === 'bigint' ? v.toString() : v)));
  const wasm = join(CIRCUITS, 'build', circuit, `${circuit}_js`, `${circuit}.wasm`);
  const zkey = join(CIRCUITS, 'trusted-setup', 'final-keys', `${circuit}.zkey`);
  const cli = join(PPC, 'node_modules', 'snarkjs', 'build', 'cli.cjs');
  run(process.execPath, [cli, 'groth16', 'fullprove', join(dir, 'input.json'), wasm, zkey,
    join(dir, 'proof.json'), join(dir, 'public.json')]);
  const proof = JSON.parse(readFileSync(join(dir, 'proof.json'), 'utf8'));
  const pub = JSON.parse(readFileSync(join(dir, 'public.json'), 'utf8')).map(BigInt);
  rmSync(dir, { recursive: true, force: true });
  return {
    pA: [BigInt(proof.pi_a[0]), BigInt(proof.pi_a[1])],
    pB: [
      [BigInt(proof.pi_b[0][1]), BigInt(proof.pi_b[0][0])],
      [BigInt(proof.pi_b[1][1]), BigInt(proof.pi_b[1][0])],
    ],
    pC: [BigInt(proof.pi_c[0]), BigInt(proof.pi_c[1])],
    pub,
  };
}

const V1_PROOF_TUPLE = (n) => ({
  type: 'tuple',
  components: [
    { name: 'pA', type: 'uint256[2]' },
    { name: 'pB', type: 'uint256[2][2]' },
    { name: 'pC', type: 'uint256[2]' },
    { name: 'pubSignals', type: `uint256[${n}]` },
  ],
});

const NOTE_INPUT = [
  { type: 'uint256[]', name: 'stateLeaves' },
  { type: 'uint256[]', name: 'aspLabels' },
  { type: 'uint256', name: 'value' },
  { type: 'uint256', name: 'label' },
  { type: 'uint256', name: 'nullifier' },
  { type: 'uint256', name: 'secret' },
  { type: 'uint256', name: 'newNullifier' },
  { type: 'uint256', name: 'newSecret' },
];

// v1 withdraw (circuits/withdraw.circom, Withdraw(32)): full or partial value out of an existing note.
function v1WithdrawProof(hex) {
  const [stateLeaves, aspLabels, value, label, nullifier, secret, newNullifier, newSecret, withdrawn, context] =
    decodeAbiParameters([...NOTE_INPUT, { type: 'uint256' }, { type: 'uint256' }], hex);
  const state = leanPath(stateLeaves, commitmentOf(value, label, nullifier, secret));
  const asp = leanPath(aspLabels, label);
  const p = groth16('withdraw', {
    withdrawnValue: withdrawn, stateRoot: state.root, stateTreeDepth: state.depth, ASPRoot: asp.root,
    ASPTreeDepth: asp.depth, context, label, existingValue: value, existingNullifier: nullifier,
    existingSecret: secret, newNullifier, newSecret, stateSiblings: state.siblings, stateIndex: state.index,
    ASPSiblings: asp.siblings, ASPIndex: asp.index,
  });
  return encodeAbiParameters([V1_PROOF_TUPLE(8)], [{ pA: p.pA, pB: p.pB, pC: p.pC, pubSignals: p.pub }]);
}

// v1 ragequit (circuits/commitment.circom).
function ragequitProof(hex) {
  const [value, label, nullifier, secret] = decodeAbiParameters(
    [{ type: 'uint256' }, { type: 'uint256' }, { type: 'uint256' }, { type: 'uint256' }], hex);
  const p = groth16('commitment', { value, label, nullifier, secret });
  return encodeAbiParameters([V1_PROOF_TUPLE(4)], [{ pA: p.pA, pB: p.pB, pC: p.pC, pubSignals: p.pub }]);
}

const toml = (v) => (Array.isArray(v) ? `[${v.map((x) => `"${x}"`).join(', ')}]` : `"${v}"`);

// Migration proof (circuits/migrate) against the snapshot tree given as stateLeaves.
function migrationProof(hex) {
  const [stateLeaves, aspLabels, value, label, nullifier, secret, newNullifier, newSecret] =
    decodeAbiParameters(NOTE_INPUT, hex);
  const state = leanPath(stateLeaves, commitmentOf(value, label, nullifier, secret));
  const asp = leanPath(aspLabels, label);
  const inputs = {
    old_state_root: state.root,
    asp_root: asp.root,
    old_nullifier_hash: poseidon1([nullifier]),
    value,
    new_commitment: commitmentOf(value, label, newNullifier, newSecret),
    label, nullifier, secret,
    state_index: state.index,
    state_siblings: state.siblings,
    asp_index: asp.index,
    asp_siblings: asp.siblings,
    new_nullifier: newNullifier,
    new_secret: newSecret,
  };
  const dir = runDir();
  const name = dir.split('/').pop();
  writeFileSync(join(MIGRATE, `${name}.toml`),
    Object.entries(inputs).map(([k, v]) => `${k} = ${toml(v)}`).join('\n') + '\n');
  try {
    run('flock', [join(ROOT, 'runs', '.nargo.lock'), NARGO, 'execute', '--silence-warnings', '-p', name, name],
      { cwd: MIGRATE });
  } finally {
    rmSync(join(MIGRATE, `${name}.toml`), { force: true });
  }
  run(BB, ['prove', '-b', join(MIGRATE, 'target', 'migrate.json'), '-w', join(MIGRATE, 'target', `${name}.gz`),
    '-k', join(MIGRATE, 'target', 'vk'), '-o', dir, '-t', 'evm']);
  rmSync(join(MIGRATE, 'target', `${name}.gz`), { force: true });
  const proof = readFileSync(join(dir, 'proof'));
  const pubBytes = readFileSync(join(dir, 'public_inputs'));
  const pub = [];
  for (let i = 0; i < pubBytes.length; i += 32) pub.push(BigInt(toHex(pubBytes.subarray(i, i + 32))));
  rmSync(dir, { recursive: true, force: true });
  const expected = [inputs.old_state_root, inputs.asp_root, inputs.old_nullifier_hash, value, inputs.new_commitment];
  if (pub.length !== 5 || pub.some((x, i) => x !== expected[i])) throw new Error('public inputs out of order');
  return encodeAbiParameters([{ type: 'bytes' }, { type: 'uint256[5]' }], [toHex(proof), pub]);
}

// Tree root and per-level path, for tests that check on-chain roots against the off-chain tree.
function treeRoot(hex) {
  const [leaves] = decodeAbiParameters([{ type: 'uint256[]' }], hex);
  const p = leanPath(leaves, leaves[leaves.length - 1]);
  return encodeAbiParameters([{ type: 'uint256' }, { type: 'uint256' }], [p.root, p.depth]);
}

const COMMANDS = {
  'v1-withdraw-proof': v1WithdrawProof,
  'ragequit-proof': ragequitProof,
  'migration-proof': migrationProof,
  'tree-root': treeRoot,
};

const isMain = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  const [cmd, arg] = process.argv.slice(2);
  const fn = COMMANDS[cmd];
  if (!fn || !arg) {
    process.stderr.write(`usage: kit.mjs <${Object.keys(COMMANDS).join('|')}> <abi-hex>\n`);
    process.exit(2);
  }
  try {
    process.stdout.write(fn(arg));
  } catch (e) {
    process.stderr.write(`kit.mjs ${cmd}: ${e.stack ?? e}\n`);
    process.exit(1);
  }
}
