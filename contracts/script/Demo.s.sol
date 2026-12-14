// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.28;

import {Script} from 'forge-std/Script.sol';

import {KitFlow} from 'script/KitFlow.sol';
import {HonkVerifier as OptimizedVerifier} from 'src/generated/MigrationVerifierOptimized.sol';
import {IMigrationVerifier, MigrationPool} from 'src/MigrationPool.sol';

/// @notice The demo scenario on a local chain: v1 with 32 deposits, wind-down, then four migrations (a 1 ETH note,
///         a 0.5 ETH note, an odd-amount note and the change note of a partial withdraw), each submitted by a relayer
///         account that made no deposit. Writes runs/demo.json with the addresses, the published association set and,
///         for the counterfactual in the anonymity accounting, the depositor address behind each migrated note.
contract Demo is Script, KitFlow {
  uint256[4] internal MIGRATE = [uint256(0), 1, 7, CHANGE_NOTE];

  function _begin(uint256 _actor) internal override {
    vm.startBroadcast(_key(_actor));
  }

  function _end() internal override {
    vm.stopBroadcast();
  }

  function run() external {
    _deployV1();
    _deposits();
    _publishAsp();
    _ragequit(RAGEQUIT_NOTE);
    _partialWithdraw(PARTIAL_NOTE, 0.25 ether);
    _windDown();
    _begin(OWNER);
    IMigrationVerifier _verifier = IMigrationVerifier(address(new OptimizedVerifier()));
    _end();
    MigrationPool _m = _deployMigration(_verifier);
    uint256[] memory _snapshot = stateLeaves;
    for (uint256 _k = 0; _k < MIGRATE.length; _k++) {
      Migration memory _mig = _buildMigration(_m, MIGRATE[_k], _snapshot);
      _begin(RELAYER);
      _submit(_m, _mig);
      _end();
    }

    string memory _o = 'demo';
    vm.serializeAddress(_o, 'entrypoint', address(entrypoint));
    vm.serializeAddress(_o, 'pool', address(pool));
    vm.serializeAddress(_o, 'migrationPool', address(_m));
    vm.serializeAddress(_o, 'migrationVerifier', address(_verifier));
    vm.serializeUint(_o, 'migratedNotes', _toDynamic(MIGRATE));
    vm.serializeAddress(_o, 'relayer', _addr(RELAYER));
    address[] memory _owners = new address[](MIGRATE.length);
    for (uint256 _k = 0; _k < MIGRATE.length; _k++) {
      uint256 _src = MIGRATE[_k] == CHANGE_NOTE ? PARTIAL_NOTE : MIGRATE[_k];
      _owners[_k] = _addr(_depositor(_src));
    }
    vm.serializeAddress(_o, 'migratedNoteDepositors', _owners);
    string[] memory _labels = new string[](aspLabels.length);
    for (uint256 _i = 0; _i < aspLabels.length; _i++) _labels[_i] = vm.toString(aspLabels[_i]);
    string memory _json = vm.serializeString(_o, 'aspLabels', _labels);
    vm.writeJson(_json, '../runs/demo.json');
  }

  function _toDynamic(uint256[4] memory _a) internal pure returns (uint256[] memory _d) {
    _d = new uint256[](4);
    for (uint256 _i = 0; _i < 4; _i++) _d[_i] = _a[_i];
  }
}
