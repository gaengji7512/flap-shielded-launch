// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Vm} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/token/ERC20/IERC20.sol";

import {ShieldedLauncher, ShieldedConfig} from "src/ShieldedLauncher.sol";
import {ShieldedLauncherFactory} from "src/ShieldedLauncherFactory.sol";
import {ForkBase} from "test/ForkBase.sol";
import {ForkAddresses} from "test/ForkAddresses.sol";

/// @notice Live BNB Chain Testnet (chainId 97) fork tests against Flap's real Pool Launch Portal.
contract ShieldedLauncherBSCTestForkTest is ForkBase {
    address internal aliceFresh = makeAddr("aliceFresh");
    address internal bobFresh = makeAddr("bobFresh");
    address internal charlieFresh = makeAddr("charlieFresh");
    address internal attacker = makeAddr("attacker");

    function _addrs() internal pure override returns (ForkAddresses.Addrs memory) {
        return ForkAddresses.bscTest();
    }

    function _cfg(bytes32 seed, uint256 denom, uint256 minC, uint256 maxC, uint256 dur)
        internal
        returns (ShieldedConfig memory c)
    {
        c.name = "Shielded Privacy Launch";
        c.symbol = "SHLD";
        c.meta = "bafkreig4y5nwb4izyilbbmiydumvkld446d4k7j4ohg3x3q2lfel3fo4yq";
        c.salt = _mineSalt(seed);
        c.denomination = denom;
        c.minCommits = minC;
        c.maxCommits = maxC;
        c.saleDuration = dur;
    }

    function test_01_fork_fullHappyPath_permissionlessOnTestnet() public {
        // Testnet Portal is open (unpaused); undo ForkBase's artificial pause to mirror live BSC Testnet.
        _unpause();

        ShieldedLauncherFactory factory = new ShieldedLauncherFactory(portalAddr, guardian);
        // 5 ether x 2 = 10 ether total raise (meets graduation floor on BSC Testnet)
        ShieldedConfig memory c = _cfg("shielded-happy", 5 ether, 2, 2, 1 days);

        vm.recordLogs();
        address launcherAddr = _newLauncher(address(factory), abi.encode(c));
        Vm.Log[] memory creationLogs = vm.getRecordedLogs();
        ShieldedLauncher launcher = ShieldedLauncher(payable(launcherAddr));

        assertEq(portal.getLauncher(launcherAddr).launcherFactory, address(factory));
        assertEq(factory.resolveLauncher(launcherAddr), launcherAddr);
        _assertLauncherDescription(launcherAddr, c.name, c.symbol, c.denomination * c.maxCommits, creationLogs);

        bytes32 secretAlice = keccak256("fork-alice-secret");
        bytes32 secretBob = keccak256("fork-bob-secret");
        bytes32 commitAlice = launcher.computeCommitment(secretAlice, aliceFresh);
        bytes32 commitBob = launcher.computeCommitment(secretBob, bobFresh);

        // Funding wallets commit uniform 5 tBNB
        vm.prank(alice);
        launcher.commit{value: 5 ether}(commitAlice);
        vm.prank(bob);
        launcher.commit{value: 5 ether}(commitBob);

        assertTrue(launcher.canLaunch());

        // Zero-arg launch() seeds real DEX pool & burns LP via Flap Pool Launch Portal
        vm.recordLogs();
        launcher.launch();
        Vm.Log[] memory launchLogs = vm.getRecordedLogs();

        assertTrue(launcher.launched());
        address token = launcher.token();
        address pool = launcher.pool();
        assertTrue(token.code.length > 0, "real token deployed");
        assertTrue(pool.code.length > 0, "real DEX pool created");
        assertEq(uint16(uint160(token)), 0x7777, "vanity 7777 suffix");
        assertEq(_launchedCreator(launchLogs, token), creator, "creator extension preserved");

        // Fresh unrelated wallets claim exact 50% / 2 = 250,000 tokens each
        vm.prank(aliceFresh);
        launcher.claim(secretAlice, aliceFresh);
        assertEq(IERC20(token).balanceOf(aliceFresh), 250_000 ether);

        vm.prank(bobFresh);
        launcher.claim(secretBob, bobFresh);
        assertEq(IERC20(token).balanceOf(bobFresh), 250_000 ether);

        // Live DEX trading & tax dispatch works on the real seeded pool
        _generateTaxAndDispatch(token);
    }

    function test_02_fork_securityReverts() public {
        _unpause();

        ShieldedLauncherFactory factory = new ShieldedLauncherFactory(portalAddr, guardian);
        ShieldedConfig memory c = _cfg("shielded-sec", 5 ether, 2, 2, 1 days);
        ShieldedLauncher launcher = ShieldedLauncher(payable(_newLauncher(address(factory), abi.encode(c))));

        bytes32 sAlice = keccak256("fork-sec-alice");
        bytes32 cAlice = launcher.computeCommitment(sAlice, aliceFresh);

        // Wrong msg.value
        vm.prank(alice);
        vm.expectRevert(ShieldedLauncher.WrongDenomination.selector);
        launcher.commit{value: 4 ether}(cAlice);

        vm.prank(alice);
        launcher.commit{value: 5 ether}(cAlice);

        // Duplicate commitment
        vm.prank(bob);
        vm.expectRevert(ShieldedLauncher.CommitmentAlreadyExists.selector);
        launcher.commit{value: 5 ether}(cAlice);

        // Premature claim
        vm.prank(aliceFresh);
        vm.expectRevert(ShieldedLauncher.DistributionNotInitialized.selector);
        launcher.claim(sAlice, aliceFresh);

        // Premature refund
        vm.prank(alice);
        vm.expectRevert(ShieldedLauncher.RefundUnavailable.selector);
        launcher.refund(cAlice);

        // Second commit + launch
        bytes32 sBob = keccak256("fork-sec-bob");
        vm.prank(bob);
        launcher.commit{value: 5 ether}(launcher.computeCommitment(sBob, bobFresh));
        launcher.launch();

        // Front-run attempt: attacker steals sAlice from mempool and passes attacker as recipient
        vm.prank(attacker);
        vm.expectRevert(ShieldedLauncher.InvalidProof.selector);
        launcher.claim(sAlice, attacker);

        // Valid claim
        vm.prank(aliceFresh);
        launcher.claim(sAlice, aliceFresh);

        // Double claim reverts (nullifier already spent)
        vm.prank(aliceFresh);
        vm.expectRevert(ShieldedLauncher.AlreadyClaimed.selector);
        launcher.claim(sAlice, aliceFresh);
    }

    function test_03_fork_failedSaleRefund() public {
        _unpause();

        ShieldedLauncherFactory factory = new ShieldedLauncherFactory(portalAddr, guardian);
        ShieldedConfig memory c = _cfg("shielded-refund", 5 ether, 2, 4, 1 days);
        ShieldedLauncher launcher = ShieldedLauncher(payable(_newLauncher(address(factory), abi.encode(c))));

        bytes32 sAlice = keccak256("fork-refund-alice");
        bytes32 cAlice = launcher.computeCommitment(sAlice, aliceFresh);

        uint256 balBefore = alice.balance;
        vm.prank(alice);
        launcher.commit{value: 5 ether}(cAlice);
        assertEq(alice.balance, balBefore - 5 ether);

        vm.warp(block.timestamp + 1 days + 1);
        assertTrue(launcher.canRefund());

        vm.prank(alice);
        launcher.refund(cAlice);
        assertEq(alice.balance, balBefore);
    }
}
