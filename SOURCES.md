# Sources

Searched 2026-12-13: GitHub, ethresear.ch, Ethereum Magicians, the EIPs and ERCs repositories and open PRs, arXiv,
team blogs and X posts. "Used" means code or data this kit runs; "read" means ideas or facts only.

| Source | Link | Licence | Used or read | What we took |
|---|---|---|---|---|
| Privacy Pools v1 core (0xbow, Wonderland) at `df4bf730` (2026-10-24) | https://github.com/0xbow-io/privacy-pools-core | Apache-2.0; generated verifiers and circomlib GPL-3.0 | used (fetched) | the pool, Entrypoint, verifiers, ceremony keys and circuit wasm the demo deploys and proves against; the commitment, nullifier and LeanIMT formats the statement reproduces |
| Privacy Pools v1 SDK key migration, PRs 131 and 133 | https://github.com/0xbow-io/privacy-pools-core/pull/133 | Apache-2.0 | read | precedent for wallet-side migration bookkeeping inside one pool |
| Privacy Pools v2 monorepo at `61fac03a` (2026-10-20) | https://github.com/0xbow-io/privacy-pools-v2-monorepo | contracts BUSL-1.1, circuits GPL-3.0-or-later, SDKs MIT | read | v2 design overview (`docs/tech-design/overview.md:9`: one anonymity-set reset accepted, future resets to avoid); UUPS upgradeability of the v2 Entrypoint, PoolVault and ASPRegistry |
| Kobi Gurkan, "Migrating from BN254, Without Panicking" (zkSecurity, 2026-12-09) | https://blog.zksecurity.xyz/posts/migrating-from-bn254/ | blog | read | the one-off, time-limited migration circuit idea and the case for bounding the migration period |
| Zcash ZIP 308, Sprout to Sapling migration | https://zips.z.cash/zip-0308 | MIT | read | wallet-driven migration with randomised amounts and timing |
| Zcash ZIP 2005 and the Ironwood quantum-recoverability notes | https://zips.z.cash/zip-2005 ; https://zcash.github.io/ironwood/concepts/quantum-recoverability.html | MIT | read | the "old pool withdraw-only, new pool with a recoverable format" shape that mode B follows |
| ERC-8556 Post-Quantum Privacy Pool, filed as EIP-8291 (ERCs PR 2362) | https://github.com/ethereum/ERCs/pull/2362 | CC0 | read | the post-quantum privacy pool proposal (open on 2026-12-13) |
| EthSystems shielded-pool PoCs | https://github.com/ethsystems/pocs | Apache-2.0 | read | anvil-per-scenario harness pattern |
| Payy `noir/migrate` | https://github.com/polybase/payy/tree/main/noir/migrate | no licence file | read | address-scheme migration (same pool), for contrast only |
| noir-lang/poseidon v0.4.0 | https://github.com/noir-lang/poseidon | Apache-2.0 | used | circomlib-compatible Poseidon (bn254 `hash_1..3`) in the statement |
| zk-kit LeanIMT (JS 2.2.2, Solidity 2.0.0) | https://github.com/privacy-scaling-explorations/zk-kit | MIT | used | reference tree for the root cross-check; on-chain tree of the new pool |
| poseidon-solidity 0.0.5 | https://github.com/vimwitch/poseidon-solidity | MIT | used | on-chain Poseidon (via v1 and LeanIMT) |
| poseidon-lite 0.3.0 | https://github.com/vimwitch/poseidon-lite | MIT | used | off-chain Poseidon |
| viem 2.22.14 | https://github.com/wevm/viem | MIT | used | ABI coding and chain reads |
| barretenberg bb 5.3.0 (Aztec) | https://github.com/AztecProtocol/aztec-packages | Apache-2.0 | used | UltraHonk proving and the generated Solidity verifiers |
| snarkjs 0.7.5 (iden3) | https://github.com/iden3/snarkjs | GPL-3.0 | used as an external program | v1 Groth16 proofs from the upstream ceremony keys |
| noir-groth16-bls12-381 (`nbls`) at `acee1e7` | https://github.com/hisoka-io/noir-groth16-bls12-381/tree/acee1e77ba37ffa7e26e27d06a882894ace4e2a6 | MIT OR Apache-2.0 | read | a Noir-to-Groth16 path over BLS12-381 with EIP-2537 Solidity verifiers, the target of step 3 |
| Foundry 1.3.2 | https://github.com/foundry-rs/foundry | MIT OR Apache-2.0 | used | build, tests, gas, anvil |
| EF PSE Mopro, BN254 post-quantum migration note (2026-12-11) | https://zkmopro.org/blog/bn254-post-quantum-migration/ | blog | read | context: guidance for new high-value deployments and the guards it lists where verifiers cannot change |

Search result (INFERRED, not exhaustive): RESULTS.md section 6 names the closest prior work found and what the kit
adds to it.
