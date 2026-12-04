// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SynArcAgent} from "../contracts/SynArcAgent.sol";
import {SynArcGovernor} from "../contracts/SynArcGovernor.sol";
import {SynArcToken} from "../contracts/SynArcToken.sol";
import {SynArcTreasury} from "../contracts/SynArcTreasury.sol";
import {SynArcCrowdfund} from "../contracts/SynArcCrowdfund.sol";
import {MockERC20, MockUSDTLike, MockPuller, MockPartialCampaign} from "./SynArcMocks.sol";

contract SynArcAgentTest is Test {
    SynArcAgent internal agent;
    MockERC20 internal usdc;
    MockERC20 internal eurc;
    MockERC20 internal other;
    MockUSDTLike internal usdt;
    MockPuller internal puller;
    SynArcGovernor internal gov;
    SynArcTreasury internal treasury;
    SynArcToken internal token;

    address internal owner = makeAddr("owner");
    address internal executor = makeAddr("executor");
    address internal attacker = makeAddr("attacker");
    address internal rando = makeAddr("rando");
    address internal recipient = makeAddr("recipient");
    address internal creator = makeAddr("creator");

    string internal constant URI = "ipfs://QmPgvwkpDNgHSTx3V7NrLwCrQbppN39Zpji6o3TwbtVuiU";
    string internal constant UNAUTH = "Unauthorized: Caller is not executor or owner";

    function setUp() public {
        usdc = new MockERC20("USD Coin", "USDC", 6);
        eurc = new MockERC20("Euro Coin", "EURC", 6);
        other = new MockERC20("Other", "OTH", 6);
        usdt = new MockUSDTLike();
        puller = new MockPuller();
        agent = new SynArcAgent(owner, executor, "gpt-test");
        usdc.mint(address(agent), 1_000e6);
        usdt.mint(address(agent), 1_000e6);

        token = new SynArcToken();
        vm.startPrank(owner);
        treasury = new SynArcTreasury(address(usdc), address(eurc));
        gov = new SynArcGovernor(address(token), payable(address(treasury)), 1 days);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- helpers
    function _crowd(address tok) internal returns (SynArcCrowdfund c) {
        string[] memory t = new string[](1);
        uint256[] memory a = new uint256[](1);
        string[] memory d = new string[](1);
        a[0] = 500e6;
        c = new SynArcCrowdfund(creator, recipient, tok, 500e6, 30, true, "T", "D", "C", t, a, d);
    }

    function _pull(address tok, uint256 amt, bool half) internal pure returns (bytes memory) {
        return abi.encodeCall(MockPuller.pull, (tok, amt, half));
    }

    function _yield(address target, address tok, uint256 amt, bytes memory data) internal {
        vm.prank(executor);
        agent.executeYieldStrategy(target, tok, amt, data);
    }

    // ------------------------------------------------------------------- F21
    function test_F21_constructorRevertsOnZeroExecutor() public {
        vm.expectRevert(bytes("Invalid executor address"));
        new SynArcAgent(owner, address(0), "m");
    }

    function test_F21_constructorStoresAndEmitsExecutorUpdated() public {
        vm.expectEmit(true, true, false, false);
        emit SynArcAgent.ExecutorUpdated(address(0), executor);
        SynArcAgent a = new SynArcAgent(owner, executor, "fw");
        assertEq(a.owner(), owner);
        assertEq(a.executor(), executor);
        assertEq(a.frameworkModel(), "fw");
        assertEq(a.maxRebalanceAmount(), 50e6);
    }

    // ------------------------------------------------------------------- F00
    function test_F00_adminSettersAndAccessControl() public {
        vm.prank(rando);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, rando));
        agent.setExecutor(rando);
        vm.prank(executor);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, executor));
        agent.setMaxRebalanceAmount(1);

        vm.startPrank(owner);
        vm.expectEmit(true, true, false, false, address(agent));
        emit SynArcAgent.ExecutorUpdated(executor, rando);
        agent.setExecutor(rando);
        vm.expectRevert(bytes("Invalid executor address"));
        agent.setExecutor(address(0));
        vm.expectEmit(false, false, false, true, address(agent));
        emit SynArcAgent.MaxRebalanceAmountUpdated(50e6, 80e6);
        agent.setMaxRebalanceAmount(80e6);
        agent.setFrameworkModel("new-model");
        vm.stopPrank();
        assertEq(agent.executor(), rando);
        assertEq(agent.maxRebalanceAmount(), 80e6);
        assertEq(agent.frameworkModel(), "new-model");
    }

    function test_F00_pauseByExecutorUnpauseOnlyOwner() public {
        vm.prank(executor);
        agent.pause();
        assertTrue(agent.paused());
        vm.prank(rando);
        vm.expectRevert(bytes(UNAUTH));
        agent.pause();
        vm.prank(executor);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, executor));
        agent.unpause();
        vm.prank(executor);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        agent.executeYieldStrategy(address(puller), address(usdc), 1, "");
        vm.prank(owner);
        agent.unpause();
        assertFalse(agent.paused());
    }

    function test_F00_isValidAttestationURIBaseline() public view {
        assertTrue(agent.isValidAttestationURI(URI));
        assertTrue(agent.isValidAttestationURI("ipfs://bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi"));
        assertTrue(agent.isValidAttestationURI("https://example.org/a"));
        assertFalse(agent.isValidAttestationURI("ipfs://Qmshort"));
        assertFalse(agent.isValidAttestationURI(""));
        assertFalse(agent.isValidAttestationURI("ftp://example.org/abcdef"));
    }

    function test_F00_submitDAOProposalHappyPathAndEvents() public {
        bytes32 actionId = keccak256("action-1");
        vm.expectEmit(true, true, false, true, address(agent));
        emit SynArcAgent.DAOProposalCreated(address(gov), 1, "Fund X");
        vm.expectEmit(true, true, true, true, address(agent));
        emit SynArcAgent.AgentAction(actionId, 1, recipient, 10e6, "PROPOSAL_SUBMITTED", URI, "desc", vm.getBlockTimestamp());
        vm.prank(executor);
        uint256 id = agent.submitDAOProposal(address(gov), "Fund X", "desc", "cat", 1 hours, 10e6, recipient, URI, actionId);
        assertEq(id, 1);
        assertTrue(agent.processedActionKeys(actionId));
        assertEq(gov.getProposalDeliverable(1), URI);
        (address tgt, uint256 impact,,,) = gov.getProposalExecutionData(1);
        assertEq(tgt, recipient);
        assertEq(impact, 10e6);
    }

    function test_F00_submitDAOProposalIdempotentAndValidated() public {
        bytes32 actionId = keccak256("a");
        vm.startPrank(executor);
        agent.submitDAOProposal(address(gov), "t", "d", "c", 1 hours, 0, address(0), "", actionId);
        vm.expectRevert(bytes("Agent: action already processed (idempotency guard)"));
        agent.submitDAOProposal(address(gov), "t", "d", "c", 1 hours, 0, address(0), "", actionId);
        vm.expectRevert(bytes("Agent: valid deliverable attestation URI required"));
        agent.submitDAOProposal(address(gov), "t", "d", "c", 1 hours, 10e6, recipient, "bad", bytes32(0));
        vm.expectRevert(bytes("Amount exceeds limit per rebalance"));
        agent.submitDAOProposal(address(gov), "t", "d", "c", 1 hours, 51e6, recipient, URI, bytes32(0));
        vm.stopPrank();
        vm.prank(rando);
        vm.expectRevert(bytes(UNAUTH));
        agent.submitDAOProposal(address(gov), "t", "d", "c", 1 hours, 0, address(0), "", bytes32(0));
        // a failed call rolled back its actionId reservation only for that call; first one stays
        assertEq(gov.proposalCount(), 1);
    }

    function test_F00_submitDAOProposalSevenArgOverload() public {
        vm.prank(owner);
        uint256 id = agent.submitDAOProposal(address(gov), "t", "d", "c", 1 hours, 0, address(0));
        assertEq(id, 1);
        vm.prank(executor);
        vm.expectRevert(bytes("Agent: valid deliverable attestation URI required"));
        agent.submitDAOProposal(address(gov), "t", "d", "c", 1 hours, 5e6, recipient);
    }

    function test_F00_recordAgentActionHappyAndGuards() public {
        bytes32 id = keccak256("rec");
        vm.expectEmit(true, true, true, true, address(agent));
        emit SynArcAgent.AgentAction(id, 3, recipient, 7, "TYPE", URI, "why", vm.getBlockTimestamp());
        vm.prank(executor);
        agent.recordAgentAction(id, 3, recipient, 7, "TYPE", URI, "why");
        vm.prank(executor);
        vm.expectRevert(bytes("Agent: action already processed (idempotency guard)"));
        agent.recordAgentAction(id, 3, recipient, 7, "TYPE", URI, "why");
        vm.prank(executor);
        vm.expectRevert(bytes("Agent: invalid deliverable attestation format"));
        agent.recordAgentAction(bytes32(0), 3, recipient, 7, "TYPE", "junk", "why");
        vm.prank(executor);
        agent.recordAgentAction(bytes32(0), 3, recipient, 7, "TYPE", "", "why");
        vm.prank(rando);
        vm.expectRevert(bytes(UNAUTH));
        agent.recordAgentAction(bytes32(0), 3, recipient, 7, "TYPE", "", "why");
    }

    function test_F00_queuedWithdrawalTokenLifecycle() public {
        vm.prank(rando);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, rando));
        agent.queueWithdrawal(address(usdc), payable(recipient), 1);
        vm.startPrank(owner);
        vm.expectRevert(bytes("Invalid recipient address"));
        agent.queueWithdrawal(address(usdc), payable(address(0)), 1);
        vm.expectRevert(bytes("Amount must be > 0"));
        agent.queueWithdrawal(address(usdc), payable(recipient), 0);
        vm.expectEmit(true, true, true, true, address(agent));
        emit SynArcAgent.WithdrawalQueued(1, address(usdc), recipient, 100e6, vm.getBlockTimestamp() + 1 days);
        agent.queueWithdrawal(address(usdc), payable(recipient), 100e6);
        vm.expectRevert(bytes("Timelock not expired"));
        agent.executeWithdrawal(1);
        vm.warp(vm.getBlockTimestamp() + 1 days);
        vm.expectEmit(true, true, true, true, address(agent));
        emit SynArcAgent.WithdrawalExecuted(1, address(usdc), recipient, 100e6);
        agent.executeWithdrawal(1);
        vm.expectRevert(bytes("Already executed"));
        agent.executeWithdrawal(1);
        vm.expectRevert(bytes("Invalid withdrawal ID"));
        agent.executeWithdrawal(5);
        vm.stopPrank();
        assertEq(usdc.balanceOf(recipient), 100e6);
        assertEq(agent.getQueuedWithdrawals().length, 1);
    }

    function test_F00_queuedWithdrawalNativeAndCancel() public {
        vm.deal(address(agent), 3 ether);
        vm.startPrank(owner);
        agent.queueWithdrawal(address(0), payable(recipient), 1 ether);
        agent.queueWithdrawal(address(usdc), payable(recipient), 5e6);
        vm.warp(vm.getBlockTimestamp() + 1 days);
        agent.executeWithdrawal(1);
        assertEq(recipient.balance, 1 ether);
        vm.expectEmit(true, false, false, false, address(agent));
        emit SynArcAgent.WithdrawalCanceled(2);
        agent.cancelWithdrawal(2);
        vm.expectRevert(bytes("Already canceled"));
        agent.cancelWithdrawal(2);
        vm.expectRevert(bytes("Canceled"));
        agent.executeWithdrawal(2);
        vm.expectRevert(bytes("Already executed"));
        agent.cancelWithdrawal(1);
        vm.expectRevert(bytes("Invalid withdrawal ID"));
        agent.cancelWithdrawal(9);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------- F15
    function test_F15_revertsWhenStrategySpendsMoreThanAmount() public {
        bytes memory data = abi.encodeWithSignature("transfer(address,uint256)", attacker, 10e6 + 1);
        vm.prank(executor);
        vm.expectRevert(bytes("Strategy spent more than amount"));
        agent.executeYieldStrategy(address(usdc), address(usdc), 10e6, data);
        assertEq(usdc.balanceOf(attacker), 0);
        assertEq(usdc.balanceOf(address(agent)), 1_000e6);
    }

    function test_F15_passesWhenStrategySpendsExactlyAmountViaTokenTransfer() public {
        bytes memory data = abi.encodeWithSignature("transfer(address,uint256)", recipient, 10e6);
        vm.expectEmit(true, false, false, true, address(agent));
        emit SynArcAgent.StrategyExecuted(address(usdc), 10e6);
        _yield(address(usdc), address(usdc), 10e6, data);
        assertEq(usdc.balanceOf(recipient), 10e6);
        assertEq(usdc.balanceOf(address(agent)), 990e6);
        assertEq(usdc.allowance(address(agent), address(usdc)), 0);
    }

    function test_F15_passesWhenStrategySpendsLessThanAmount() public {
        bytes memory data = abi.encodeWithSignature("transfer(address,uint256)", recipient, 4e6);
        _yield(address(usdc), address(usdc), 10e6, data);
        assertEq(usdc.balanceOf(recipient), 4e6);
    }

    function test_F15_pullFundsIntoAgentFromTreasuryWithdraw() public {
        // a treasury that treats the agent as governor AND payout agent: withdraw sends to the agent
        vm.startPrank(owner);
        SynArcTreasury t2 = new SynArcTreasury(address(usdc), address(eurc));
        t2.setGovernor(address(agent));
        t2.setAgentAddress(address(agent));
        vm.stopPrank();
        usdc.mint(address(t2), 100e6);
        t2.syncBalance();
        uint256 before = usdc.balanceOf(address(agent));
        bytes memory data = abi.encodeWithSignature("withdraw(address,uint256)", address(agent), 25e6);
        _yield(address(t2), address(usdc), 25e6, data);
        assertEq(usdc.balanceOf(address(agent)), before + 25e6);
        assertEq(usdc.balanceOf(address(t2)), 75e6);
        assertEq(usdc.allowance(address(agent), address(t2)), 0);
    }

    function test_F15_amountAndAccessLimitsStillEnforced() public {
        vm.prank(executor);
        vm.expectRevert(bytes("Amount must be > 0"));
        agent.executeYieldStrategy(address(puller), address(usdc), 0, "");
        vm.prank(executor);
        vm.expectRevert(bytes("Amount exceeds limit per rebalance"));
        agent.executeYieldStrategy(address(puller), address(usdc), 51e6, "");
        vm.prank(rando);
        vm.expectRevert(bytes(UNAUTH));
        agent.executeYieldStrategy(address(puller), address(usdc), 1, "");
        vm.prank(executor);
        vm.expectRevert(bytes("Yield strategy execution failed"));
        agent.executeYieldStrategy(address(puller), address(usdc), 1e6, hex"deadbeef");
    }

    function test_F15_crossTokenBypassStillPossible_documentsOpenIssue() public {
        uint256 full = usdc.balanceOf(address(agent));
        bytes memory data = abi.encodeWithSignature("transfer(address,uint256)", attacker, full);
        // declared token is an unrelated token; the real USDC is the call target
        _yield(address(usdc), address(other), 1e6, data);
        assertEq(usdc.balanceOf(attacker), full);
        assertEq(usdc.balanceOf(address(agent)), 0);
        assertGt(full, agent.maxRebalanceAmount());
    }

    // ------------------------------------------------------------------- F16
    function test_F16_fundCampaignLeavesZeroAllowanceAndContributes() public {
        SynArcCrowdfund c = _crowd(address(usdc));
        vm.expectEmit(true, false, false, true, address(agent));
        emit SynArcAgent.CampaignFunded(address(c), 20e6);
        vm.prank(executor);
        agent.fundCampaign(address(c), address(usdc), 20e6);
        assertEq(c.contributions(address(agent)), 20e6);
        assertEq(usdc.allowance(address(agent), address(c)), 0);
        assertEq(usdc.balanceOf(address(c)), 20e6);
    }

    function test_F16_fundCampaignZeroAllowanceWhenTargetConsumesOnlyPartOfIt() public {
        MockPartialCampaign pc = new MockPartialCampaign(address(usdc));
        vm.prank(executor);
        agent.fundCampaign(address(pc), address(usdc), 20e6);
        assertEq(usdc.balanceOf(address(pc)), 10e6);
        assertEq(usdc.allowance(address(agent), address(pc)), 0);
    }

    function test_F16_fundCampaignWorksWithUsdtStyleToken() public {
        SynArcCrowdfund c = _crowd(address(usdt));
        vm.startPrank(executor);
        agent.fundCampaign(address(c), address(usdt), 20e6);
        assertEq(usdt.allowance(address(agent), address(c)), 0);
        // a second call must not trip the "non-zero to non-zero" approve guard
        agent.fundCampaign(address(c), address(usdt), 30e6);
        vm.stopPrank();
        assertEq(c.contributions(address(agent)), 50e6);
        assertEq(usdt.allowance(address(agent), address(c)), 0);

        MockPartialCampaign pc = new MockPartialCampaign(address(usdt));
        vm.startPrank(executor);
        agent.fundCampaign(address(pc), address(usdt), 20e6);
        agent.fundCampaign(address(pc), address(usdt), 20e6);
        vm.stopPrank();
        assertEq(usdt.allowance(address(agent), address(pc)), 0);
        assertEq(usdt.balanceOf(address(pc)), 20e6);
    }

    function test_F16_fundCampaignGuards() public {
        SynArcCrowdfund c = _crowd(address(usdc));
        vm.startPrank(executor);
        vm.expectRevert(bytes("Amount must be > 0"));
        agent.fundCampaign(address(c), address(usdc), 0);
        vm.expectRevert(bytes("Amount exceeds limit per rebalance"));
        agent.fundCampaign(address(c), address(usdc), 51e6);
        vm.stopPrank();
        vm.prank(rando);
        vm.expectRevert(bytes(UNAUTH));
        agent.fundCampaign(address(c), address(usdc), 1);
    }

    // ------------------------------------------------------------------- F17
    function test_F17_yieldStrategyLeavesZeroAllowanceFullAndPartialConsumption() public {
        _yield(address(puller), address(usdc), 20e6, _pull(address(usdc), 20e6, false));
        assertEq(usdc.balanceOf(address(puller)), 20e6);
        assertEq(usdc.allowance(address(agent), address(puller)), 0);

        _yield(address(puller), address(usdc), 20e6, _pull(address(usdc), 20e6, true));
        assertEq(usdc.balanceOf(address(puller)), 30e6);
        assertEq(usdc.allowance(address(agent), address(puller)), 0);
    }

    function test_F17_yieldStrategyWorksWithUsdtStyleToken() public {
        _yield(address(puller), address(usdt), 20e6, _pull(address(usdt), 20e6, false));
        assertEq(usdt.allowance(address(agent), address(puller)), 0);
        _yield(address(puller), address(usdt), 20e6, _pull(address(usdt), 20e6, true)); // residual allowance, then reset
        assertEq(usdt.allowance(address(agent), address(puller)), 0);
        _yield(address(puller), address(usdt), 20e6, _pull(address(usdt), 20e6, true));
        assertEq(usdt.balanceOf(address(puller)), 40e6);
        assertEq(usdt.allowance(address(agent), address(puller)), 0);
    }

    // ------------------------------------------------------------------- F20
    function test_F20_revertsForZeroAddressTarget() public {
        vm.prank(executor);
        vm.expectRevert(bytes("Invalid target contract"));
        agent.executeYieldStrategy(address(0), address(usdc), 1e6, "");
    }

    function test_F20_revertsForEoaTarget() public {
        vm.prank(executor);
        vm.expectRevert(bytes("Invalid target contract"));
        agent.executeYieldStrategy(attacker, address(usdc), 1e6, "");
        assertEq(usdc.allowance(address(agent), attacker), 0);
    }

    // ------------------------------------------------------------------- F18
    function test_F18_repeatedCallsEachWithinCapMoveMoreThanCapInTotal_documentsOpenIssue() public {
        uint256 cap = agent.maxRebalanceAmount();
        bytes memory data = abi.encodeWithSignature("transfer(address,uint256)", attacker, cap);
        vm.startPrank(executor);
        for (uint256 i = 0; i < 4; i++) {
            agent.executeYieldStrategy(address(usdc), address(usdc), cap, data);
        }
        vm.stopPrank();
        assertEq(usdc.balanceOf(attacker), 4 * cap);
        assertGt(usdc.balanceOf(attacker), cap);
        assertEq(agent.maxRebalanceAmount(), cap);
    }

    // ------------------------------------------------------------------- F19
    function test_F19_registerOnRegistryRevertsWithoutRegistryImplementation_documentsOpenIssue() public {
        assertEq(agent.ERC8004_REGISTRY().code.length, 0);
        vm.prank(executor);
        vm.expectRevert();
        agent.registerOnRegistry("n", "d", "c", "uri");
        vm.prank(owner);
        vm.expectRevert();
        agent.registerOnRegistry("n", "d", "c", "uri");
        vm.prank(rando);
        vm.expectRevert(bytes(UNAUTH));
        agent.registerOnRegistry("n", "d", "c", "uri");
    }

    // ------------------------------------------------------------------- F22
    function test_F22_fallbackAcceptsArbitraryCalldata_documentsOpenIssue() public {
        (bool ok,) = address(agent).call(hex"deadbeef0000000000000000000000000000000000000000000000000000000000000001");
        assertTrue(ok);
        (ok,) = address(agent).call(abi.encodeWithSignature("doesNotExist(uint256)", 42));
        assertTrue(ok);
        vm.deal(address(this), 2 ether);
        (ok,) = address(agent).call{value: 1 ether}(hex"01020304");
        assertTrue(ok);
        assertEq(address(agent).balance, 1 ether);
        (ok,) = address(agent).call{value: 1}("");
        assertTrue(ok);
    }

    // ------------------------------------------------------------------- F10
    function test_F10_renounceWhilePausedLeavesAgentPermanentlyPaused_documentsOpenIssue() public {
        vm.prank(executor);
        agent.pause();
        vm.prank(owner);
        agent.renounceOwnership();
        assertEq(agent.owner(), address(0));
        assertTrue(agent.paused());
        address[3] memory callers = [owner, executor, rando];
        for (uint256 i = 0; i < callers.length; i++) {
            vm.prank(callers[i]);
            vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, callers[i]));
            agent.unpause();
        }
        assertTrue(agent.paused());
        vm.prank(executor);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        agent.fundCampaign(address(puller), address(usdc), 1);
    }

    // ------------------------------------------------------------------- F15 (approve on token)
    function test_F15_approveOnTokenCreatesThirdPartyAllowance_documentsOpenIssue() public {
        uint256 full = usdc.balanceOf(address(agent));
        assertGt(full, agent.maxRebalanceAmount());
        bytes memory data = abi.encodeCall(IERC20.approve, (attacker, type(uint256).max));
        // no balance moves, so the balance-bound check passes
        _yield(address(usdc), address(usdc), 1, data);
        assertEq(usdc.balanceOf(address(agent)), full);
        // post-call forceApprove(target, 0) clears the allowance to the token contract only
        assertEq(usdc.allowance(address(agent), address(usdc)), 0);
        // the third-party allowance survives
        assertEq(usdc.allowance(address(agent), attacker), type(uint256).max);
        vm.prank(attacker);
        usdc.transferFrom(address(agent), attacker, full);
        assertEq(usdc.balanceOf(attacker), full);
        assertEq(usdc.balanceOf(address(agent)), 0);
    }

    // ------------------------------------------------------------------- F60
    function test_F60_sevenArgSubmitDAOProposalRevertsForFundedProposal_documentsOpenIssue() public {
        // funded (treasuryImpactValue > 0): legacy overload forwards an empty deliverable URI -> rejected
        vm.prank(executor);
        vm.expectRevert(bytes("Agent: valid deliverable attestation URI required"));
        agent.submitDAOProposal(address(gov), "t", "d", "c", 1 hours, 1e6, recipient);
        assertEq(gov.proposalCount(), 0);
        // unfunded (treasuryImpactValue == 0): succeeds
        vm.prank(executor);
        uint256 id = agent.submitDAOProposal(address(gov), "t", "d", "c", 1 hours, 0, recipient);
        assertEq(id, 1);
        assertEq(gov.proposalCount(), 1);
    }

    // ------------------------------------------------------------------- F28
    function test_F28_transferOwnershipImmediateNoAcceptance_documentsOpenIssue() public {
        vm.prank(owner);
        agent.transferOwnership(rando);
        assertEq(agent.owner(), rando);
        vm.prank(rando);
        agent.setMaxRebalanceAmount(1);
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, owner));
        agent.setMaxRebalanceAmount(2);
    }
}
