// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TusdEscrow} from "../src/TusdEscrow.sol";
import {TestBase} from "./TestBase.sol";

/// @notice Fuller ERC-20 surface for talking to the real tUSD8.
interface IERC20Full {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
}

/// @notice Fork tests against the REAL tUSD8 on QDay Aevum testnet.
///         Run with:  forge test --match-contract TusdEscrowForkTest
///         (uses the `aevum` RPC endpoint from foundry.toml).
///
///         Funding: the test impersonates a public testnet address that was
///         observed holding tUSD8 on-chain (a faucet user) and moves 1 tUSD8
///         from it — on the local fork only. Nothing is signed and nothing
///         touches the real network state.
contract TusdEscrowForkTest is TestBase {
    address internal constant TUSD8 = 0x456569838f1d43009A91ebA4263147Afd7233483;
    // Public testnet holder observed via eth_getLogs/balanceOf on 2026-11-30
    // (balance ~1.62 tUSD8 at block 4,499,257). Fork-only impersonation.
    address internal constant HOLDER = 0x071b3f4f8c8A137448440891D3f3704BDB5e0eA6;

    address internal poster = address(0x1001);
    address internal worker = address(0x2002);

    function testForkFullLifecycleWithRealTusd8() public {
        vm.createSelectFork("aevum");

        IERC20Full tusd = IERC20Full(TUSD8);
        uint256 holderBalance = tusd.balanceOf(HOLDER);
        assertTrue(holderBalance >= 1_000_000, "holder still funded (fork funding source)");

        // Fund the poster with 1.00 tUSD8 from the holder, on the fork.
        vm.prank(HOLDER);
        tusd.transfer(poster, 1_000_000);
        assertEq(tusd.balanceOf(poster), 1_000_000, "poster funded on fork");

        TusdEscrow escrow = new TusdEscrow(TUSD8);

        vm.startPrank(poster);
        tusd.approve(address(escrow), 500_000);
        uint256 id = escrow.postBounty("Fork check", "ipfs://fork", 500_000, uint64(block.timestamp + 7 days));
        vm.stopPrank();
        assertEq(tusd.balanceOf(address(escrow)), 500_000, "escrow holds real tUSD8");

        vm.prank(worker);
        escrow.registerPayee("fork-worker");
        assertEq(escrow.resolvePayee("fork-worker"), worker, "registry works against real deployment path");

        vm.prank(worker);
        escrow.claimBounty(id);
        vm.prank(worker);
        escrow.submitWork(id, "ipfs://fork-proof");
        vm.prank(poster);
        escrow.approveAndRelease(id);

        assertEq(tusd.balanceOf(worker), 500_000, "worker received real tUSD8");
        assertEq(tusd.balanceOf(address(escrow)), 0, "escrow emptied");
        assertEq(escrow.totalReleasedVolume(), 500_000, "released volume tracked");
    }
}
