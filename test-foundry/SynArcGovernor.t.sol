// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {SynArcGovernor} from "../contracts/SynArcGovernor.sol";
import {SynArcToken} from "../contracts/SynArcToken.sol";
import {SynArcTreasury} from "../contracts/SynArcTreasury.sol";
import {SynArcAgent} from "../contracts/SynArcAgent.sol";
import {MockERC20} from "./SynArcMocks.sol";

contract SynArcGovernorTest is Test {
    SynArcToken internal token;
    SynArcTreasury internal treasury;
    SynArcGovernor internal gov;
    MockERC20 internal usdc;
    MockERC20 internal eurc;

    address internal deployer = makeAddr("deployer");
    address internal owner = makeAddr("owner");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal dust = makeAddr("dust");
    address internal nobody = makeAddr("nobody");
    address internal payee = makeAddr("payee");
    address internal funder = makeAddr("funder");

    uint256 internal constant DELAY = 1 days;
    uint256 internal constant DUR = 1 hours;
    string internal constant URI = "ipfs://QmPgvwkpDNgHSTx3V7NrLwCrQbppN39Zpji6o3TwbtVuiU";

    event ProposalExecuted(uint256 indexed proposalId);
    event ProposalCanceled(uint256 indexed proposalId);
    event VoteCast(address indexed voter, uint256 indexed proposalId, uint8 support, uint256 weight, string reason);

    function setUp() public {
        usdc = new MockERC20("USD Coin", "USDC", 6);
        eurc = new MockERC20("Euro Coin", "EURC", 6);
        vm.prank(deployer);
        token = new SynArcToken();
        vm.startPrank(owner);
        treasury = new SynArcTreasury(address(usdc), address(eurc));
        gov = new SynArcGovernor(address(token), payable(address(treasury)), DELAY);
        treasury.setGovernor(address(gov));
        vm.stopPrank();

        vm.startPrank(deployer);
        token.delegate(deployer);
        token.transfer(alice, 1_000e18);
        token.transfer(bob, 2_000e18);
        token.transfer(dust, 1);
        vm.stopPrank();
        vm.prank(alice);
        token.delegate(alice);
        vm.prank(bob);
        token.delegate(bob);
        vm.prank(dust);
        token.delegate(dust);
        vm.roll(10);

        usdc.mint(funder, 1_000e6);
        eurc.mint(funder, 1_000e6);
        vm.startPrank(funder);
        usdc.approve(address(treasury), type(uint256).max);
        eurc.approve(address(treasury), type(uint256).max);
        treasury.depositUSDC(500e6);
        treasury.depositEURC(500e6);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- helpers
    function _propose(address who, uint256 impact, address target, string memory uri) internal returns (uint256 id) {
        vm.prank(who);
        id = gov.propose("t", "d", "c", DUR, impact, target, uri);
    }

    function _vote(address who, uint256 id, uint8 support) internal {
        vm.prank(who);
        gov.castVote(id, support);
    }

    function _skip(uint256 secs) internal {
        vm.warp(vm.getBlockTimestamp() + secs);
    }

    function _pastEnd() internal {
        _skip(DUR + 1);
    }

    function _pastDelay() internal {
        _skip(DUR + DELAY + 1);
    }

    function _assertState(uint256 id, SynArcGovernor.ProposalState s) internal view {
        assertEq(uint8(gov.state(id)), uint8(s));
    }

    function _fundedPassing(uint256 amount) internal returns (uint256 id) {
        id = _propose(deployer, amount, payee, URI);
        _vote(deployer, id, 1);
        _pastDelay();
    }

    // ------------------------------------------------------------------- F00
    function test_F00_proposeEmitsAndStoresFields() public {
        vm.expectEmit(true, true, false, false, address(gov));
        emit SynArcGovernor.ProposalCreated(1, alice, "", "", "", 0, 0, 0, address(0), "");
        uint256 id = _propose(alice, 0, address(0), "");
        assertEq(id, 1);
        assertEq(gov.proposalCount(), 1);
        _assertState(id, SynArcGovernor.ProposalState.Active);
        assertEq(gov.getProposalDeliverableHash(id), bytes32(0));
    }

    function test_F00_proposeFundedRequiresValidUri() public {
        vm.prank(alice);
        vm.expectRevert(bytes("Governor: valid attestation URI required (ipfs://baf..., ipfs://Qm..., https://, or cctp:0x...)"));
        gov.propose("t", "d", "c", DUR, 10e6, payee, "not-a-uri");
        uint256 id = _propose(alice, 10e6, payee, "https://example.org/doc.pdf");
        assertEq(gov.getProposalDeliverable(id), "https://example.org/doc.pdf");
        assertEq(gov.getProposalDeliverableHash(id), keccak256(bytes("https://example.org/doc.pdf")));
    }

    function test_F00_voteWeightsEventsAndReverts() public {
        uint256 id = _propose(alice, 0, address(0), "");
        vm.expectEmit(true, true, false, true, address(gov));
        emit VoteCast(alice, id, 1, 1_000e18, "");
        _vote(alice, id, 1);
        _vote(bob, id, 0);
        vm.prank(dust);
        gov.castVoteWithReason(id, 2, "abstain");
        (,,,,,,,, uint256 f, uint256 a, uint256 ab,,,,,) = gov.getProposal(id);
        assertEq(f, 1_000e18);
        assertEq(a, 2_000e18);
        assertEq(ab, 1);

        vm.prank(alice);
        vm.expectRevert(bytes("Already voted"));
        gov.castVote(id, 1);
        vm.prank(nobody);
        vm.expectRevert(bytes("No voting power"));
        gov.castVote(id, 1);
        vm.prank(deployer);
        vm.expectRevert(bytes("Invalid vote support option"));
        gov.castVote(id, 3);
        vm.expectRevert(bytes("Proposal does not exist"));
        gov.state(99);
        _pastEnd();
        vm.prank(deployer);
        vm.expectRevert(bytes("Proposal is not active"));
        gov.castVote(id, 1);
    }

    function test_F00_largeWithdrawalNeedsSupermajority() public {
        uint256 id = _propose(alice, 100e6, payee, URI);
        _vote(alice, id, 1); // 1000
        _vote(bob, id, 0); // 2000 -> 33% for
        _pastDelay();
        _assertState(id, SynArcGovernor.ProposalState.Defeated);

        uint256 id2 = _propose(alice, 100e6, payee, URI);
        _vote(bob, id2, 1); // 2000
        _vote(alice, id2, 0); // 1000 -> 66.67% for
        _pastDelay();
        _assertState(id2, SynArcGovernor.ProposalState.Succeeded);
    }

    function test_F00_cancelDefeatedWorks() public {
        uint256 id = _propose(alice, 0, address(0), "");
        _vote(alice, id, 0);
        _pastEnd();
        vm.expectEmit(true, false, false, false, address(gov));
        emit ProposalCanceled(id);
        gov.cancel(id);
        _assertState(id, SynArcGovernor.ProposalState.Canceled);
    }

    function test_F00_executeEmitsAndCannotRunTwice() public {
        uint256 id = _propose(deployer, 0, address(0), "");
        _vote(deployer, id, 1);
        _pastDelay();
        vm.expectEmit(true, false, false, false, address(gov));
        emit ProposalExecuted(id);
        gov.execute(id);
        _assertState(id, SynArcGovernor.ProposalState.Executed);
        vm.expectRevert(bytes("Proposal cannot be executed"));
        gov.execute(id);
    }

    function test_F00_executeRevertsBeforeDelay() public {
        uint256 id = _propose(deployer, 0, address(0), "");
        _vote(deployer, id, 1);
        _pastEnd();
        _assertState(id, SynArcGovernor.ProposalState.Queued);
        vm.expectRevert(bytes("Proposal cannot be executed"));
        gov.execute(id);
    }

    function test_F00_executeFundedWithZeroTargetDoesNotTouchTreasury() public {
        uint256 id = _propose(deployer, 100e6, address(0), URI);
        _vote(deployer, id, 1);
        _pastDelay();
        gov.execute(id);
        assertEq(treasury.usdcBalance(), 500e6);
        assertEq(treasury.withdrawalCount(), 0);
    }

    // ------------------------------------------------------------------- F35
    function test_F35_publicGettersReturnConstructorValues() public view {
        assertEq(address(gov.token()), address(token));
        assertEq(address(gov.treasury()), address(treasury));
        assertEq(gov.executionDelay(), DELAY);
        assertEq(gov.largeWithdrawalThreshold(), 50e6);
        assertEq(gov.largeWithdrawalVotingThreshold(), 66);
    }

    // ------------------------------------------------------------------- F39
    function test_F39_constructorRevertsZeroToken() public {
        vm.expectRevert(bytes("Invalid token address"));
        new SynArcGovernor(address(0), payable(address(treasury)), DELAY);
    }

    function test_F39_constructorRevertsZeroTreasury() public {
        vm.expectRevert(bytes("Invalid treasury address"));
        new SynArcGovernor(address(token), payable(address(0)), DELAY);
    }

    // ------------------------------------------------------------------- F05
    function test_F05_executeIsNotPayable() public {
        uint256 id = _fundedPassing(100e6);
        _assertState(id, SynArcGovernor.ProposalState.Succeeded);
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(gov).call{value: 1}(abi.encodeCall(gov.execute, (id)));
        assertFalse(ok);
        assertEq(address(gov).balance, 0);
        _assertState(id, SynArcGovernor.ProposalState.Succeeded);
    }

    function test_F05_executeWithoutValueReachesTreasuryQueue() public {
        uint256 id = _fundedPassing(100e6);
        gov.execute(id);
        _assertState(id, SynArcGovernor.ProposalState.Executed);
        assertEq(treasury.withdrawalCount(), 1);
        SynArcTreasury.QueuedWithdrawal[] memory q = treasury.getQueuedWithdrawals();
        assertEq(q[0].recipient, payee);
        assertEq(q[0].amount, 100e6);
        assertEq(q[0].token, address(usdc));
        assertEq(q[0].deliverableURI, URI);
        assertEq(treasury.usdcBalance(), 400e6);
        assertEq(treasury.usdcReserved(), 100e6);
        assertTrue(treasury.proposalReleased(id));
        // funds are still in the treasury until the timelock expires
        assertEq(usdc.balanceOf(payee), 0);
        _skip(1 days);
        treasury.executeWithdrawal(1);
        assertEq(usdc.balanceOf(payee), 100e6);
    }

    // ------------------------------------------------------------------- F01
    function test_F01_zeroDurationProposalPassesOneSecondLaterWithSoleVoter_documentsOpenIssue() public {
        vm.startPrank(owner);
        SynArcGovernor g0 = new SynArcGovernor(address(token), payable(address(treasury)), 0);
        treasury.setGovernor(address(g0));
        vm.stopPrank();

        vm.startPrank(deployer);
        uint256 id = g0.propose("t", "d", "c", 0, 100e6, payee, URI);
        g0.castVote(id, 1);
        vm.stopPrank();
        assertEq(uint8(g0.state(id)), uint8(SynArcGovernor.ProposalState.Active));

        _skip(1);
        assertEq(uint8(g0.state(id)), uint8(SynArcGovernor.ProposalState.Succeeded));
        g0.execute(id);
        assertEq(treasury.withdrawalCount(), 1);
        assertEq(treasury.getQueuedWithdrawals()[0].recipient, payee);
        assertEq(treasury.getQueuedWithdrawals()[0].amount, 100e6);
    }

    // ------------------------------------------------------------------- F02
    function test_F02_singleSmallestUnitVotePassesProposal_documentsOpenIssue() public {
        uint256 id = _propose(alice, 0, address(0), "");
        _vote(dust, id, 1); // 1 wei of sARC
        _pastDelay();
        _assertState(id, SynArcGovernor.ProposalState.Succeeded);
        assertGt(token.totalSupply(), 1e24);
        gov.execute(id);
        _assertState(id, SynArcGovernor.ProposalState.Executed);
    }

    // ------------------------------------------------------------------- F03
    function test_F03_zeroBalanceAddressCanCreateProposal_documentsOpenIssue() public {
        assertEq(token.balanceOf(nobody), 0);
        assertEq(token.getVotes(nobody), 0);
        vm.expectEmit(true, true, false, false, address(gov));
        emit SynArcGovernor.ProposalCreated(1, nobody, "", "", "", 0, 0, 0, address(0), "");
        uint256 id = _propose(nobody, 0, address(0), "");
        assertEq(id, 1);
        _assertState(id, SynArcGovernor.ProposalState.Active);
    }

    // ------------------------------------------------------------------- F04
    function test_F04_cancelRevertsForQueuedAndSucceeded_documentsOpenIssue() public {
        uint256 id = _propose(deployer, 0, address(0), "");
        _vote(deployer, id, 1);
        _pastEnd();
        _assertState(id, SynArcGovernor.ProposalState.Queued);
        vm.prank(deployer);
        vm.expectRevert(bytes("Can only cancel defeated proposals"));
        gov.cancel(id);
        _skip(DELAY);
        _assertState(id, SynArcGovernor.ProposalState.Succeeded);
        vm.prank(deployer);
        vm.expectRevert(bytes("Can only cancel defeated proposals"));
        gov.cancel(id);
        vm.prank(owner);
        vm.expectRevert(bytes("Can only cancel defeated proposals"));
        gov.cancel(id);
    }

    // ------------------------------------------------------------------- F06
    function test_F06_largeWithdrawalSettersRevertForEveryCaller_documentsOpenIssue() public {
        address[6] memory callers = [deployer, owner, alice, address(treasury), address(this), address(token)];
        for (uint256 i = 0; i < callers.length; i++) {
            vm.prank(callers[i]);
            vm.expectRevert(bytes("Only governor can call"));
            gov.setLargeWithdrawalThreshold(1);
            vm.prank(callers[i]);
            vm.expectRevert(bytes("Only governor can call"));
            gov.setLargeWithdrawalVotingThreshold(80);
        }
        assertEq(gov.largeWithdrawalThreshold(), 50e6);
        assertEq(gov.largeWithdrawalVotingThreshold(), 66);
    }

    function test_F06_noExecutePathReachesSetters_documentsOpenIssue() public {
        // proposal that targets the governor itself: execute() never calls the target
        uint256 id = _propose(deployer, 0, address(gov), "");
        _vote(deployer, id, 1);
        _pastDelay();
        gov.execute(id);
        assertEq(gov.largeWithdrawalThreshold(), 50e6);
        assertEq(gov.largeWithdrawalVotingThreshold(), 66);
        // funded proposal targeting the governor only queues a USDC payout to it
        uint256 id2 = _propose(deployer, 60e6, address(gov), URI);
        _vote(deployer, id2, 1);
        _pastDelay();
        gov.execute(id2);
        assertEq(gov.largeWithdrawalThreshold(), 50e6);
        assertEq(treasury.getQueuedWithdrawals()[0].recipient, address(gov));
    }

    // ------------------------------------------------------------------- F07
    function test_F07_governorHasNoFunctionReachingGovernorOnlyTreasuryPaths_documentsOpenIssue() public {
        bytes[10] memory calls = [
            abi.encodeWithSignature("withdrawEURC(address,uint256)", payee, 1),
            abi.encodeWithSignature("setAuthorizedAgent(address,bool)", payee, true),
            abi.encodeWithSignature("setAuthorizedHumanReviewer(address,bool)", payee, true),
            abi.encodeWithSignature("setHumanReviewThreshold(uint256)", 1),
            abi.encodeWithSignature("setMinConfidenceScore(uint8)", 0),
            abi.encodeWithSignature("setPayeeChangeCooldown(uint256)", 0),
            abi.encodeWithSignature("setWithdrawalDelay(uint256)", 86400),
            abi.encodeWithSignature("registerOrder(uint256,uint256,address,uint256,bytes32,string)", 1, 1, payee, 1, bytes32(0), ""),
            abi.encodeWithSignature("overridePayeeChange(uint256,address)", 1, payee),
            abi.encodeWithSignature("cancelWithdrawal(uint256)", 1)
        ];
        for (uint256 i = 0; i < calls.length; i++) {
            (bool ok,) = address(gov).call(calls[i]);
            assertFalse(ok);
        }
        // and a passing funded proposal only ever moves USDC, never EURC
        uint256 id = _fundedPassing(100e6);
        gov.execute(id);
        assertEq(treasury.eurcBalance(), 500e6);
        assertEq(treasury.eurcReserved(), 0);
        assertEq(treasury.authorizedAgents(payee), false);
        assertEq(treasury.humanReviewThreshold(), 50e6);
    }

    function test_F07_tokenMintUnreachableFromGovernorAfterOwnershipTransfer_documentsOpenIssue() public {
        vm.prank(deployer);
        token.transferOwnership(address(gov));
        assertEq(token.owner(), address(gov));
        (bool ok,) = address(gov).call(abi.encodeWithSignature("mint(address,uint256)", alice, 1e18));
        assertFalse(ok);
        // a proposal targeting the token does not call it
        uint256 supply = token.totalSupply();
        uint256 id = _propose(deployer, 0, address(token), "");
        _vote(deployer, id, 1);
        _pastDelay();
        gov.execute(id);
        assertEq(token.totalSupply(), supply);
        // old owner can no longer mint either: minting is effectively dead
        vm.prank(deployer);
        vm.expectRevert();
        token.mint(alice, 1);
    }

    // ------------------------------------------------------------------- F41
    function test_F41_passedProposalStaysExecutableAfter365Days_documentsOpenIssue() public {
        uint256 id = _fundedPassing(100e6);
        _skip(365 days);
        _assertState(id, SynArcGovernor.ProposalState.Succeeded);
        gov.execute(id);
        _assertState(id, SynArcGovernor.ProposalState.Executed);
        assertEq(treasury.withdrawalCount(), 1);
    }

    // ------------------------------------------------------------------- F51
    function test_F51_sixArgProposeAcceptsFundedProposalWithDefaultUri_documentsOpenIssue() public {
        vm.prank(nobody);
        uint256 id = gov.propose("t", "d", "c", DUR, 100e6, payee);
        assertEq(gov.getProposalDeliverable(id), URI);
        (address target, uint256 impact, bytes32 h,,) = gov.getProposalExecutionData(id);
        assertEq(target, payee);
        assertEq(impact, 100e6);
        assertEq(h, keccak256(bytes(URI)));

        vm.prank(nobody);
        uint256 id2 = gov.propose("t", "d", "c", DUR, 0, address(0));
        assertEq(gov.getProposalDeliverable(id2), "");
    }

    // ------------------------------------------------------------------- F52
    function test_F52_governorAcceptsShortIpfsAndNonHexCctpAgentRejectsShortCid_documentsOpenIssue() public {
        SynArcAgent agent = new SynArcAgent(owner, makeAddr("executor"), "m");
        string memory shortCid = "ipfs://bafabcdefghij"; // 20 chars
        assertEq(bytes(shortCid).length, 20);
        assertTrue(gov.isValidAttestationURI(shortCid));
        assertFalse(agent.isValidAttestationURI(shortCid));

        bytes memory nonHex = new bytes(64);
        for (uint256 i = 0; i < 64; i++) {
            nonHex[i] = "z";
        }
        string memory cctp = string(abi.encodePacked("cctp:0x", nonHex));
        assertEq(bytes(cctp).length, 71);
        assertTrue(gov.isValidAttestationURI(cctp));

        // and the short CID is accepted end-to-end by propose()
        uint256 id = _propose(alice, 10e6, payee, shortCid);
        assertEq(gov.getProposalDeliverable(id), shortCid);
    }

    function test_F52_governorUriValidatorBaselineCases() public view {
        assertTrue(gov.isValidAttestationURI(URI));
        assertTrue(gov.isValidAttestationURI("https://example.org/a"));
        assertFalse(gov.isValidAttestationURI("ipfs://Qmshort"));
        assertFalse(gov.isValidAttestationURI("ftp://example.org/abcdef"));
        assertFalse(gov.isValidAttestationURI("tiny"));
    }
}
