// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TusdEscrow} from "../src/TusdEscrow.sol";

/// @notice Minimal broadcast plumbing, declared directly so the project
///         needs no external library dependency.

interface BroadcastVm {
    function startBroadcast() external;
    function stopBroadcast() external;
}

/// @notice Deploys TusdEscrow wired to the real tUSD8 on QDay Aevum testnet.
///         The deployed address is recorded by forge in
///         broadcast/Deploy.s.sol/44005/run-latest.json ("contractAddress").
///         See DEPLOY.md for the full, key-safe deployment procedure.
contract Deploy {
    BroadcastVm internal constant VM = BroadcastVm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);

    /// @notice tUSD8 on QDay Aevum testnet (chain 44005).
    address internal constant TUSD8 = 0x456569838f1d43009A91ebA4263147Afd7233483;

    function run() external returns (TusdEscrow escrow) {
        VM.startBroadcast();
        escrow = new TusdEscrow(TUSD8);
        VM.stopBroadcast();
    }
}
