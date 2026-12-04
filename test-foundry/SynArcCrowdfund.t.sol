// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {SynArcCrowdfund} from "../contracts/SynArcCrowdfund.sol";
import {MockERC20} from "./SynArcMocks.sol";

contract SynArcCrowdfundTest is Test {
    MockERC20 internal usdc;
    SynArcCrowdfund internal cf;

    address internal creator = makeAddr("creator");
    address internal recipient = makeAddr("recipient");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");

    uint256 internal constant GOAL = 300e6;
    uint256 internal constant M = 100e6;
    uint256 internal constant DAYS = 30;

    event Contributed(address indexed contributor, uint256 amount);
    event MilestoneApproved(uint256 indexed milestoneIndex);
    event MilestoneVoted(uint256 indexed milestoneIndex, address indexed contributor, uint256 weight);
    event FundsWithdrawn(address indexed recipient, uint256 amount);
    event RefundClaimed(address indexed contributor, uint256 amount);

    function setUp() public {
        usdc = new MockERC20("USD Coin", "USDC", 6);
        cf = _deploy(GOAL, 3);
        address[4] memory users = [alice, bob, carol, creator];
        for (uint256 i = 0; i < users.length; i++) {
            usdc.mint(users[i], 10_000_000e6);
            vm.prank(users[i]);
            usdc.approve(address(cf), type(uint256).max);
        }
    }

    function _deploy(uint256 goal, uint256 n) internal returns (SynArcCrowdfund c) {
        string[] memory titles = new string[](n);
        uint256[] memory amounts = new uint256[](n);
        string[] memory descs = new string[](n);
        uint256 each = goal / n;
        uint256 acc;
        for (uint256 i = 0; i < n; i++) {
            titles[i] = "M";
            descs[i] = "d";
            amounts[i] = i == n - 1 ? goal - acc : each;
            acc += amounts[i];
        }
        c = new SynArcCrowdfund(creator, recipient, address(usdc), goal, DAYS, false, "T", "D", "C", titles, amounts, descs);
    }

    function _contribute(address who, uint256 amt) internal {
        vm.prank(who);
        cf.contribute(amt);
    }

    function _approve(address who, uint256 idx) internal {
        vm.prank(who);
        cf.approveMilestone(idx);
    }

    function _ended() internal {
        vm.warp(vm.getBlockTimestamp() + DAYS * 1 days + 1);
    }

    // ------------------------------------------------------------------ F35
    function test_F35_publicGettersReturnConstructorValues() public view {
        assertEq(cf.creator(), creator);
        assertEq(cf.recipient(), recipient);
        assertEq(cf.usdcToken(), address(usdc));
        assertEq(cf.goal(), GOAL);
        assertEq(cf.deadline(), vm.getBlockTimestamp() + DAYS * 1 days);
        assertFalse(cf.isAgent());
        assertEq(cf.title(), "T");
        assertEq(cf.description(), "D");
        assertEq(cf.category(), "C");
        assertEq(cf.getMilestones().length, 3);
    }

    function test_F35_isAgentTrueStored() public {
        string[] memory t = new string[](1);
        uint256[] memory a = new uint256[](1);
        string[] memory d = new string[](1);
        a[0] = 10e6;
        SynArcCrowdfund c = new SynArcCrowdfund(creator, recipient, address(usdc), 10e6, 1, true, "T", "D", "C", t, a, d);
        assertTrue(c.isAgent());
    }

    // ------------------------------------------------------------------ F26
    function _args1() internal pure returns (string[] memory t, uint256[] memory a, string[] memory d) {
        t = new string[](1);
        a = new uint256[](1);
        d = new string[](1);
        a[0] = 10e6;
    }

    function test_F26_constructorRevertsZeroCreator() public {
        (string[] memory t, uint256[] memory a, string[] memory d) = _args1();
        vm.expectRevert(bytes("Invalid creator address"));
        new SynArcCrowdfund(address(0), recipient, address(usdc), 10e6, 1, false, "T", "D", "C", t, a, d);
    }

    function test_F26_constructorRevertsZeroRecipient() public {
        (string[] memory t, uint256[] memory a, string[] memory d) = _args1();
        vm.expectRevert(bytes("Invalid recipient address"));
        new SynArcCrowdfund(creator, address(0), address(usdc), 10e6, 1, false, "T", "D", "C", t, a, d);
    }

    function test_F26_constructorRevertsZeroUsdc() public {
        (string[] memory t, uint256[] memory a, string[] memory d) = _args1();
        vm.expectRevert(bytes("Invalid USDC address"));
        new SynArcCrowdfund(creator, recipient, address(0), 10e6, 1, false, "T", "D", "C", t, a, d);
    }

    function test_F26_constructorRevertsMismatchedOrBadGoal() public {
        (string[] memory t, uint256[] memory a, string[] memory d) = _args1();
        string[] memory t2 = new string[](2);
        vm.expectRevert(bytes("Mismatched milestones"));
        new SynArcCrowdfund(creator, recipient, address(usdc), 10e6, 1, false, "T", "D", "C", t2, a, d);
        vm.expectRevert(bytes("Goal must be > 0"));
        new SynArcCrowdfund(creator, recipient, address(usdc), 0, 1, false, "T", "D", "C", t, a, d);
        vm.expectRevert(bytes("Milestone budgets must equal goal"));
        new SynArcCrowdfund(creator, recipient, address(usdc), 11e6, 1, false, "T", "D", "C", t, a, d);
    }

    function test_F26_validConstructionStoresMilestones() public view {
        SynArcCrowdfund.Milestone[] memory ms = cf.getMilestones();
        assertEq(ms.length, 3);
        assertEq(ms[0].amount + ms[1].amount + ms[2].amount, GOAL);
        assertFalse(ms[0].approved);
        assertFalse(ms[0].claimed);
    }

    function test_F26_contributeEmitsAndAccounts() public {
        vm.expectEmit(true, false, false, true, address(cf));
        emit Contributed(alice, 40e6);
        _contribute(alice, 40e6);
        _contribute(alice, 10e6);
        _contribute(bob, 5e6);
        assertEq(cf.contributions(alice), 50e6);
        assertEq(cf.totalRaised(), 55e6);
        assertEq(cf.totalContributors(), 2);
        assertEq(usdc.balanceOf(address(cf)), 55e6);
    }

    function test_F26_contributeRevertsZeroAndAfterDeadline() public {
        vm.prank(alice);
        vm.expectRevert(bytes("Contribution must be > 0"));
        cf.contribute(0);
        _ended();
        vm.prank(alice);
        vm.expectRevert(bytes("Campaign has ended"));
        cf.contribute(1);
    }

    function test_F26_milestoneApprovalAndWithdrawHappyPath() public {
        _contribute(alice, 200e6);
        _contribute(bob, 100e6);
        // alice alone holds 2/3 of the weight -> approves
        vm.expectEmit(true, true, false, true, address(cf));
        emit MilestoneVoted(0, alice, 200e6);
        vm.expectEmit(true, false, false, true, address(cf));
        emit MilestoneApproved(0);
        _approve(alice, 0);

        vm.expectEmit(true, false, false, true, address(cf));
        emit FundsWithdrawn(recipient, M);
        vm.prank(recipient);
        cf.withdrawMilestone(0);
        assertEq(usdc.balanceOf(recipient), M);
        assertEq(usdc.balanceOf(address(cf)), GOAL - M);

        vm.prank(creator);
        vm.expectRevert(bytes("Milestone already claimed"));
        cf.withdrawMilestone(0);
    }

    function test_F26_withdrawRevertPaths() public {
        _contribute(alice, GOAL);
        vm.prank(alice);
        vm.expectRevert(bytes("Only recipient can withdraw"));
        cf.withdrawMilestone(0);
        vm.prank(recipient);
        vm.expectRevert(bytes("Invalid milestone index"));
        cf.withdrawMilestone(9);
        vm.prank(recipient);
        vm.expectRevert(bytes("Milestone not approved yet"));
        cf.withdrawMilestone(0);
    }

    function test_F26_withdrawRevertsGoalNotReached() public {
        _contribute(alice, 100e6);
        _approve(alice, 0);
        vm.prank(recipient);
        vm.expectRevert(bytes("Goal not reached"));
        cf.withdrawMilestone(0);
    }

    function test_F26_approveRevertPaths() public {
        vm.prank(alice);
        vm.expectRevert(bytes("Only contributors can approve"));
        cf.approveMilestone(0);
        _contribute(alice, 10e6);
        _contribute(bob, 100e6);
        vm.prank(alice);
        vm.expectRevert(bytes("Invalid milestone index"));
        cf.approveMilestone(7);
        _approve(alice, 0);
        vm.prank(alice);
        vm.expectRevert(bytes("Already voted for this milestone"));
        cf.approveMilestone(0);
        _approve(bob, 0);
        vm.prank(carol);
        vm.expectRevert(bytes("Milestone already approved"));
        cf.approveMilestone(0);
    }

    function test_F26_refundWhenGoalMissed() public {
        _contribute(alice, 30e6);
        _contribute(bob, 20e6);
        vm.prank(alice);
        vm.expectRevert(bytes("Campaign has not ended yet"));
        cf.claimRefund();
        _ended();
        uint256 before = usdc.balanceOf(alice);
        vm.expectEmit(true, false, false, true, address(cf));
        emit RefundClaimed(alice, 30e6);
        vm.prank(alice);
        cf.claimRefund();
        assertEq(usdc.balanceOf(alice), before + 30e6);
        assertEq(cf.contributions(alice), 0);
        vm.prank(alice);
        vm.expectRevert(bytes("No contribution to refund"));
        cf.claimRefund();
        vm.prank(bob);
        cf.claimRefund();
        assertEq(usdc.balanceOf(address(cf)), 0);
    }

    // ------------------------------------------------------------------ F38
    function test_F38_voteThenContributeMoreKeepsOldWeightAndCannotVoteAgain_documentsOpenIssue() public {
        _contribute(alice, 10e6);
        _contribute(bob, 100e6);
        _approve(alice, 0);
        assertEq(cf.milestoneApprovedWeight(0), 10e6);
        _contribute(alice, 90e6);
        assertEq(cf.contributions(alice), 100e6);
        // vote weight stays at the pre-contribution amount
        assertEq(cf.milestoneApprovedWeight(0), 10e6);
        vm.prank(alice);
        vm.expectRevert(bytes("Already voted for this milestone"));
        cf.approveMilestone(0);
        assertEq(cf.milestoneApprovedWeight(0), 10e6);
        assertTrue(cf.milestoneVotes(0, alice));
    }

    // ------------------------------------------------------------------ F23
    function test_F23_creatorOneUnitApprovesAllThenRecipientDrains_documentsOpenIssue() public {
        _contribute(creator, 1);
        _approve(creator, 0);
        _approve(creator, 1);
        _approve(creator, 2);
        SynArcCrowdfund.Milestone[] memory ms = cf.getMilestones();
        assertTrue(ms[0].approved && ms[1].approved && ms[2].approved);

        // everybody else funds the goal AFTER approvals; none of them ever approves
        _contribute(alice, 150e6);
        _contribute(bob, GOAL - 150e6 - 1);
        assertEq(cf.totalRaised(), GOAL);
        assertFalse(cf.milestoneVotes(0, alice));
        assertFalse(cf.milestoneVotes(0, bob));

        vm.startPrank(recipient);
        cf.withdrawMilestone(0);
        cf.withdrawMilestone(1);
        cf.withdrawMilestone(2);
        vm.stopPrank();
        assertEq(usdc.balanceOf(recipient), GOAL);
        assertEq(usdc.balanceOf(address(cf)), 0);
    }

    // ------------------------------------------------------------------ F24
    function test_F24_overGoalAcceptedSurplusStuck_documentsOpenIssue() public {
        uint256 surplus = 77e6;
        _contribute(alice, GOAL + surplus);
        assertEq(cf.totalRaised(), GOAL + surplus);
        _approve(alice, 0);
        _approve(alice, 1);
        _approve(alice, 2);
        vm.startPrank(recipient);
        cf.withdrawMilestone(0);
        cf.withdrawMilestone(1);
        cf.withdrawMilestone(2);
        vm.stopPrank();
        assertEq(usdc.balanceOf(address(cf)), surplus);
        _ended();
        vm.prank(alice);
        vm.expectRevert(bytes("Goal was reached, no refunds"));
        cf.claimRefund();
        vm.prank(recipient);
        vm.expectRevert(bytes("Milestone already claimed"));
        cf.withdrawMilestone(0);
        assertEq(usdc.balanceOf(address(cf)), surplus);
    }

    function test_F24_fuzz_surplusAlwaysLocked_documentsOpenIssue(uint256 surplus) public {
        surplus = bound(surplus, 1, 1_000_000e6);
        _contribute(alice, GOAL + surplus);
        for (uint256 i = 0; i < 3; i++) {
            _approve(alice, i);
            vm.prank(recipient);
            cf.withdrawMilestone(i);
        }
        _ended();
        vm.prank(alice);
        vm.expectRevert(bytes("Goal was reached, no refunds"));
        cf.claimRefund();
        assertEq(usdc.balanceOf(address(cf)), surplus);
        assertEq(usdc.balanceOf(recipient), GOAL);
    }

    // ------------------------------------------------------------------ F25
    function test_F25_goalReachedUnapprovedMilestoneLocksEscrow_documentsOpenIssue() public {
        _contribute(alice, 100e6);
        _contribute(bob, 100e6);
        _contribute(carol, 100e6);
        _approve(alice, 0);
        _approve(bob, 0);
        vm.prank(recipient);
        cf.withdrawMilestone(0);
        _ended();
        // milestones 1, 2 never approved
        vm.prank(bob);
        vm.expectRevert(bytes("Goal was reached, no refunds"));
        cf.claimRefund();
        vm.prank(carol);
        vm.expectRevert(bytes("Goal was reached, no refunds"));
        cf.claimRefund();
        vm.prank(recipient);
        vm.expectRevert(bytes("Milestone not approved yet"));
        cf.withdrawMilestone(1);
        assertEq(usdc.balanceOf(address(cf)), 2 * M);
    }

    function test_F25_fuzz_refundsNeverExceedContributionsWhenGoalMissed_documentsOpenIssue(uint256 a, uint256 b, uint256 c) public {
        a = bound(a, 1, 99e6);
        b = bound(b, 1, 99e6);
        c = bound(c, 1, 99e6);
        // total <= 297e6 < GOAL so the goal is always missed
        _contribute(alice, a);
        _contribute(bob, b);
        _contribute(carol, c);
        _ended();
        uint256 aBefore = usdc.balanceOf(alice);
        uint256 bBefore = usdc.balanceOf(bob);
        uint256 cBefore = usdc.balanceOf(carol);
        vm.prank(alice);
        cf.claimRefund();
        vm.prank(bob);
        cf.claimRefund();
        vm.prank(carol);
        cf.claimRefund();
        assertEq(usdc.balanceOf(alice) - aBefore, a);
        assertEq(usdc.balanceOf(bob) - bBefore, b);
        assertEq(usdc.balanceOf(carol) - cBefore, c);
        assertEq(usdc.balanceOf(address(cf)), 0);
        vm.prank(alice);
        vm.expectRevert(bytes("No contribution to refund"));
        cf.claimRefund();
    }
}
