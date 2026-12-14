// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.28;

import {Test, console2} from 'forge-std/Test.sol';

import {ProofLib} from 'contracts/lib/ProofLib.sol';
import {PrivacyPoolSimple} from 'contracts/implementations/PrivacyPoolSimple.sol';
import {IPrivacyPool} from 'interfaces/IPrivacyPool.sol';
import {IState} from 'interfaces/IState.sol';

import {KitFlow} from 'script/KitFlow.sol';
import {Errors as HonkErrors, HonkVerifier as StandardVerifier} from 'src/generated/MigrationVerifier.sol';
import {HonkVerifier as OptimizedVerifier} from 'src/generated/MigrationVerifierOptimized.sol';
import {IMigrationVerifier, MigrationPool} from 'src/MigrationPool.sol';

contract MigrationTest is Test, KitFlow {
  MigrationPool internal migration;
  uint256[] internal snapshot;

  function _begin(uint256 _actor) internal override {
    vm.startPrank(_addr(_actor));
  }

  function _end() internal override {
    vm.stopPrank();
  }

  function setUp() public {
    for (uint256 _a = 0; _a < FIRST_DEPOSITOR + DEPOSITORS; _a++) vm.deal(_addr(_a), 1000 ether);
    _deployV1();
    _deposits();
    _publishAsp();
    _ragequit(RAGEQUIT_NOTE);
    _partialWithdraw(PARTIAL_NOTE, 0.25 ether);
    _windDown();
    migration = _deployMigration(IMigrationVerifier(address(new StandardVerifier())));
    snapshot = stateLeaves;
  }

  function test_snapshotMatchesOffchainTree() public {
    (uint256 _root, uint256 _depth) = _treeRoot(snapshot);
    assertEq(migration.snapshotRoot(), _root, 'snapshot root');
    assertEq(pool.currentRoot(), _root, 'old pool root');
    assertEq(pool.currentTreeDepth(), _depth, 'depth');
    assertEq(migration.snapshotSize(), DEPOSITS + 1, 'size');
    (uint256 _aspRoot,) = _treeRoot(aspLabels);
    assertEq(entrypoint.latestRoot(), _aspRoot, 'asp root');
  }

  function test_migrateDepositNote() public {
    Migration memory _mig = _buildMigration(migration, 0, snapshot);
    uint256 _oldBalance = address(pool).balance;
    uint256 _g = gasleft();
    _submit(migration, _mig);
    _g -= gasleft();
    console2.log('gas migrate (standard verifier, empty tree):', _g);
    assertEq(address(migration).balance, notes[0].value);
    assertEq(address(pool).balance, _oldBalance - notes[0].value);
    assertTrue(pool.nullifierHashes(_nullifierHash(notes[0].nullifier)), 'old nullifier spent in v1');
    assertEq(migration.currentTreeSize(), 1);
    assertEq(_mig.pub.oldNullifierHash, _nullifierHash(notes[0].nullifier));
  }

  function test_migrateSecondNoteGas() public {
    _submit(migration, _buildMigration(migration, 0, snapshot));
    Migration memory _mig = _buildMigration(migration, 1, snapshot);
    uint256 _g = gasleft();
    _submit(migration, _mig);
    _g -= gasleft();
    console2.log('gas migrate (standard verifier, tree of one):', _g);
    assertEq(migration.currentTreeSize(), 2);
  }

  function test_migrateWithOptimizedVerifier() public {
    MigrationPool _opt = _deployMigration(IMigrationVerifier(address(new OptimizedVerifier())));
    Migration memory _mig = _buildMigration(_opt, 0, snapshot);
    uint256 _g = gasleft();
    _submit(_opt, _mig);
    _g -= gasleft();
    console2.log('gas migrate (optimized verifier, empty tree):', _g);
    Migration memory _mig2 = _buildMigration(_opt, 1, snapshot);
    _g = gasleft();
    _submit(_opt, _mig2);
    _g -= gasleft();
    console2.log('gas migrate (optimized verifier, tree of one):', _g);
  }

  function test_verifierGasAlone() public {
    Migration memory _mig = _buildMigration(migration, 0, snapshot);
    bytes32[] memory _in = new bytes32[](5);
    _in[0] = bytes32(_mig.pub.oldStateRoot);
    _in[1] = bytes32(_mig.pub.aspRoot);
    _in[2] = bytes32(_mig.pub.oldNullifierHash);
    _in[3] = bytes32(_mig.pub.value);
    _in[4] = bytes32(_mig.pub.newCommitment);
    IMigrationVerifier _std = migration.MIGRATION_VERIFIER();
    IMigrationVerifier _opt = IMigrationVerifier(address(new OptimizedVerifier()));
    uint256 _g = gasleft();
    assertTrue(_std.verify(_mig.proof, _in));
    console2.log('gas verify (standard):', _g - gasleft());
    _g = gasleft();
    assertTrue(_opt.verify(_mig.proof, _in));
    console2.log('gas verify (optimized):', _g - gasleft());
    console2.log('migration proof bytes:', _mig.proof.length);
  }

  function test_migrateChangeNote() public {
    Migration memory _mig = _buildMigration(migration, CHANGE_NOTE, snapshot);
    _submit(migration, _mig);
    assertEq(address(migration).balance, notes[CHANGE_NOTE].value);
    assertEq(notes[CHANGE_NOTE].label, notes[PARTIAL_NOTE].label, 'label carried through change');
  }

  function test_revert_doubleMigration() public {
    Migration memory _mig = _buildMigration(migration, 0, snapshot);
    _submit(migration, _mig);
    vm.expectRevert(IState.NullifierAlreadySpent.selector);
    _submit(migration, _mig);
  }

  function test_revert_ragequitNoteCannotMigrate() public {
    Migration memory _mig = _buildMigration(migration, RAGEQUIT_NOTE, snapshot);
    vm.expectRevert(IState.NullifierAlreadySpent.selector);
    _submit(migration, _mig);
  }

  function test_revert_migratedNoteCannotRagequit() public {
    _submit(migration, _buildMigration(migration, 2, snapshot));
    Note memory _n = notes[2];
    ProofLib.RagequitProof memory _p = abi.decode(
      _ffi('ragequit-proof', abi.encode(_n.value, _n.label, _n.nullifier, _n.secret)), (ProofLib.RagequitProof)
    );
    vm.prank(_addr(_depositor(2)));
    vm.expectRevert(IState.NullifierAlreadySpent.selector);
    pool.ragequit(_p);
  }

  function test_revert_selfMadeAssociationSet() public {
    uint256 _out = 4;
    assertTrue(excludedFromAsp[_out]);
    aspLabels.push(notes[_out].label);
    Migration memory _mig = _buildMigration(migration, _out, snapshot);
    vm.expectRevert(MigrationPool.StaleASPRoot.selector);
    _submit(migration, _mig);
  }

  function test_revert_postSnapshotNote() public {
    uint256[] memory _later = new uint256[](snapshot.length + 1);
    for (uint256 _i = 0; _i < snapshot.length; _i++) _later[_i] = snapshot[_i];
    _partialWithdraw(1, 0.1 ether);
    _later[snapshot.length] = stateLeaves[stateLeaves.length - 1];
    Migration memory _mig = _buildMigration(migration, notes.length - 1, _later);
    vm.expectRevert(MigrationPool.SnapshotRootMismatch.selector);
    _submit(migration, _mig);
  }

  function test_revert_windowClosed() public {
    Migration memory _mig = _buildMigration(migration, 0, snapshot);
    vm.warp(block.timestamp + WINDOW);
    vm.expectRevert(MigrationPool.WindowClosed.selector);
    _submit(migration, _mig);
  }

  function test_revert_openWindowWhileOldPoolLive() public {
    PrivacyPoolSimple _live = new PrivacyPoolSimple(address(entrypoint), address(1), address(1));
    MigrationPool _m = new MigrationPool(IPrivacyPool(address(_live)), migration.MIGRATION_VERIFIER(), WINDOW);
    vm.expectRevert(MigrationPool.OldPoolStillOpen.selector);
    _m.openWindow();
  }

  function test_revert_openWindowTwice() public {
    vm.expectRevert(MigrationPool.WindowAlreadyOpen.selector);
    migration.openWindow();
  }

  function test_revert_tamperedProofAndInputs() public {
    Migration memory _mig = _buildMigration(migration, 0, snapshot);

    Migration memory _t = _copy(_mig);
    _t.proof[100] = bytes1(uint8(_t.proof[100]) ^ 1);
    vm.expectRevert();
    _submit(migration, _t);

    _t = _copy(_mig);
    _t.pub.oldStateRoot += 1;
    vm.expectRevert(MigrationPool.SnapshotRootMismatch.selector);
    _submit(migration, _t);

    _t = _copy(_mig);
    _t.pub.aspRoot += 1;
    vm.expectRevert(MigrationPool.StaleASPRoot.selector);
    _submit(migration, _t);

    _t = _copy(_mig);
    _t.pub.oldNullifierHash += 1;
    vm.expectRevert(MigrationPool.NullifierMismatch.selector);
    _submit(migration, _t);

    _t = _copy(_mig);
    _t.pub.value -= 1;
    vm.expectRevert(MigrationPool.ValueMismatch.selector);
    _submit(migration, _t);

    _t = _copy(_mig);
    _t.pub.newCommitment += 1;
    vm.expectRevert(MigrationPool.CommitmentNotBound.selector);
    _submit(migration, _t);

    _t = _copy(_mig);
    _t.withdrawal.processooor = address(this);
    vm.expectRevert(MigrationPool.WrongProcessooor.selector);
    _submit(migration, _t);

    assertEq(migration.currentTreeSize(), 0);
    _submit(migration, _mig);
    assertEq(migration.currentTreeSize(), 1);
  }

  /// @dev A v1 proof for note A cannot carry a migration proof for note B.
  function test_revert_mixedProofs() public {
    Migration memory _a = _buildMigration(migration, 0, snapshot);
    Migration memory _b = _buildMigration(migration, 1, snapshot);
    _a.v1Proof = _b.v1Proof;
    _a.withdrawal = _b.withdrawal;
    vm.expectRevert(MigrationPool.CommitmentNotBound.selector);
    _submit(migration, _a);
  }

  /// @dev The coupling the nullifier check exists for: a valid migration proof for note 0 paired with a valid v1
  ///      proof for note 2 (same value, same withdrawal carrying note 0's new commitment). Without the check, note 0
  ///      would migrate while note 2's nullifier is spent, and note 0 would stay spendable in v1.
  function test_revert_crossNoteNullifier() public {
    assertEq(notes[0].value, notes[2].value, 'same value class');
    Migration memory _mig = _buildMigration(migration, 0, snapshot);
    Note memory _other = notes[2];
    _mig.v1Proof = _v1Withdraw(_other, 7, 8, _other.value, _mig.withdrawal);
    vm.expectRevert(MigrationPool.NullifierMismatch.selector);
    _submit(migration, _mig);
  }

  /// @dev A valid full-value migration proof paired with a valid partial v1 withdraw of the same note. The value check
  ///      refuses it; with that check removed the balance-delta check refuses it (FundsNotReceived).
  function test_revert_partialV1Withdraw() public {
    Migration memory _mig = _buildMigration(migration, 0, snapshot);
    Note memory _n = notes[0];
    _mig.v1Proof = _v1Withdraw(_n, 7, 8, _n.value / 2, _mig.withdrawal);
    vm.expectRevert(MigrationPool.ValueMismatch.selector);
    _submit(migration, _mig);
  }

  function test_revert_windowNotOpen() public {
    MigrationPool _m = new MigrationPool(IPrivacyPool(address(pool)), migration.MIGRATION_VERIFIER(), WINDOW);
    Migration memory _mig = _buildMigration(_m, 0, snapshot);
    vm.expectRevert(MigrationPool.WindowNotOpen.selector);
    _submit(_m, _mig);
  }

  /// @dev Inputs equal modulo the field but not as integers: both sides of each equality are shifted by P.
  function test_revert_fieldOverflow() public {
    Migration memory _mig = _buildMigration(migration, 0, snapshot);

    Migration memory _t = _copy(_mig);
    _t.pub.oldNullifierHash += P;
    _t.v1Proof.pubSignals[1] += P;
    vm.expectRevert(MigrationPool.FieldOverflow.selector);
    _submit(migration, _t);

    _t = _copy(_mig);
    _t.pub.value += P;
    _t.v1Proof.pubSignals[2] += P;
    vm.expectRevert(MigrationPool.FieldOverflow.selector);
    _submit(migration, _t);

    _t = _copy(_mig);
    _t.pub.newCommitment += P;
    _t.withdrawal.data = abi.encode(_t.pub.newCommitment);
    vm.expectRevert(MigrationPool.FieldOverflow.selector);
    _submit(migration, _t);
  }

  function test_revert_ethFromOtherThanOldPool() public {
    (bool _ok,) = address(migration).call{value: 1 ether}('');
    assertFalse(_ok, 'direct transfer accepted');
    assertEq(address(migration).balance, 0);
  }

  /// @dev A migration proof whose value input is changed together with a matching v1 proof still fails: the
  ///      migration verifier binds the value to the old commitment.
  function test_revert_valueChangedOnBothProofs() public {
    Migration memory _mig = _buildMigration(migration, 0, snapshot);
    _mig.pub.value = notes[0].value / 2;
    Note memory _n = notes[0];
    _mig.v1Proof = _v1Withdraw(_n, 7, 8, _n.value / 2, _mig.withdrawal);
    vm.expectRevert(HonkErrors.SumcheckFailed.selector);
    _submit(migration, _mig);
  }

  /// @dev The v1 part of a migration on its own: a full-value v1 withdraw of the same note to its depositor.
  function test_gasV1FullWithdrawAlone() public {
    Note memory _n = notes[0];
    IPrivacyPool.Withdrawal memory _w = IPrivacyPool.Withdrawal({processooor: _addr(_depositor(0)), data: ''});
    ProofLib.WithdrawProof memory _p = _v1Withdraw(_n, 7, 8, _n.value, _w);
    vm.prank(_addr(_depositor(0)));
    uint256 _g = gasleft();
    pool.withdraw(_w, _p);
    console2.log('gas v1 full withdraw alone:', _g - gasleft());
  }

  function _copy(Migration memory _m) internal pure returns (Migration memory _c) {
    _c = abi.decode(abi.encode(_m), (Migration));
  }
}
