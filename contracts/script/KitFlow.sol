// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.28;

import {CommonBase} from 'forge-std/Base.sol';

import {ERC1967Proxy} from '@oz/proxy/ERC1967/ERC1967Proxy.sol';
import {PoseidonT2} from 'poseidon/PoseidonT2.sol';
import {PoseidonT3} from 'poseidon/PoseidonT3.sol';
import {PoseidonT4} from 'poseidon/PoseidonT4.sol';

import {Entrypoint} from 'contracts/Entrypoint.sol';
import {PrivacyPoolSimple} from 'contracts/implementations/PrivacyPoolSimple.sol';
import {Constants} from 'contracts/lib/Constants.sol';
import {ProofLib} from 'contracts/lib/ProofLib.sol';
import {CommitmentVerifier} from 'contracts/verifiers/CommitmentVerifier.sol';
import {WithdrawalVerifier} from 'contracts/verifiers/WithdrawalVerifier.sol';
import {IERC20} from '@oz/interfaces/IERC20.sol';
import {IPrivacyPool} from 'interfaces/IPrivacyPool.sol';

import {IMigrationVerifier, MigrationPool} from 'src/MigrationPool.sol';

/// @notice The demo scenario, shared by the forge tests and the anvil script: a Privacy Pools v1 ETH pool with 32
///         deposits from 8 accounts, an association set that leaves 4 labels out, one ragequit, one partial withdraw,
///         then wind-down and a migration window.
abstract contract KitFlow is CommonBase {
  using ProofLib for ProofLib.WithdrawProof;

  struct Note {
    uint256 value;
    uint256 label;
    uint256 nullifier;
    uint256 secret;
  }

  struct Migration {
    IPrivacyPool.Withdrawal withdrawal;
    ProofLib.WithdrawProof v1Proof;
    bytes proof;
    MigrationPool.MigrationPublic pub;
  }

  string internal constant MNEMONIC = 'test test test test test test test test test test test junk';
  uint256 internal constant P = Constants.SNARK_SCALAR_FIELD;
  uint256 internal constant DEPOSITS = 32;
  uint256 internal constant DEPOSITORS = 8;
  uint256 internal constant OWNER = 0;
  uint256 internal constant POSTMAN = 1;
  uint256 internal constant FIRST_DEPOSITOR = 2;
  /// @dev Submits migrations in the anvil demo; it never deposits, so tx.from does not link a migration to a deposit.
  uint256 internal constant RELAYER = FIRST_DEPOSITOR + DEPOSITORS;
  uint256 internal constant WINDOW = 30 days;
  uint256 internal constant RAGEQUIT_NOTE = 5;
  uint256 internal constant PARTIAL_NOTE = 6;
  uint256 internal constant CHANGE_NOTE = DEPOSITS;
  string internal constant ASP_CID = 'bafybeigdyrztkitdemoassociationsetcid000000000';

  Entrypoint internal entrypoint;
  PrivacyPoolSimple internal pool;
  Note[] internal notes;
  uint256[] internal stateLeaves;
  uint256[] internal aspLabels;
  mapping(uint256 _note => bool) internal excludedFromAsp;

  function _begin(uint256 _actor) internal virtual;
  function _end() internal virtual;

  function _key(uint256 _actor) internal view returns (uint256) {
    return vm.deriveKey(MNEMONIC, uint32(_actor));
  }

  function _addr(uint256 _actor) internal view returns (address) {
    return vm.addr(_key(_actor));
  }

  function _depositor(uint256 _i) internal pure returns (uint256) {
    return FIRST_DEPOSITOR + (_i % DEPOSITORS);
  }

  function _field(string memory _tag, uint256 _i) internal pure returns (uint256) {
    return uint256(keccak256(abi.encode(_tag, _i))) % P;
  }

  /// @dev Value mix: 16 x 1 ETH, 8 x 0.5 ETH, 4 x 10 ETH, 4 odd amounts; the anonymity accounting reads it.
  function _depositValue(uint256 _i) internal pure returns (uint256) {
    if (_i % 8 == 7) return 1 ether + (_i + 1) * 0.0137 ether;
    if (_i % 8 == 3) return 10 ether;
    if (_i % 4 == 1) return 0.5 ether;
    return 1 ether;
  }

  function _deployV1() internal {
    _begin(OWNER);
    address _impl = address(new Entrypoint());
    entrypoint = Entrypoint(
      payable(address(new ERC1967Proxy(_impl, abi.encodeCall(Entrypoint.initialize, (_addr(OWNER), _addr(POSTMAN))))))
    );
    pool = new PrivacyPoolSimple(
      address(entrypoint), address(new WithdrawalVerifier()), address(new CommitmentVerifier())
    );
    entrypoint.registerPool(IERC20(Constants.NATIVE_ASSET), IPrivacyPool(address(pool)), 0.01 ether, 0, 100);
    _end();
  }

  function _deposits() internal {
    uint256 _scope = pool.SCOPE();
    for (uint256 _i = 0; _i < DEPOSITS; _i++) {
      Note memory _n = Note({
        value: _depositValue(_i),
        label: uint256(keccak256(abi.encodePacked(_scope, _i + 1))) % P,
        nullifier: _field('kit.nullifier', _i),
        secret: _field('kit.secret', _i)
      });
      _begin(_depositor(_i));
      uint256 _commitment = entrypoint.deposit{value: _n.value}(PoseidonT3.hash([_n.nullifier, _n.secret]));
      _end();
      require(_commitment == PoseidonT4.hash([_n.value, _n.label, PoseidonT3.hash([_n.nullifier, _n.secret])]));
      notes.push(_n);
      stateLeaves.push(_commitment);
    }
  }

  /// @dev Labels 4, 13, 22 and 31 stay out of the association set.
  function _publishAsp() internal {
    for (uint256 _i = 0; _i < DEPOSITS; _i++) {
      if (_i % 9 == 4) {
        excludedFromAsp[_i] = true;
        continue;
      }
      aspLabels.push(notes[_i].label);
    }
    (uint256 _root,) = _treeRoot(aspLabels);
    _begin(POSTMAN);
    entrypoint.updateRoot(_root, ASP_CID);
    _end();
  }

  function _ragequit(uint256 _i) internal {
    Note memory _n = notes[_i];
    ProofLib.RagequitProof memory _p = abi.decode(
      _ffi('ragequit-proof', abi.encode(_n.value, _n.label, _n.nullifier, _n.secret)), (ProofLib.RagequitProof)
    );
    _begin(_depositor(_i));
    pool.ragequit(_p);
    _end();
  }

  /// @dev Withdraws `_amount` from note `_i` to its depositor and records the change note it leaves behind.
  function _partialWithdraw(uint256 _i, uint256 _amount) internal {
    Note memory _n = notes[_i];
    Note memory _change = Note({
      value: _n.value - _amount,
      label: _n.label,
      nullifier: _field('kit.nullifier', 1000 + _i),
      secret: _field('kit.secret', 1000 + _i)
    });
    IPrivacyPool.Withdrawal memory _w = IPrivacyPool.Withdrawal({processooor: _addr(_depositor(_i)), data: ''});
    ProofLib.WithdrawProof memory _p = _v1Withdraw(_n, _change.nullifier, _change.secret, _amount, _w);
    _begin(_depositor(_i));
    pool.withdraw(_w, _p);
    _end();
    notes.push(_change);
    stateLeaves.push(_p.newCommitmentHash());
  }

  function _windDown() internal {
    _begin(OWNER);
    entrypoint.windDownPool(IPrivacyPool(address(pool)));
    _end();
  }

  function _deployMigration(IMigrationVerifier _verifier) internal returns (MigrationPool _m) {
    _begin(OWNER);
    _m = new MigrationPool(IPrivacyPool(address(pool)), _verifier, WINDOW);
    _m.openWindow();
    _end();
  }

  function _v1Withdraw(
    Note memory _n,
    uint256 _newNullifier,
    uint256 _newSecret,
    uint256 _amount,
    IPrivacyPool.Withdrawal memory _w
  ) internal returns (ProofLib.WithdrawProof memory) {
    uint256 _context = uint256(keccak256(abi.encode(_w, pool.SCOPE()))) % P;
    bytes memory _in = abi.encode(
      stateLeaves, aspLabels, _n.value, _n.label, _n.nullifier, _n.secret, _newNullifier, _newSecret, _amount, _context
    );
    return abi.decode(_ffi('v1-withdraw-proof', _in), (ProofLib.WithdrawProof));
  }

  /// @dev Builds both proofs for moving note `_i` into `_m`, proving against `_snapshotLeaves`.
  function _buildMigration(
    MigrationPool _m,
    uint256 _i,
    uint256[] memory _snapshotLeaves
  ) internal returns (Migration memory _mig) {
    Note memory _n = notes[_i];
    uint256 _newNullifier = _field('kit.new-nullifier', _i);
    uint256 _newSecret = _field('kit.new-secret', _i);
    (bytes memory _proof, uint256[5] memory _pub) = abi.decode(
      _ffi(
        'migration-proof',
        abi.encode(_snapshotLeaves, aspLabels, _n.value, _n.label, _n.nullifier, _n.secret, _newNullifier, _newSecret)
      ),
      (bytes, uint256[5])
    );
    _mig.proof = _proof;
    _mig.pub = MigrationPool.MigrationPublic(_pub[0], _pub[1], _pub[2], _pub[3], _pub[4]);
    _mig.withdrawal = IPrivacyPool.Withdrawal({processooor: address(_m), data: abi.encode(_pub[4])});
    // The v1 change note of a full-value withdraw holds zero; its secrets are derived and never used.
    _mig.v1Proof =
      _v1Withdraw(_n, _field('kit.v1-change-nullifier', _i), _field('kit.v1-change-secret', _i), _n.value, _mig.withdrawal);
  }

  function _submit(MigrationPool _m, Migration memory _mig) internal returns (uint256) {
    return _m.migrate(_mig.withdrawal, _mig.v1Proof, _mig.proof, _mig.pub);
  }

  function _treeRoot(uint256[] memory _leaves) internal returns (uint256 _root, uint256 _depth) {
    (_root, _depth) = abi.decode(_ffi('tree-root', abi.encode(_leaves)), (uint256, uint256));
  }

  function _ffi(string memory _cmd, bytes memory _arg) internal returns (bytes memory) {
    string[] memory _c = new string[](4);
    _c[0] = 'node';
    _c[1] = '../js/kit.mjs';
    _c[2] = _cmd;
    _c[3] = vm.toString(_arg);
    return vm.ffi(_c);
  }

  /// @dev The v1 nullifier hash, Poseidon(1) over the nullifier.
  function _nullifierHash(uint256 _nullifier) internal pure returns (uint256) {
    return PoseidonT2.hash([_nullifier]);
  }
}
