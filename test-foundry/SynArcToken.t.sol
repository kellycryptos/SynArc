// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {SynArcToken} from "../contracts/SynArcToken.sol";

contract SynArcTokenTest is Test {
    SynArcToken internal token;
    address internal deployer = makeAddr("deployer");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    uint256 internal constant INITIAL = 15_000_000 * 1e18;

    function setUp() public {
        vm.prank(deployer);
        token = new SynArcToken();
    }

    function _nextBlock() internal {
        vm.roll(vm.getBlockNumber() + 1);
    }

    // ---------------------------------------------------------------- baseline
    function test_F00_ownerIsDeployerAndMetadata() public view {
        assertEq(token.owner(), deployer);
        assertEq(token.symbol(), "sARC");
        assertEq(token.decimals(), 18);
    }

    function test_F00_mintOnlyOwner() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        token.mint(alice, 1);

        vm.prank(deployer);
        token.mint(alice, 5e18);
        assertEq(token.balanceOf(alice), 5e18);
        assertEq(token.totalSupply(), INITIAL + 5e18);
    }

    function test_F00_transferAndDelegateGivesPastVotes() public {
        vm.prank(deployer);
        token.transfer(alice, 100e18);
        vm.prank(alice);
        token.delegate(alice);
        uint256 checkpointBlock = vm.getBlockNumber();
        _nextBlock();
        assertEq(token.getVotes(alice), 100e18);
        assertEq(token.getPastVotes(alice, checkpointBlock), 100e18);
        // undelegated deployer has no voting power
        assertEq(token.getVotes(deployer), 0);
    }

    function test_F00_clockIsBlockNumber() public view {
        assertEq(uint256(token.clock()), vm.getBlockNumber());
    }

    // ------------------------------------------------------------------- F27
    function test_F27_deployerHoldsInitialSupply_documentsOpenIssue() public view {
        assertEq(token.balanceOf(deployer), INITIAL);
        assertEq(token.totalSupply(), INITIAL);
        assertEq(INITIAL, 15_000_000e18);
    }

    function test_F27_ownerCanMintUnlimitedToSelfAndGainVotes_documentsOpenIssue() public {
        uint256 huge = type(uint128).max;
        vm.startPrank(deployer);
        token.mint(deployer, huge);
        token.delegate(deployer);
        vm.stopPrank();
        _nextBlock();
        assertEq(token.balanceOf(deployer), INITIAL + huge);
        assertEq(token.getVotes(deployer), INITIAL + huge);
        // no cap: minting again is still fine
        vm.prank(deployer);
        token.mint(deployer, huge);
        assertEq(token.totalSupply(), INITIAL + 2 * huge);
    }

    function test_F27_fuzz_ownerMintAnyAmount_documentsOpenIssue(uint96 amount) public {
        vm.prank(deployer);
        token.mint(deployer, amount);
        assertEq(token.totalSupply(), INITIAL + uint256(amount));
    }

    // ------------------------------------------------------------------- F28
    function test_F28_transferOwnershipImmediateNoAcceptance_documentsOpenIssue() public {
        vm.prank(deployer);
        token.transferOwnership(alice);
        // takes effect right away, no acceptOwnership step, no pending owner
        assertEq(token.owner(), alice);
        vm.prank(alice);
        token.mint(bob, 1);
        assertEq(token.balanceOf(bob), 1);
        // old owner lost control at once
        vm.prank(deployer);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, deployer));
        token.mint(bob, 1);
    }

    function test_F28_transferOwnershipToUnrelatedAddressIrreversible_documentsOpenIssue() public {
        // a typo'd / dead address takes ownership instantly and the mint power is lost for good
        address dead = address(0xdead);
        vm.prank(deployer);
        token.transferOwnership(dead);
        assertEq(token.owner(), dead);
        vm.prank(deployer);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, deployer));
        token.transferOwnership(deployer);
    }
}
