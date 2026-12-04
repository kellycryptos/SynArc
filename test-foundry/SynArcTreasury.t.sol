// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {SynArcTreasury} from "../contracts/SynArcTreasury.sol";
import {SynArcGovernor} from "../contracts/SynArcGovernor.sol";
import {SynArcToken} from "../contracts/SynArcToken.sol";
import {MockERC20} from "./SynArcMocks.sol";

contract SynArcTreasuryTest is Test {
    MockERC20 internal usdc;
    MockERC20 internal eurc;
    SynArcTreasury internal t;

    address internal owner = makeAddr("owner");
    address internal gov = makeAddr("govEOA");
    address internal agent = makeAddr("agent");
    address internal payee = makeAddr("payee");
    address internal rando = makeAddr("rando");
    address internal reviewer = makeAddr("reviewer");
    address internal funder = makeAddr("funder");

    string internal constant URI = "ipfs://QmPgvwkpDNgHSTx3V7NrLwCrQbppN39Zpji6o3TwbtVuiU";
    bytes32 internal constant DOC = keccak256("doc");
    bytes32 internal constant INV = keccak256("inv");
    bytes32 internal constant INV2 = keccak256("inv2");

    uint256[] internal pending;

    function setUp() public virtual {
        usdc = new MockERC20("USD Coin", "USDC", 6);
        eurc = new MockERC20("Euro Coin", "EURC", 6);
        vm.startPrank(owner);
        t = new SynArcTreasury(address(usdc), address(eurc));
        t.setGovernor(gov);
        t.setAgentAddress(agent);
        vm.stopPrank();

        usdc.mint(funder, 100_000_000e6);
        eurc.mint(funder, 100_000_000e6);
        vm.startPrank(funder);
        usdc.approve(address(t), type(uint256).max);
        eurc.approve(address(t), type(uint256).max);
        t.depositUSDC(500e6);
        t.depositEURC(500e6);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- helpers
    function _skip(uint256 secs) internal {
        vm.warp(vm.getBlockTimestamp() + secs);
    }

    function _register(uint256 pid, uint256 mid, address rcpt, uint256 amt, bytes32 doc) internal {
        vm.prank(gov);
        t.registerOrder(pid, mid, rcpt, amt, doc, URI);
    }

    function _release(address caller, uint256 pid, uint256 mid, bytes32 doc, bytes32 inv, address rcpt, uint256 amt, uint8 score) internal {
        vm.prank(caller);
        t.releaseMilestone(pid, mid, doc, inv, rcpt, amt, score);
    }

    function _key(uint256 pid, uint256 mid, bytes32 inv) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(pid, mid, inv));
    }

    function _consistent() internal view {
        assertEq(t.usdcBalance() + t.usdcReserved(), usdc.balanceOf(address(t)));
        assertEq(t.eurcBalance() + t.eurcReserved(), eurc.balanceOf(address(t)));
    }

    // ------------------------------------------------------------------- F00
    function test_F00_depositsAccountAndEmit() public {
        usdc.mint(rando, 10e6);
        vm.startPrank(rando);
        usdc.approve(address(t), 10e6);
        vm.expectEmit(true, false, false, true, address(t));
        emit SynArcTreasury.DepositUSDC(rando, 10e6, vm.getBlockTimestamp());
        t.depositUSDC(10e6);
        vm.stopPrank();
        assertEq(t.usdcBalance(), 510e6);
        assertEq(t.eurcBalance(), 500e6);
        assertEq(t.balance(), 510e6);
        assertEq(t.tokenBalance(address(eurc)), 500e6);
        assertEq(t.getTransactions().length, 3);
    }

    function test_F00_depositRevertsZeroAndWhenPaused() public {
        vm.prank(funder);
        vm.expectRevert(bytes("Amount must be greater than 0"));
        t.depositUSDC(0);
        vm.prank(funder);
        vm.expectRevert(bytes("Amount must be greater than 0"));
        t.depositEURC(0);
        vm.prank(owner);
        t.pause();
        vm.prank(funder);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        t.depositUSDC(1);
        vm.prank(owner);
        t.unpause();
        vm.prank(funder);
        t.depositUSDC(1);
    }

    function test_F00_governorOnlyFunctionsRejectOthers() public {
        vm.startPrank(rando);
        vm.expectRevert(bytes("Only governor"));
        t.withdraw(1, payee, 1, URI);
        vm.expectRevert(bytes("Only governor"));
        t.withdraw(payee, 1);
        vm.expectRevert(bytes("Only governor"));
        t.withdrawUSDC(payee, 1);
        vm.expectRevert(bytes("Only governor"));
        t.withdrawEURC(payee, 1);
        vm.expectRevert(bytes("Only governor or owner"));
        t.registerOrder(1, 1, payee, 1, DOC, URI);
        vm.expectRevert(bytes("Only governor or owner"));
        t.cancelWithdrawal(1);
        vm.expectRevert(bytes("Only governor or owner"));
        t.setHumanReviewThreshold(1);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, rando));
        t.setGovernor(rando);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, rando));
        t.pause();
        vm.stopPrank();
    }

    function test_F00_legacyWithdrawAndWithdrawEurcQueue() public {
        vm.prank(gov);
        t.withdraw(payee, 20e6); // legacy 2-arg path, proposalId 0
        assertEq(t.usdcReserved(), 20e6);
        vm.prank(gov);
        t.withdrawEURC(payee, 30e6);
        assertEq(t.eurcReserved(), 30e6);
        assertEq(t.eurcBalance(), 470e6);
        _skip(1 days);
        t.executeWithdrawal(1);
        t.executeWithdrawal(2);
        assertEq(usdc.balanceOf(payee), 20e6);
        assertEq(eurc.balanceOf(payee), 30e6);
        _consistent();
    }

    function test_F00_withdrawRevertPaths() public {
        vm.startPrank(gov);
        vm.expectRevert(bytes("Amount must be greater than 0"));
        t.withdrawUSDC(payee, 0);
        vm.expectRevert(bytes("Insufficient USDC balance"));
        t.withdrawUSDC(payee, 501e6);
        vm.expectRevert(bytes("Insufficient EURC balance"));
        t.withdrawEURC(payee, 501e6);
        vm.expectRevert(bytes("Amount must be greater than 0"));
        t.withdraw(1, payee, 0, URI);
        vm.expectRevert(bytes("Insufficient USDC balance"));
        t.withdraw(1, payee, 501e6, URI);
        vm.stopPrank();
    }

    function test_F00_executeAndCancelWithdrawalRevertPaths() public {
        vm.expectRevert(bytes("Invalid withdrawal ID"));
        t.executeWithdrawal(1);
        vm.prank(gov);
        t.withdrawUSDC(payee, 10e6);
        vm.expectRevert(bytes("Timelock not expired"));
        t.executeWithdrawal(1);
        _skip(1 days);
        t.executeWithdrawal(1);
        vm.expectRevert(bytes("Already executed"));
        t.executeWithdrawal(1);
        vm.prank(owner);
        vm.expectRevert(bytes("Already executed"));
        t.cancelWithdrawal(1);
        vm.prank(gov);
        t.withdrawUSDC(payee, 10e6);
        vm.prank(owner);
        t.cancelWithdrawal(2);
        vm.prank(owner);
        vm.expectRevert(bytes("Already canceled"));
        t.cancelWithdrawal(2);
        vm.expectRevert(bytes("Canceled"));
        t.executeWithdrawal(2);
        vm.prank(owner);
        vm.expectRevert(bytes("Invalid withdrawal ID"));
        t.cancelWithdrawal(9);
    }

    function test_F00_withdrawalDelayAndRoleSettersWork() public {
        vm.prank(owner);
        vm.expectRevert(bytes("Delay must be at least 24 hours"));
        t.setWithdrawalDelay(1 hours);
        vm.prank(gov);
        t.setWithdrawalDelay(2 days);
        assertEq(t.withdrawalDelay(), 2 days);
        vm.prank(gov);
        t.withdrawUSDC(payee, 1e6);
        _skip(1 days);
        vm.expectRevert(bytes("Timelock not expired"));
        t.executeWithdrawal(1);

        vm.prank(owner);
        t.setAuthorizedAgent(rando, true);
        assertTrue(t.isAuthorizedAgent(rando));
        vm.prank(owner);
        t.setAuthorizedHumanReviewer(reviewer, true);
        assertTrue(t.isAuthorizedReviewer(reviewer));
        assertTrue(t.isAuthorizedReviewer(owner));
        assertTrue(t.isAuthorizedReviewer(gov));
        vm.prank(owner);
        vm.expectRevert(bytes("Invalid score"));
        t.setMinConfidenceScore(101);
        vm.prank(owner);
        vm.expectRevert(bytes("Invalid agent address"));
        t.setAuthorizedAgent(address(0), true);
        vm.prank(owner);
        vm.expectRevert(bytes("Invalid governor address"));
        t.setGovernor(address(0));
        assertEq(t.agentReleaseCap(), 50e6);
    }

    function test_F00_getReleaseAuthorizationRoles() public {
        (bool direct, bool needsHuman, string memory role) = t.getReleaseAuthorization(rando, 60e6, bytes32(0));
        assertFalse(direct);
        assertTrue(needsHuman);
        assertEq(role, "HUMAN_APPROVAL_REQUIRED");
        (direct, needsHuman, role) = t.getReleaseAuthorization(agent, 60e6, bytes32(0));
        assertEq(role, "AGENT_STOPPED_AT_CAP");
        (direct, needsHuman, role) = t.getReleaseAuthorization(owner, 60e6, bytes32(0));
        assertTrue(direct);
        assertEq(role, "HUMAN_OPERATOR");
        (direct, needsHuman, role) = t.getReleaseAuthorization(agent, 10e6, bytes32(0));
        assertEq(role, "AUTONOMOUS_AGENT");
        vm.prank(reviewer);
        vm.expectRevert(bytes("Only governor, owner, or authorized reviewer can approve"));
        t.approveReleaseHuman(INV);
        vm.prank(owner);
        t.approveReleaseHuman(INV);
        assertTrue(t.humanApproved(INV));
    }

    // ------------------------------------------------------------------- F35
    function test_F35_publicGettersReturnConstructorValues() public view {
        assertEq(t.usdcToken(), address(usdc));
        assertEq(t.eurcToken(), address(eurc));
        assertEq(t.owner(), owner);
        assertEq(t.humanReviewThreshold(), 50e6);
        assertEq(t.minConfidenceScore(), 80);
        assertEq(t.payeeChangeCooldown(), 2 days);
        assertEq(t.withdrawalDelay(), 1 days);
    }

    function test_F35_constructorInitialGovernorIsDeployer() public {
        vm.prank(owner);
        SynArcTreasury t2 = new SynArcTreasury(address(usdc), address(eurc));
        assertEq(t2.governor(), owner);
        assertEq(t2.owner(), owner);
    }

    // ------------------------------------------------------------- F12 / F13
    function test_F12_constructorRevertsZeroUsdc() public {
        vm.expectRevert(bytes("Invalid USDC address"));
        new SynArcTreasury(address(0), address(eurc));
    }

    function test_F13_constructorRevertsZeroEurc() public {
        vm.expectRevert(bytes("Invalid EURC address"));
        new SynArcTreasury(address(usdc), address(0));
    }

    // ------------------------------------------------------------------- F11
    function test_F11_setGovernorEmitsGovernorUpdated() public {
        vm.expectEmit(true, true, false, false, address(t));
        emit SynArcTreasury.GovernorUpdated(gov, rando);
        vm.prank(owner);
        t.setGovernor(rando);
        assertEq(t.governor(), rando);
    }

    function test_F11_setAgentAddressEmitsAgentAddressUpdated() public {
        address newAgent = makeAddr("newAgent");
        vm.expectEmit(true, true, false, false, address(t));
        emit SynArcTreasury.AgentAddressUpdated(agent, newAgent);
        vm.prank(owner);
        t.setAgentAddress(newAgent);
        assertEq(t.agentAddress(), newAgent);
        assertTrue(t.isAuthorizedAgent(newAgent));
    }

    // ------------------------------------------------------------------- F08
    function test_F08_withdrawUSDCReservesAndSyncDoesNotRecredit() public {
        vm.prank(gov);
        t.withdrawUSDC(payee, 100e6);
        assertEq(t.usdcBalance(), 400e6);
        assertEq(t.usdcReserved(), 100e6);
        assertEq(usdc.balanceOf(address(t)), 500e6);
        vm.recordLogs();
        vm.prank(rando);
        t.syncBalance();
        assertEq(vm.getRecordedLogs().length, 0);
        assertEq(t.usdcBalance(), 400e6);
        assertEq(t.usdcReserved(), 100e6);
        _consistent();
    }

    function test_F08_withdrawEURCReservesAndSyncDoesNotRecredit() public {
        vm.prank(gov);
        t.withdrawEURC(payee, 120e6);
        assertEq(t.eurcBalance(), 380e6);
        assertEq(t.eurcReserved(), 120e6);
        t.syncBalance();
        assertEq(t.eurcBalance(), 380e6);
        assertEq(t.eurcReserved(), 120e6);
        assertEq(t.usdcReserved(), 0);
        _consistent();
    }

    function test_F08_governorWithdrawQueuedBranchReserves() public {
        vm.prank(gov);
        t.withdraw(1, payee, 70e6, URI);
        assertEq(t.usdcReserved(), 70e6);
        assertEq(t.usdcBalance(), 430e6);
        assertEq(t.withdrawalCount(), 1);
        t.syncBalance();
        assertEq(t.usdcBalance(), 430e6);
        _consistent();
    }

    function test_F08_executeWithdrawalReleasesReservationUSDCAndEURC() public {
        vm.startPrank(gov);
        t.withdrawUSDC(payee, 100e6);
        t.withdrawEURC(payee, 60e6);
        vm.stopPrank();
        _skip(1 days);
        t.executeWithdrawal(1);
        assertEq(t.usdcReserved(), 0);
        assertEq(t.eurcReserved(), 60e6);
        t.executeWithdrawal(2);
        assertEq(t.eurcReserved(), 0);
        assertEq(usdc.balanceOf(payee), 100e6);
        assertEq(eurc.balanceOf(payee), 60e6);
        assertEq(t.usdcBalance(), 400e6);
        assertEq(t.eurcBalance(), 440e6);
        t.syncBalance();
        assertEq(t.usdcBalance(), 400e6);
        assertEq(t.eurcBalance(), 440e6);
        _consistent();
    }

    function test_F08_cancelRestoresBalanceExactlyOnceEvenAfterSync() public {
        vm.startPrank(gov);
        t.withdrawUSDC(payee, 100e6);
        t.withdrawEURC(payee, 40e6);
        vm.stopPrank();
        t.syncBalance();
        vm.startPrank(owner);
        t.cancelWithdrawal(1);
        t.cancelWithdrawal(2);
        vm.stopPrank();
        assertEq(t.usdcReserved(), 0);
        assertEq(t.eurcReserved(), 0);
        assertEq(t.usdcBalance(), 500e6);
        assertEq(t.eurcBalance(), 500e6);
        t.syncBalance();
        assertEq(t.usdcBalance(), 500e6);
        assertEq(t.eurcBalance(), 500e6);
        _consistent();
    }

    function test_F08_directTransferStillCreditedAndEmitsInflow() public {
        vm.prank(gov);
        t.withdrawUSDC(payee, 100e6); // outstanding reservation
        usdc.mint(address(t), 25e6);
        eurc.mint(address(t), 7e6);
        vm.expectEmit(true, false, false, true, address(t));
        emit SynArcTreasury.Inflow(rando, 25e6, "USDC", "Direct transfer sync", vm.getBlockTimestamp());
        vm.expectEmit(true, false, false, true, address(t));
        emit SynArcTreasury.Inflow(rando, 7e6, "EURC", "Direct transfer sync", vm.getBlockTimestamp());
        vm.prank(rando);
        t.syncBalance();
        assertEq(t.usdcBalance(), 425e6);
        assertEq(t.eurcBalance(), 507e6);
        assertEq(t.usdcReserved(), 100e6);
        _consistent();
    }

    function test_F08_instantTransferBranchLeavesReservedUntouched() public {
        vm.startPrank(gov);
        t.withdrawUSDC(payee, 50e6); // reserved = 50
        t.withdraw(1, owner, 40e6, URI); // recipient == owner -> instant
        t.withdraw(2, agent, 30e6, URI); // recipient == agentAddress -> instant
        vm.stopPrank();
        assertEq(t.usdcReserved(), 50e6);
        assertEq(usdc.balanceOf(owner), 40e6);
        assertEq(usdc.balanceOf(agent), 30e6);
        assertEq(t.usdcBalance(), 500e6 - 50e6 - 40e6 - 30e6);
        assertEq(t.withdrawalCount(), 1);
        _consistent();
    }

    function test_F08_releaseMilestoneLeavesReservedUntouched() public {
        vm.prank(gov);
        t.withdrawUSDC(payee, 100e6);
        _register(5, 1, payee, 10e6, DOC);
        _release(rando, 5, 1, DOC, INV, payee, 10e6, 90);
        assertEq(t.usdcReserved(), 100e6);
        assertEq(t.usdcBalance(), 500e6 - 100e6 - 10e6);
        _consistent();
    }

    function test_F08_fuzz_balancePlusReservedEqualsTokenBalanceOnceSynced(uint256[12] calldata ops) public {
        for (uint256 i = 0; i < ops.length; i++) {
            uint256 op = ops[i] % 6;
            uint256 amt = bound(ops[i] >> 8, 1, 60e6);
            if (op == 0) {
                vm.prank(funder);
                t.depositUSDC(amt);
            } else if (op == 1) {
                if (t.usdcBalance() >= amt) {
                    vm.prank(gov);
                    t.withdrawUSDC(payee, amt);
                    pending.push(t.withdrawalCount());
                }
            } else if (op == 2) {
                usdc.mint(address(t), amt);
                t.syncBalance();
                assertEq(t.usdcBalance() + t.usdcReserved(), usdc.balanceOf(address(t)));
            } else if (op == 3) {
                if (pending.length > 0) {
                    uint256 idx = (ops[i] >> 16) % pending.length;
                    uint256 id = pending[idx];
                    pending[idx] = pending[pending.length - 1];
                    pending.pop();
                    vm.prank(owner);
                    t.cancelWithdrawal(id);
                }
            } else if (op == 4) {
                if (pending.length > 0) {
                    uint256 idx = (ops[i] >> 16) % pending.length;
                    uint256 id = pending[idx];
                    pending[idx] = pending[pending.length - 1];
                    pending.pop();
                    _skip(1 days);
                    t.executeWithdrawal(id);
                }
            } else {
                t.syncBalance();
                assertEq(t.usdcBalance() + t.usdcReserved(), usdc.balanceOf(address(t)));
            }
            // never over-credited, synced or not
            assertLe(t.usdcBalance() + t.usdcReserved(), usdc.balanceOf(address(t)));
        }
        t.syncBalance();
        assertEq(t.usdcBalance() + t.usdcReserved(), usdc.balanceOf(address(t)));
    }

    // ------------------------------------------------------------------- F28
    function test_F28_transferOwnershipImmediateNoAcceptance_documentsOpenIssue() public {
        vm.prank(owner);
        t.transferOwnership(rando);
        assertEq(t.owner(), rando);
        vm.prank(rando);
        t.setGovernor(rando);
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, owner));
        t.pause();
    }

    // ------------------------------------------------------------------- F10
    function test_F10_renounceWhilePausedLeavesTreasuryPermanentlyPaused_documentsOpenIssue() public {
        vm.startPrank(owner);
        t.pause();
        t.renounceOwnership();
        vm.stopPrank();
        assertEq(t.owner(), address(0));
        assertTrue(t.paused());
        // address(0) is excluded: it equals owner() after renounce but nobody can send from it
        address[3] memory callers = [owner, gov, rando];
        for (uint256 i = 0; i < callers.length; i++) {
            vm.prank(callers[i]);
            vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, callers[i]));
            t.unpause();
        }
        assertTrue(t.paused());
        vm.prank(funder);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        t.depositUSDC(1);
    }

    // ------------------------------------------------------------------- F09
    function test_F09_ownerSetsGovernorToSelfAndGetsInstantPayout_documentsOpenIssue() public {
        vm.startPrank(owner);
        t.setGovernor(owner);
        t.withdraw(1, owner, 200e6, URI);
        vm.stopPrank();
        assertEq(usdc.balanceOf(owner), 200e6);
        assertEq(t.withdrawalCount(), 0); // no queue, no timelock
        assertEq(t.usdcBalance(), 300e6);
        // idempotency guard burnt for proposal 1, but any other id works
        vm.prank(owner);
        t.withdraw(2, owner, 100e6, URI);
        assertEq(usdc.balanceOf(owner), 300e6);
    }

    // ------------------------------------------------------------------- F47
    function test_F47_setAuthorizedAgentFalseDoesNotRevokeAgentAddress_documentsOpenIssue() public {
        assertTrue(t.isAuthorizedAgent(agent));
        vm.prank(owner);
        t.setAuthorizedAgent(agent, false);
        assertFalse(t.authorizedAgents(agent));
        assertTrue(t.isAuthorizedAgent(agent)); // still authorized via agentAddress
    }

    function test_F47_oldAgentStaysAuthorizedAfterSetAgentAddress_documentsOpenIssue() public {
        address newAgent = makeAddr("newAgent");
        vm.prank(owner);
        t.setAgentAddress(newAgent);
        assertTrue(t.isAuthorizedAgent(newAgent));
        assertTrue(t.isAuthorizedAgent(agent)); // old agent never revoked
        assertTrue(t.authorizedAgents(agent));
    }

    // ------------------------------------------------------------------- F49
    function test_F49_ownerCanImmediatelyWeakenSafetyParameters_documentsOpenIssue() public {
        vm.startPrank(owner);
        t.setHumanReviewThreshold(type(uint256).max);
        t.setMinConfidenceScore(0);
        t.setPayeeChangeCooldown(0);
        vm.stopPrank();
        assertEq(t.humanReviewThreshold(), type(uint256).max);
        assertEq(t.minConfidenceScore(), 0);
        assertEq(t.payeeChangeCooldown(), 0);
        // effect: an unreviewed, zero-confidence release of 200 USDC goes through for anyone
        _register(30, 1, payee, 200e6, DOC);
        _release(rando, 30, 1, DOC, INV, payee, 200e6, 0);
        assertEq(usdc.balanceOf(payee), 200e6);
    }

    // ------------------------------------------------------------ Match engine
    function _expectMatchEvents(uint256 pid, uint256 mid, bytes32 inv, uint256 amt) internal {
        vm.expectEmit(true, true, true, true, address(t));
        emit SynArcTreasury.ThreeWayMatchSuccess(_key(pid, mid, inv), pid, mid, DOC, inv, payee, amt);
        vm.expectEmit(true, false, false, true, address(t));
        emit SynArcTreasury.Outflow(payee, amt, "USDC", "Three-way match verified milestone release", vm.getBlockTimestamp(), URI);
    }

    function test_F00_registerOrderEmitsAndValidates() public {
        vm.expectEmit(true, true, true, true, address(t));
        emit SynArcTreasury.OrderRegistered(4, 1, payee, 10e6, DOC);
        _register(4, 1, payee, 10e6, DOC);
        (uint256 p, uint256 m, address r, uint256 a, bytes32 d,, bool ex) = t.registeredOrders(keccak256(abi.encodePacked(uint256(4), uint256(1))));
        assertEq(p, 4);
        assertEq(m, 1);
        assertEq(r, payee);
        assertEq(a, 10e6);
        assertEq(d, DOC);
        assertTrue(ex);

        vm.startPrank(gov);
        vm.expectRevert(SynArcTreasury.InvalidRecipient.selector);
        t.registerOrder(4, 2, address(0), 1, DOC, URI);
        vm.expectRevert(SynArcTreasury.InvalidAmount.selector);
        t.registerOrder(4, 2, payee, 0, DOC, URI);
        vm.stopPrank();
    }

    function test_F00_releaseRevertsOnEachMismatch() public {
        _register(6, 1, payee, 10e6, DOC);
        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.OrderNotFound.selector, uint256(0), uint256(9)));
        _release(rando, 0, 9, DOC, INV, payee, 10e6, 90);
        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.PayeeMismatch.selector, payee, rando));
        _release(rando, 6, 1, DOC, INV, rando, 10e6, 90);
        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.DocumentReceiptMismatch.selector, DOC, INV));
        _release(rando, 6, 1, INV, INV, payee, 10e6, 90);
        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.AmountMismatch.selector, uint256(10e6), uint256(9e6)));
        _release(rando, 6, 1, DOC, INV, payee, 9e6, 90);
        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.LowConfidenceScore.selector, uint8(79), uint8(80)));
        _release(rando, 6, 1, DOC, INV, payee, 10e6, 79);
        vm.expectRevert(SynArcTreasury.InvalidRecipient.selector);
        _release(rando, 6, 1, DOC, INV, address(0), 10e6, 90);
        vm.expectRevert(SynArcTreasury.InvalidAmount.selector);
        _release(rando, 6, 1, DOC, INV, payee, 0, 90);
        vm.prank(owner);
        t.pause();
        vm.expectRevert(Pausable.EnforcedPause.selector);
        _release(rando, 6, 1, DOC, INV, payee, 10e6, 90);
    }

    function test_F00_releaseRevertsInsufficientBalance() public {
        _register(8, 1, payee, 40e6, DOC);
        vm.prank(gov);
        t.withdrawUSDC(payee, 480e6); // leaves 20e6 usable
        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.InsufficientTreasuryBalance.selector, uint256(20e6), uint256(40e6)));
        _release(rando, 8, 1, DOC, INV, payee, 40e6, 90);
        SynArcTreasury.SimulationResult memory r = t.simulateRelease(8, 1, DOC, INV, payee, 40e6, 90);
        assertEq(r.returnCode, 402);
        assertFalse(r.sufficientBalance);
    }

    function test_F00_simulateReleaseStatusCodes() public {
        SynArcTreasury.SimulationResult memory r = t.simulateRelease(0, 3, DOC, INV, payee, 10e6, 90);
        assertEq(r.returnCode, 404);
        _register(9, 1, payee, 10e6, DOC);
        r = t.simulateRelease(9, 1, DOC, INV, payee, 10e6, 90);
        assertTrue(r.canRelease);
        assertEq(r.returnCode, 200);
        assertEq(r.statusMessage, "READY_FOR_RELEASE");
        assertEq(t.simulateRelease(9, 1, DOC, INV, rando, 10e6, 90).returnCode, 403);
        assertEq(t.simulateRelease(9, 1, INV, INV, payee, 10e6, 90).returnCode, 422);
        assertEq(t.simulateRelease(9, 1, DOC, INV, payee, 11e6, 90).returnCode, 400);
        assertEq(t.simulateRelease(9, 1, DOC, INV, payee, 10e6, 10).returnCode, 412);
    }

    function test_F00_payeeChangeLifecycleGovernorOverrideAndErrors() public {
        _register(12, 1, payee, 10e6, DOC);
        vm.prank(rando);
        vm.expectRevert(bytes("Unauthorized payee change request"));
        t.requestPayeeChange(12, rando);
        vm.prank(owner);
        vm.expectRevert(SynArcTreasury.InvalidRecipient.selector);
        t.requestPayeeChange(12, address(0));
        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.NoPendingPayeeChange.selector, uint256(12)));
        t.confirmPayeeChange(12);

        address np = makeAddr("newPayee");
        vm.prank(owner);
        t.requestPayeeChange(12, np);
        uint256 expiry = vm.getBlockTimestamp() + 2 days;
        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.CooldownNotExpired.selector, vm.getBlockTimestamp(), expiry));
        t.confirmPayeeChange(12);
        _skip(2 days);
        t.confirmPayeeChange(12);
        (address cur, address pend,, bool has) = t.proposalPayees(12);
        assertEq(cur, np);
        assertEq(pend, address(0));
        assertFalse(has);
        // the order's original payee no longer matches
        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.PayeeMismatch.selector, np, payee));
        _release(rando, 12, 1, DOC, INV, payee, 10e6, 90);
        _release(rando, 12, 1, DOC, INV, np, 10e6, 90);
        assertEq(usdc.balanceOf(np), 10e6);

        vm.prank(rando);
        vm.expectRevert(bytes("Only governor or owner"));
        t.overridePayeeChange(12, rando);
        vm.prank(gov);
        vm.expectRevert(SynArcTreasury.InvalidRecipient.selector);
        t.overridePayeeChange(12, address(0));
    }

    // ------------------------------------------------------------------- F42
    function test_F42_proposalZeroSecondReleaseDifferentInvoiceReverts() public {
        _register(0, 1, payee, 10e6, DOC);
        _release(rando, 0, 1, DOC, INV, payee, 10e6, 90);
        assertEq(usdc.balanceOf(payee), 10e6);
        assertTrue(t.releasedOrders(keccak256(abi.encodePacked(uint256(0), uint256(1)))));
        assertFalse(t.proposalReleased(0));

        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.DuplicateRelease.selector, _key(0, 1, INV2)));
        _release(rando, 0, 1, DOC, INV2, payee, 10e6, 90);
        SynArcTreasury.SimulationResult memory r = t.simulateRelease(0, 1, DOC, INV2, payee, 10e6, 90);
        assertTrue(r.isDuplicate);
        assertFalse(r.canRelease);
        assertEq(r.statusMessage, "DUPLICATE_RELEASE");
        assertEq(r.returnCode, 409);
        assertEq(usdc.balanceOf(payee), 10e6);
    }

    function test_F42_normalSingleReleaseProposalPositiveEmitsAndPaysOnce() public {
        _register(5, 1, payee, 10e6, DOC);
        _expectMatchEvents(5, 1, INV, 10e6);
        _release(rando, 5, 1, DOC, INV, payee, 10e6, 90);
        assertEq(usdc.balanceOf(payee), 10e6);
        assertEq(t.usdcBalance(), 490e6);
        assertTrue(t.proposalReleased(5));
        assertTrue(t.executedReleases(_key(5, 1, INV)));
        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.DuplicateRelease.selector, _key(5, 1, INV)));
        _release(rando, 5, 1, DOC, INV, payee, 10e6, 90);
        assertEq(usdc.balanceOf(payee), 10e6);
        assertEq(t.getAllReleaseEntries().length, 1);
    }

    function test_F42_normalSingleReleaseProposalZeroEmitsAndPaysOnce() public {
        _register(0, 2, payee, 15e6, DOC);
        _expectMatchEvents(0, 2, INV, 15e6);
        _release(rando, 0, 2, DOC, INV, payee, 15e6, 90);
        assertEq(usdc.balanceOf(payee), 15e6);
        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.DuplicateRelease.selector, _key(0, 2, INV)));
        _release(rando, 0, 2, DOC, INV, payee, 15e6, 90);
        assertEq(usdc.balanceOf(payee), 15e6);
    }

    // ------------------------------------------------------------------- F43
    function test_F43_secondMilestoneOfSameProposalReverts_documentsOpenIssue() public {
        _register(7, 1, payee, 10e6, DOC);
        _register(7, 2, payee, 12e6, DOC);
        _release(rando, 7, 1, DOC, INV, payee, 10e6, 90);
        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.DuplicateRelease.selector, _key(7, 2, INV2)));
        _release(rando, 7, 2, DOC, INV2, payee, 12e6, 90);
        SynArcTreasury.SimulationResult memory r = t.simulateRelease(7, 2, DOC, INV2, payee, 12e6, 90);
        assertEq(r.returnCode, 409);
        assertEq(usdc.balanceOf(payee), 10e6);
    }

    // ------------------------------------------------------------------- F44
    function test_F44_anyoneReleasesUnderThresholdWithKnownDocHash_documentsOpenIssue() public {
        assertFalse(t.isAuthorizedAgent(rando));
        assertFalse(t.isAuthorizedReviewer(rando));
        _register(13, 1, payee, 40e6, DOC);
        // arbitrary invoice hash, max confidence claimed by a nobody
        _release(rando, 13, 1, DOC, keccak256("whatever"), payee, 40e6, 100);
        assertEq(usdc.balanceOf(payee), 40e6);
    }

    function test_F44_zeroExpectedDocumentHashAcceptsAnyNonZeroDoc_documentsOpenIssue() public {
        _register(14, 1, payee, 10e6, bytes32(0));
        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.DocumentReceiptMismatch.selector, bytes32(0), bytes32(0)));
        _release(rando, 14, 1, bytes32(0), INV, payee, 10e6, 90);
        _release(rando, 14, 1, keccak256("anything-at-all"), INV, payee, 10e6, 90);
        assertEq(usdc.balanceOf(payee), 10e6);
    }

    // ------------------------------------------------------------------- F46
    function test_F46_payeeRepeatedlyRestartsCooldownBlockingReleaseAndWithdraw_documentsOpenIssue() public {
        _register(3, 1, payee, 10e6, DOC);
        vm.prank(payee);
        t.requestPayeeChange(3, payee);
        (,, uint256 expiry1,) = t.proposalPayees(3);
        _skip(1.5 days);
        vm.prank(payee);
        t.requestPayeeChange(3, payee); // even to itself
        (,, uint256 expiry2,) = t.proposalPayees(3);
        assertGt(expiry2, expiry1);
        _skip(1 days); // past the ORIGINAL expiry
        assertGt(vm.getBlockTimestamp(), expiry1);
        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.PayeeCooldownActive.selector, payee, expiry2));
        _release(rando, 3, 1, DOC, INV, payee, 10e6, 90);
        vm.prank(gov);
        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.PayeeCooldownActive.selector, payee, expiry2));
        t.withdraw(3, payee, 10e6, URI);
        SynArcTreasury.SimulationResult memory r = t.simulateRelease(3, 1, DOC, INV, payee, 10e6, 90);
        assertTrue(r.payeeCooldownActive);
        assertEq(r.returnCode, 423);
        // only once the payee stops re-requesting does the release go through
        _skip(1.5 days);
        _release(rando, 3, 1, DOC, INV, payee, 10e6, 90);
        assertEq(usdc.balanceOf(payee), 10e6);
    }

    // ------------------------------------------------------------------- F50
    function test_F50_simulateSaysHumanApprovalButReviewerReleaseSucceeds_documentsOpenIssue() public {
        vm.prank(owner);
        t.setAuthorizedHumanReviewer(reviewer, true);
        _register(11, 1, payee, 100e6, DOC);
        SynArcTreasury.SimulationResult memory r = t.simulateRelease(11, 1, DOC, INV, payee, 100e6, 90);
        assertTrue(r.requiresHumanApproval);
        assertFalse(r.canRelease);
        assertEq(r.returnCode, 201);
        assertEq(r.statusMessage, "HUMAN_APPROVAL_REQUIRED");

        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.HumanApprovalRequired.selector, _key(11, 1, INV), uint256(100e6), uint256(50e6)));
        _release(rando, 11, 1, DOC, INV, payee, 100e6, 90);
        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.HumanApprovalRequired.selector, _key(11, 1, INV), uint256(100e6), uint256(50e6)));
        _release(agent, 11, 1, DOC, INV, payee, 100e6, 90);

        // simulate is caller-independent: it still says human approval is needed, yet a reviewer succeeds
        _release(reviewer, 11, 1, DOC, INV, payee, 100e6, 90);
        assertEq(usdc.balanceOf(payee), 100e6);
    }

    function test_F50_explicitHumanApprovalClearsSimulation() public {
        _register(15, 1, payee, 100e6, DOC);
        vm.prank(owner);
        t.approveReleaseHuman(_key(15, 1, INV));
        SynArcTreasury.SimulationResult memory r = t.simulateRelease(15, 1, DOC, INV, payee, 100e6, 90);
        assertTrue(r.canRelease);
        _release(rando, 15, 1, DOC, INV, payee, 100e6, 90);
        assertEq(usdc.balanceOf(payee), 100e6);
    }

    // ------------------------------------------------------------------- F54
    function test_F54_unregisteredOrderWithEoaGovernor_documentsOpenIssue() public {
        vm.prank(owner);
        SynArcTreasury fresh = new SynArcTreasury(address(usdc), address(eurc));
        assertEq(fresh.governor(), owner);
        assertEq(owner.code.length, 0);

        // proposalId > 0, unregistered: the try/catch around the EOA governor cannot decode empty return data
        (bool okSim, bytes memory dSim) = address(fresh).staticcall(
            abi.encodeCall(fresh.simulateRelease, (uint256(5), uint256(1), DOC, INV, payee, uint256(10e6), uint8(90)))
        );
        assertFalse(okSim);
        assertEq(dSim.length, 0);
        (bool okRel, bytes memory dRel) = address(fresh).call(
            abi.encodeCall(fresh.releaseMilestone, (uint256(5), uint256(1), DOC, INV, payee, uint256(10e6), uint8(90)))
        );
        assertFalse(okRel);
        assertEq(dRel.length, 0);

        // proposalId == 0, unregistered: the governor lookup is skipped -> structured 404 / OrderNotFound
        SynArcTreasury.SimulationResult memory r = fresh.simulateRelease(0, 1, DOC, INV, payee, 10e6, 90);
        assertFalse(r.orderMatches);
        assertEq(r.returnCode, 404);
        assertEq(r.statusMessage, "ORDER_NOT_FOUND_OR_NOT_SUCCEEDED");
        vm.expectRevert(abi.encodeWithSelector(SynArcTreasury.OrderNotFound.selector, uint256(0), uint256(1)));
        fresh.releaseMilestone(0, 1, DOC, INV, payee, 10e6, 90);
    }
}

/// @dev Treasury behaviours that need a REAL SynArcGovernor driving execute().
contract SynArcTreasuryGovernedTest is Test {
    MockERC20 internal usdc;
    MockERC20 internal eurc;
    SynArcToken internal token;
    SynArcTreasury internal t;
    SynArcGovernor internal g;

    address internal deployer = makeAddr("deployer");
    address internal owner = makeAddr("owner");
    address internal payee = makeAddr("payee");
    address internal attacker = makeAddr("attacker");
    address internal funder = makeAddr("funder");

    uint256 internal constant DELAY = 1 days;
    uint256 internal constant DUR = 1 hours;
    string internal constant URI = "ipfs://QmPgvwkpDNgHSTx3V7NrLwCrQbppN39Zpji6o3TwbtVuiU";

    function setUp() public {
        usdc = new MockERC20("USD Coin", "USDC", 6);
        eurc = new MockERC20("Euro Coin", "EURC", 6);
        vm.prank(deployer);
        token = new SynArcToken();
        vm.startPrank(owner);
        t = new SynArcTreasury(address(usdc), address(eurc));
        g = new SynArcGovernor(address(token), payable(address(t)), DELAY);
        t.setGovernor(address(g));
        vm.stopPrank();
        vm.prank(deployer);
        token.delegate(deployer);
        vm.roll(10);

        usdc.mint(funder, 1_000e6);
        vm.startPrank(funder);
        usdc.approve(address(t), type(uint256).max);
        t.depositUSDC(500e6);
        vm.stopPrank();
    }

    function _skip(uint256 secs) internal {
        vm.warp(vm.getBlockTimestamp() + secs);
    }

    function _execFunded(uint256 amount) internal returns (uint256 id) {
        vm.startPrank(deployer);
        id = g.propose("t", "d", "c", DUR, amount, payee, URI);
        g.castVote(id, 1);
        vm.stopPrank();
        _skip(DUR + DELAY + 1);
        g.execute(id);
    }

    // ------------------------------------------------------------------- F45
    function test_F45_governorExecuteMovesFundsWithoutOrderReceiptOrHumanApproval_documentsOpenIssue() public {
        uint256 amount = 100e6;
        assertGt(amount, t.humanReviewThreshold());
        uint256 id = _execFunded(amount);
        // no order was ever registered for this proposal
        for (uint256 m = 0; m < 3; m++) {
            (,,,,,, bool exists) = t.registeredOrders(keccak256(abi.encodePacked(id, m)));
            assertFalse(exists);
        }
        // funds left the accounting and a withdrawal is queued, with no human approval anywhere
        assertEq(t.usdcBalance(), 400e6);
        assertEq(t.usdcReserved(), 100e6);
        assertEq(t.withdrawalCount(), 1);
        assertTrue(t.proposalReleased(id));
        assertEq(t.getAllReleaseEntries().length, 1);
        assertEq(t.getAllReleaseEntries()[0].recipient, payee);
        _skip(1 days);
        t.executeWithdrawal(1);
        assertEq(usdc.balanceOf(payee), 100e6);
    }

    // ------------------------------------------------------------------- F09
    function test_F09_ownerCanCancelGovernanceApprovedQueuedPayout_documentsOpenIssue() public {
        uint256 id = _execFunded(100e6);
        assertEq(t.usdcBalance(), 400e6);
        vm.prank(owner);
        t.cancelWithdrawal(1);
        assertEq(t.usdcBalance(), 500e6);
        assertEq(t.usdcReserved(), 0);
        _skip(2 days);
        vm.expectRevert(bytes("Canceled"));
        t.executeWithdrawal(1);
        assertEq(usdc.balanceOf(payee), 0);
        assertEq(uint8(g.state(id)), uint8(SynArcGovernor.ProposalState.Executed));
    }

    // ------------------------------------------------------------------- F48
    function test_F48_overridePayeeChangeDoesNotRedirectAlreadyQueuedWithdrawal_documentsOpenIssue() public {
        uint256 id = _execFunded(100e6);
        vm.prank(owner);
        t.overridePayeeChange(id, attacker);
        _skip(1 days);
        t.executeWithdrawal(1);
        assertEq(usdc.balanceOf(payee), 100e6);
        assertEq(usdc.balanceOf(attacker), 0);
    }

    function test_F48_requestAndConfirmPayeeChangeDoesNotRedirectQueuedWithdrawal_documentsOpenIssue() public {
        uint256 id = _execFunded(100e6);
        vm.prank(owner);
        t.requestPayeeChange(id, attacker);
        _skip(2 days);
        t.confirmPayeeChange(id);
        (address cur,,,) = t.proposalPayees(id);
        assertEq(cur, attacker);
        t.executeWithdrawal(1);
        assertEq(usdc.balanceOf(payee), 100e6);
        assertEq(usdc.balanceOf(attacker), 0);
    }

    // ------------------------------------------------------------------- F59
    function test_F59_succeededProposalPaidInstantlyViaReleaseMilestone_documentsOpenIssue() public {
        uint256 amount = t.humanReviewThreshold();
        assertGt(amount, 0);
        vm.startPrank(deployer);
        uint256 id = g.propose("t", "d", "c", DUR, amount, payee, URI);
        g.castVote(id, 1);
        vm.stopPrank();
        _skip(DUR + DELAY + 1);
        assertEq(uint8(g.state(id)), uint8(SynArcGovernor.ProposalState.Succeeded));

        address nobody = makeAddr("nobody");
        assertTrue(nobody != t.agentAddress());
        assertFalse(t.isAuthorizedReviewer(nobody));
        assertTrue(nobody != address(g));

        uint256 treasuryBefore = t.usdcBalance();
        vm.prank(nobody);
        t.releaseMilestone(id, 1, keccak256(bytes(URI)), keccak256("any-invoice"), payee, amount, 100);

        // paid immediately: no queued withdrawal, no 24h delay
        assertEq(usdc.balanceOf(payee), amount);
        assertEq(t.withdrawalCount(), 0);
        assertEq(t.usdcBalance(), treasuryBefore - amount);
        assertTrue(t.proposalReleased(id));

        // governor can no longer execute the proposal
        vm.expectRevert(bytes("Treasury: duplicate execution prevented by idempotency guard"));
        g.execute(id);
        assertEq(uint8(g.state(id)), uint8(SynArcGovernor.ProposalState.Succeeded));
        assertEq(usdc.balanceOf(payee), amount);
    }

    // ------------------------------------------------------------------- F58
    function test_F58_proposalCannotBeQueuedAgainAfterOwnerCancels_documentsOpenIssue() public {
        uint256 id = _execFunded(100e6);
        vm.prank(owner);
        t.cancelWithdrawal(1);
        assertTrue(t.proposalReleased(id));
        assertEq(t.usdcBalance(), 500e6);
        // governor can no longer execute or re-queue the approved proposal
        vm.expectRevert(bytes("Proposal cannot be executed"));
        g.execute(id);
        vm.prank(address(g));
        vm.expectRevert(bytes("Treasury: duplicate execution prevented by idempotency guard"));
        t.withdraw(id, payee, 100e6, URI);
        assertEq(t.withdrawalCount(), 1);
        assertEq(usdc.balanceOf(payee), 0);
    }
}
