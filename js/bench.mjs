#!/usr/bin/env node
// Wall-clock time of proof generation on this machine: the migration proof (nargo execute + bb prove) and the v1
// withdraw proof (snarkjs groth16 fullprove), over a 33-leaf state tree and a 28-label association set.
// Usage: bench.mjs [runs]
import { execFileSync } from 'node:child_process';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { encodeAbiParameters, keccak256, toHex } from 'viem';
import { commitmentOf } from './kit.mjs';

const P = 21888242871839275222246405745257275088548364400416034343698204186575808495617n;
const kit = join(resolve(dirname(fileURLToPath(import.meta.url))), 'kit.mjs');
const runs = Number(process.argv[2] ?? 5);
const f = (tag, i) => BigInt(keccak256(toHex(`bench.${tag}.${i}`))) % P;

const value = 10n ** 18n;
const label = f('label', 0);
const [nullifier, secret] = [f('nullifier', 0), f('secret', 0)];
const leaves = Array.from({ length: 32 }, (_, i) => f('leaf', i));
leaves.splice(17, 0, commitmentOf(value, label, nullifier, secret));
const labels = [...Array.from({ length: 27 }, (_, i) => f('asp', i)), label];
const note = [leaves, labels, value, label, nullifier, secret, f('new-nullifier', 0), f('new-secret', 0)];
const types = ['uint256[]', 'uint256[]', 'uint256', 'uint256', 'uint256', 'uint256', 'uint256', 'uint256']
  .map((type) => ({ type }));
const migIn = encodeAbiParameters(types, note);
const v1In = encodeAbiParameters([...types, { type: 'uint256' }, { type: 'uint256' }], [...note, value, f('ctx', 0)]);

const time = (cmd, arg) => {
  const t = process.hrtime.bigint();
  execFileSync(process.execPath, [kit, cmd, arg], { stdio: ['ignore', 'ignore', 'inherit'] });
  return Number(process.hrtime.bigint() - t) / 1e6;
};
for (const [cmd, arg] of [['migration-proof', migIn], ['v1-withdraw-proof', v1In]]) {
  time(cmd, arg);
  const ms = Array.from({ length: runs }, () => time(cmd, arg)).sort((a, b) => a - b);
  console.log(`${cmd}: runs=${runs} median_ms=${ms[runs >> 1].toFixed(0)} min_ms=${ms[0].toFixed(0)} max_ms=${ms[runs - 1].toFixed(0)}`);
}
