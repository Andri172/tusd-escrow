// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TusdEscrow} from "../src/TusdEscrow.sol";
import {MockERC20} from "../test/MockERC20.sol";

/// @notice Minimal broadcast plumbing, declared directly (no external libs).

interface BroadcastVm {
    function startBroadcast(address signer) external;
    function stopBroadcast() external;
}

/// @notice Scripted end-to-end demonstration of the full bounty lifecycle
///         against a local anvil node (Shanghai hardfork):
///         post -> claim -> submit -> release.
///
///         Run it via demo/run-e2e.sh (also the Docker image entrypoint):
///             anvil --hardfork shanghai --port 8547 &
///             forge script script/E2E.s.sol --rpc-url http://127.0.0.1:8547 --broadcast --unlocked
///
///         Correctness is enforced by the require() checks at the end: the
///         script exits non-zero unless the worker ends up paid in full and
///         the escrow emptied. demo/run-e2e.sh prints the resulting on-chain
///         state with cast after a successful run.
///
///         The two actors are anvil's universally published development
///         accounts 0 and 1 (addresses only — anvil keeps their keys and
///         signs via --unlocked, so this repo contains no private keys).
contract E2E {
    BroadcastVm internal constant VM = BroadcastVm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);

    address internal constant POSTER = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266;
    address internal constant WORKER = 0x70997970C51812dc3A010C7d01b50e0d17dc79C8;

    uint256 internal constant AMOUNT = 5_000_000; // 5.00 tUSD8

    function run() external returns (TusdEscrow escrow, MockERC20 token) {
        // 1) Deploy a mock tUSD8 (same 6-decimal shape) and the escrow,
        //    fund the poster, and post a 5.00 tUSD8 bounty.
        VM.startBroadcast(POSTER);
        token = new MockERC20();
        escrow = new TusdEscrow(address(token));
        token.mint(POSTER, 100_000_000); // 100.00 for the poster
        token.approve(address(escrow), AMOUNT);
        uint256 id = escrow.postBounty(
            "Translate the QDay docs landing page", "ipfs://demo-task", AMOUNT, uint64(block.timestamp + 7 days)
        );
        VM.stopBroadcast();
        require(token.balanceOf(address(escrow)) == AMOUNT, "escrow not funded");

        // 2) Worker registers a payee name, claims the bounty, submits proof.
        VM.startBroadcast(WORKER);
        escrow.registerPayee("demo-worker");
        escrow.claimBounty(id);
        escrow.submitWork(id, "ipfs://demo-proof");
        VM.stopBroadcast();
        require(escrow.resolvePayee("demo-worker") == WORKER, "payee registry mismatch");

        // 3) Poster approves; the escrow pays the worker in full.
        VM.startBroadcast(POSTER);
        escrow.approveAndRelease(id);
        VM.stopBroadcast();

        require(token.balanceOf(WORKER) == AMOUNT, "worker not paid in full");
        require(token.balanceOf(address(escrow)) == 0, "escrow not emptied");
        require(escrow.totalReleasedVolume() == AMOUNT, "released volume mismatch");
    }
}
