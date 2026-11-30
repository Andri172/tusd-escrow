// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TusdEscrow} from "../src/TusdEscrow.sol";
import {MockERC20} from "./MockERC20.sol";
import {TestBase} from "./TestBase.sol";

/// @notice Local lifecycle tests for TusdEscrow against a mock ERC-20 with
///         the same shape as tUSD8 (6 decimals).
contract TusdEscrowTest is TestBase {
    uint256 internal constant ONE = 1_000_000; // 1.00 tUSD8 in base units

    MockERC20 internal token;
    TusdEscrow internal escrow;

    address internal poster = address(0x1001);
    address internal worker = address(0x2002);
    address internal stranger = address(0x3003);

    uint64 internal deadline;

    function setUp() public {
        vm.warp(1_700_000_000);
        deadline = uint64(block.timestamp + 7 days);
        token = new MockERC20();
        escrow = new TusdEscrow(address(token));
        token.mint(poster, 100 * ONE);
    }

    // ----- helpers -----

    function _post(uint256 amount, uint64 dl) internal returns (uint256 id) {
        vm.startPrank(poster);
        token.approve(address(escrow), amount);
        id = escrow.postBounty("Write a market brief", "ipfs://task-1", amount, dl);
        vm.stopPrank();
    }

    function _claimAndSubmit(uint256 id) internal {
        vm.prank(worker);
        escrow.claimBounty(id);
        vm.prank(worker);
        escrow.submitWork(id, "ipfs://proof-1");
    }

    // ----- posting -----

    function testPostBountyEscrowsFunds() public {
        uint256 id = _post(5 * ONE, deadline);
        assertEq(id, 0, "first bounty id");
        assertEq(token.balanceOf(address(escrow)), 5 * ONE, "escrow holds the funds");
        assertEq(token.balanceOf(poster), 95 * ONE, "poster balance reduced");
        TusdEscrow.Bounty memory b = escrow.getBounty(id);
        assertEq(b.poster, poster, "poster stored");
        assertEq(b.amount, 5 * ONE, "amount stored");
        assertTrue(b.status == TusdEscrow.Status.Open, "status open");
        assertEq(escrow.totalPosted(), 1, "totalPosted");
        assertEq(escrow.postedCount(poster), 1, "postedCount");
        assertEq(escrow.bountyCount(), 1, "bountyCount");
    }

    function testPostBountyTooSmallReverts() public {
        vm.startPrank(poster);
        token.approve(address(escrow), 1 * ONE);
        vm.expectRevert(TusdEscrow.BountyTooSmall.selector);
        escrow.postBounty("tiny", "ipfs://x", 99_999, deadline);
        vm.stopPrank();
    }

    function testPostBountyPastDeadlineReverts() public {
        vm.startPrank(poster);
        token.approve(address(escrow), 1 * ONE);
        vm.expectRevert(TusdEscrow.DeadlineInPast.selector);
        escrow.postBounty("late", "ipfs://x", 1 * ONE, uint64(block.timestamp));
        vm.stopPrank();
    }

    function testPostBountyWithoutApprovalReverts() public {
        vm.prank(poster);
        vm.expectRevert(TusdEscrow.TransferFailed.selector);
        escrow.postBounty("no approval", "ipfs://x", 1 * ONE, deadline);
        assertEq(escrow.bountyCount(), 0, "no unfunded bounty created");
    }

    // ----- claiming -----

    function testClaimBounty() public {
        uint256 id = _post(2 * ONE, deadline);
        vm.prank(worker);
        escrow.claimBounty(id);
        TusdEscrow.Bounty memory b = escrow.getBounty(id);
        assertEq(b.worker, worker, "worker stored");
        assertTrue(b.status == TusdEscrow.Status.Claimed, "status claimed");
        assertEq(escrow.uniqueWorkers(), 1, "uniqueWorkers counted");
    }

    function testPosterCannotClaimOwnBounty() public {
        uint256 id = _post(2 * ONE, deadline);
        vm.prank(poster);
        vm.expectRevert(TusdEscrow.PosterCannotClaim.selector);
        escrow.claimBounty(id);
    }

    function testClaimNonOpenReverts() public {
        uint256 id = _post(2 * ONE, deadline);
        vm.prank(worker);
        escrow.claimBounty(id);
        vm.prank(stranger);
        vm.expectRevert(TusdEscrow.BadStatus.selector);
        escrow.claimBounty(id);
    }

    // ----- submit / release -----

    function testSubmitWorkByWorkerOnly() public {
        uint256 id = _post(2 * ONE, deadline);
        vm.prank(worker);
        escrow.claimBounty(id);
        vm.prank(stranger);
        vm.expectRevert(TusdEscrow.NotWorker.selector);
        escrow.submitWork(id, "ipfs://not-mine");
        vm.prank(worker);
        escrow.submitWork(id, "ipfs://proof-1");
        TusdEscrow.Bounty memory b = escrow.getBounty(id);
        assertTrue(b.status == TusdEscrow.Status.Submitted, "status submitted");
        assertEq(uint256(b.submittedAt), block.timestamp, "submittedAt set");
    }

    function testApproveAndReleasePaysWorker() public {
        uint256 id = _post(3 * ONE, deadline);
        _claimAndSubmit(id);
        vm.prank(poster);
        escrow.approveAndRelease(id);
        assertEq(token.balanceOf(worker), 3 * ONE, "worker paid in full");
        assertEq(token.balanceOf(address(escrow)), 0, "escrow emptied");
        TusdEscrow.Bounty memory b = escrow.getBounty(id);
        assertTrue(b.status == TusdEscrow.Status.Released, "status released");
        assertEq(b.amount, 0, "amount zeroed");
        assertEq(escrow.completedCount(worker), 1, "completedCount");
        assertEq(escrow.totalEarned(worker), 3 * ONE, "totalEarned");
        assertEq(escrow.totalReleasedVolume(), 3 * ONE, "totalReleasedVolume");
    }

    function testReleaseIsTerminal() public {
        uint256 id = _post(1 * ONE, deadline);
        _claimAndSubmit(id);
        vm.prank(poster);
        escrow.approveAndRelease(id);
        vm.prank(poster);
        vm.expectRevert(TusdEscrow.BadStatus.selector);
        escrow.approveAndRelease(id);
    }

    function testRejectThenResubmitThenRelease() public {
        uint256 id = _post(2 * ONE, deadline);
        _claimAndSubmit(id);
        vm.prank(poster);
        escrow.rejectWork(id);
        TusdEscrow.Bounty memory b = escrow.getBounty(id);
        assertTrue(b.status == TusdEscrow.Status.Claimed, "back to claimed after reject");
        assertEq(uint256(b.submittedAt), 0, "submittedAt cleared");

        vm.warp(block.timestamp + 1 days);
        vm.prank(worker);
        escrow.submitWork(id, "ipfs://proof-2");
        vm.prank(poster);
        escrow.approveAndRelease(id);
        assertEq(token.balanceOf(worker), 2 * ONE, "worker paid after resubmission");
    }

    function testReleaseAfterReviewWindow() public {
        uint256 id = _post(2 * ONE, deadline);
        _claimAndSubmit(id);

        vm.prank(worker);
        vm.expectRevert(TusdEscrow.ReviewWindowOpen.selector);
        escrow.releaseAfterReviewWindow(id);

        vm.warp(block.timestamp + 3 days);
        vm.prank(worker);
        escrow.releaseAfterReviewWindow(id);
        assertEq(token.balanceOf(worker), 2 * ONE, "worker self-released after silence");
        TusdEscrow.Bounty memory b = escrow.getBounty(id);
        assertTrue(b.status == TusdEscrow.Status.Released, "status released");
    }

    // ----- refunds -----

    function testCancelBountyRefunds() public {
        uint256 id = _post(4 * ONE, deadline);
        vm.prank(poster);
        escrow.cancelBounty(id);
        assertEq(token.balanceOf(poster), 100 * ONE, "poster fully refunded");
        TusdEscrow.Bounty memory b = escrow.getBounty(id);
        assertTrue(b.status == TusdEscrow.Status.Refunded, "status refunded");
    }

    function testReclaimExpiredAfterDeadline() public {
        uint256 id = _post(2 * ONE, deadline);
        vm.prank(worker);
        escrow.claimBounty(id);

        vm.prank(poster);
        vm.expectRevert(TusdEscrow.DeadlineNotReached.selector);
        escrow.reclaimExpired(id);

        vm.warp(block.timestamp + 7 days + 1);
        vm.prank(poster);
        escrow.reclaimExpired(id);
        assertEq(token.balanceOf(poster), 100 * ONE, "poster reclaimed after deadline");
    }

    function testReclaimUnclaimedAfterDeadline() public {
        uint256 id = _post(2 * ONE, deadline);
        vm.warp(block.timestamp + 7 days + 1);
        vm.prank(poster);
        escrow.reclaimUnclaimed(id);
        assertEq(token.balanceOf(poster), 100 * ONE, "poster reclaimed unclaimed bounty");
    }

    function testReclaimSubmittedReverts() public {
        uint256 id = _post(2 * ONE, deadline);
        _claimAndSubmit(id);
        vm.warp(block.timestamp + 7 days + 1);
        vm.prank(poster);
        vm.expectRevert(TusdEscrow.BadStatus.selector);
        escrow.reclaimExpired(id);
    }

    // ----- registry -----

    function testRegistryRegisterAndResolve() public {
        vm.prank(worker);
        escrow.registerPayee("alice-research");
        assertEq(escrow.resolvePayee("alice-research"), worker, "name resolves to worker");
        assertTrue(
            keccak256(bytes(escrow.payeeNameOf(worker))) == keccak256(bytes("alice-research")), "reverse lookup"
        );
    }

    function testRegistryNameTakenReverts() public {
        vm.prank(worker);
        escrow.registerPayee("shared-name");
        vm.prank(stranger);
        vm.expectRevert(TusdEscrow.NameTaken.selector);
        escrow.registerPayee("shared-name");
    }

    function testRegistryRenameFreesOldName() public {
        vm.prank(worker);
        escrow.registerPayee("old-name");
        vm.prank(worker);
        escrow.registerPayee("new-name");
        assertEq(escrow.resolvePayee("old-name"), address(0), "old name freed");
        assertEq(escrow.resolvePayee("new-name"), worker, "new name resolves");
        vm.prank(stranger);
        escrow.registerPayee("old-name");
        assertEq(escrow.resolvePayee("old-name"), stranger, "old name reusable");
    }

    function testRegistryInvalidNameReverts() public {
        vm.prank(worker);
        vm.expectRevert(TusdEscrow.InvalidName.selector);
        escrow.registerPayee("");
    }

    // ----- directed bounties (Confirmation of Payee) -----

    function testDirectedBountyOnlyDesignatedCanClaim() public {
        vm.prank(worker);
        escrow.registerPayee("alice-research");
        vm.startPrank(poster);
        token.approve(address(escrow), 2 * ONE);
        uint256 id = escrow.postBountyTo("alice-research", "Directed task", "ipfs://task-2", 2 * ONE, deadline);
        vm.stopPrank();

        TusdEscrow.Bounty memory b = escrow.getBounty(id);
        assertEq(b.designatedWorker, worker, "designated worker pinned at posting");

        vm.prank(stranger);
        vm.expectRevert(TusdEscrow.NotDesignated.selector);
        escrow.claimBounty(id);

        vm.prank(worker);
        escrow.claimBounty(id);
        vm.prank(worker);
        escrow.submitWork(id, "ipfs://proof-directed");
        vm.prank(poster);
        escrow.approveAndRelease(id);
        assertEq(token.balanceOf(worker), 2 * ONE, "designated worker paid");
    }

    function testDirectedBountyUnknownPayeeReverts() public {
        vm.startPrank(poster);
        token.approve(address(escrow), 1 * ONE);
        vm.expectRevert(TusdEscrow.PayeeNotFound.selector);
        escrow.postBountyTo("nobody-registered", "x", "ipfs://x", 1 * ONE, deadline);
        vm.stopPrank();
    }

    // ----- views -----

    function testGetBountiesPaging() public {
        _post(1 * ONE, deadline);
        _post(2 * ONE, deadline);
        _post(3 * ONE, deadline);
        TusdEscrow.Bounty[] memory page = escrow.getBounties(1, 2);
        assertEq(page.length, 2, "page size");
        assertEq(page[0].amount, 2 * ONE, "page starts at offset");
        TusdEscrow.Bounty[] memory empty = escrow.getBounties(99, 5);
        assertEq(empty.length, 0, "out-of-range page is empty");
    }
}
