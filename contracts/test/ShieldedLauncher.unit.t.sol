// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/token/ERC20/ERC20.sol";

import {ShieldedLauncher, ShieldedConfig} from "src/ShieldedLauncher.sol";
import {ShieldedLauncherFactory} from "src/ShieldedLauncherFactory.sol";
import {IPortalTypes} from "src/flap/IPortal.sol";
import {Distribution} from "src/flap/Distribution.sol";
import {IStrategy} from "src/flap/IStrategy.sol";
import {LauncherDataSchema} from "src/flap/IVaultSchemas.sol";

contract MockToken is ERC20 {
    constructor(string memory n, string memory s, uint256 supply, address to) ERC20(n, s) {
        _mint(to, supply);
    }
}

contract MockPortal {
    uint256 public constant SALT_LOCK_FEE = 0.005 ether;
    mapping(bytes32 => address) public saltLocker;
    mapping(address => address) public launcherFactoryOf;

    function lockSalt(bytes32 salt, uint8) external payable {
        require(msg.value == SALT_LOCK_FEE, "bad fee");
        require(saltLocker[salt] == address(0), "locked");
        saltLocker[salt] = msg.sender;
    }

    function newLauncher(address factory, bytes calldata data) external payable returns (address launcher) {
        launcher = ShieldedLauncherFactory(factory).newLauncher{value: msg.value}(msg.sender, data);
        launcherFactoryOf[launcher] = factory;
    }

    function launchTaxTokenV2(
        IPortalTypes.CreateTaxTokenParams calldata p,
        Distribution calldata dist,
        IPortalTypes.CreatorBuyParams calldata
    ) external payable returns (address token, address pool) {
        require(saltLocker[p.salt] == msg.sender, "not locker");
        require(msg.value == p.poolQuote, "bad quote");
        MockToken t = new MockToken(p.name, p.symbol, p.totalSupply, address(this));
        token = address(t);
        pool = address(uint160(uint256(keccak256(abi.encode(token, p.salt)))));
        t.approve(dist.strategy, dist.amount);
        IStrategy(dist.strategy).initializeDistribution(token, dist.amount, dist.configData, bytes32(0));
        require(t.allowance(address(this), dist.strategy) == 0, "did not pull");
    }
}

contract ShieldedLauncherUnitTest is Test {
    MockPortal internal portal;
    ShieldedLauncherFactory internal factory;

    address internal guardian = makeAddr("guardian");
    address internal creator = makeAddr("creator");
    address internal aliceFunding = makeAddr("aliceFunding");
    address internal bobFunding = makeAddr("bobFunding");
    address internal charlieFunding = makeAddr("charlieFunding");
    address internal aliceFresh = makeAddr("aliceFresh");
    address internal bobFresh = makeAddr("bobFresh");
    address internal attacker = makeAddr("attacker");

    uint256 internal constant DENOM = 0.05 ether;

    function setUp() public {
        portal = new MockPortal();
        factory = new ShieldedLauncherFactory(address(portal), guardian);

        vm.deal(creator, 10 ether);
        vm.deal(aliceFunding, 10 ether);
        vm.deal(bobFunding, 10 ether);
        vm.deal(charlieFunding, 10 ether);
        vm.deal(attacker, 10 ether);
    }

    function _createLauncher(bytes32 salt, uint256 minC, uint256 maxC, uint256 dur)
        internal
        returns (ShieldedLauncher)
    {
        ShieldedConfig memory cfg = ShieldedConfig({
            name: "Shielded Token",
            symbol: "SHLD",
            meta: "bafkreig4y5nwb4izyilbbmiydumvkld446d4k7j4ohg3x3q2lfel3fo4yq",
            salt: salt,
            denomination: DENOM,
            minCommits: minC,
            maxCommits: maxC,
            saleDuration: dur
        });
        vm.prank(creator);
        address l = portal.newLauncher{value: portal.SALT_LOCK_FEE()}(address(factory), abi.encode(cfg));
        return ShieldedLauncher(payable(l));
    }

    function test_factoryMetadataAndResolver() public {
        assertEq(factory.factorySpecVersion(), "lf-v1");
        LauncherDataSchema memory schema = factory.launcherDataSchema();
        assertFalse(schema.isArray);
        assertEq(schema.fields.length, 8);

        ShieldedLauncher l = _createLauncher(keccak256("s1"), 2, 4, 1 days);
        assertTrue(factory.isLauncher(address(l)));
        assertEq(factory.launcherCount(), 1);
        assertEq(factory.launcherAt(0), address(l));
        assertEq(factory.latestLauncher(), address(l));
        assertEq(factory.resolveLauncher(address(l)), address(l));
        assertEq(factory.resolveLauncher(attacker), address(0));
        assertTrue(bytes(l.description()).length > 20);
    }

    function test_happyPath_hardcapLaunchAndShieldedClaim() public {
        ShieldedLauncher l = _createLauncher(keccak256("s2"), 2, 2, 1 days);
        assertEq(l.phase(), l.PHASE_COMMITTING());

        bytes32 sAlice = keccak256("alice-secret-1");
        bytes32 sBob = keccak256("bob-secret-2");
        bytes32 cAlice = l.computeCommitment(sAlice, aliceFresh);
        bytes32 cBob = l.computeCommitment(sBob, bobFresh);

        vm.prank(aliceFunding);
        l.commit{value: DENOM}(cAlice);
        assertEq(l.commitCount(), 1);
        assertEq(l.phase(), l.PHASE_COMMITTING());

        vm.prank(bobFunding);
        l.commit{value: DENOM}(cBob);
        assertEq(l.commitCount(), 2);
        assertEq(l.phase(), l.PHASE_READY_TO_LAUNCH());
        assertTrue(l.canLaunch());

        // Anyone (even an unrelated caller) can trigger zero-arg launch()
        vm.prank(attacker);
        l.launch();
        assertTrue(l.launched());
        assertEq(l.phase(), l.PHASE_LIVE_CLAIMABLE());
        assertEq(l.tokensPerCommit(), l.DISTRIBUTED_TOKEN() / 2);

        // Fresh unrelated wallets claim with secret + recipient
        vm.prank(aliceFresh);
        l.claim(sAlice, aliceFresh);
        assertEq(ERC20(l.token()).balanceOf(aliceFresh), 250_000 ether);
        assertTrue(l.nullifiers(l.computeNullifier(sAlice)));

        vm.prank(bobFresh);
        l.claim(sBob, bobFresh);
        assertEq(ERC20(l.token()).balanceOf(bobFresh), 250_000 ether);
        assertEq(l.claimedCount(), 2);
    }

    function test_softcapLaunchAfterDeadline() public {
        ShieldedLauncher l = _createLauncher(keccak256("s3"), 2, 5, 1 days);

        bytes32 s1 = keccak256("s-soft-1");
        bytes32 s2 = keccak256("s-soft-2");
        vm.prank(aliceFunding);
        l.commit{value: DENOM}(l.computeCommitment(s1, aliceFresh));
        vm.prank(bobFunding);
        l.commit{value: DENOM}(l.computeCommitment(s2, bobFresh));

        // Before deadline with < maxCommits, launch reverts
        vm.expectRevert(ShieldedLauncher.LaunchNotReady.selector);
        l.launch();

        // After deadline with >= minCommits, launch succeeds
        vm.warp(block.timestamp + 1 days);
        assertEq(l.phase(), l.PHASE_READY_TO_LAUNCH());
        l.launch();
        assertTrue(l.launched());
        assertEq(l.tokensPerCommit(), 250_000 ether);
    }

    function test_securityReverts_frontRunDoubleClaimAndInvalidInputs() public {
        ShieldedLauncher l = _createLauncher(keccak256("s4"), 1, 2, 1 days);

        bytes32 sAlice = keccak256("alice-secret-sec");
        bytes32 cAlice = l.computeCommitment(sAlice, aliceFresh);

        // Wrong denomination
        vm.prank(aliceFunding);
        vm.expectRevert(ShieldedLauncher.WrongDenomination.selector);
        l.commit{value: DENOM - 1}(cAlice);

        // Zero commitment
        vm.prank(aliceFunding);
        vm.expectRevert(ShieldedLauncher.InvalidCommitment.selector);
        l.commit{value: DENOM}(bytes32(0));

        // Valid commit
        vm.prank(aliceFunding);
        l.commit{value: DENOM}(cAlice);

        // Duplicate commitment
        vm.prank(bobFunding);
        vm.expectRevert(ShieldedLauncher.CommitmentAlreadyExists.selector);
        l.commit{value: DENOM}(cAlice);

        // Premature claim before launch
        vm.prank(aliceFresh);
        vm.expectRevert(ShieldedLauncher.DistributionNotInitialized.selector);
        l.claim(sAlice, aliceFresh);

        // Premature refund before deadline
        vm.prank(aliceFunding);
        vm.expectRevert(ShieldedLauncher.RefundUnavailable.selector);
        l.refund(cAlice);

        // Second commit -> hardcap -> launch
        bytes32 sBob = keccak256("bob-secret-sec");
        vm.prank(bobFunding);
        l.commit{value: DENOM}(l.computeCommitment(sBob, bobFresh));
        l.launch();

        // Front-run attempt: attacker observes sAlice in mempool and substitutes attacker as recipient
        vm.prank(attacker);
        vm.expectRevert(ShieldedLauncher.InvalidProof.selector);
        l.claim(sAlice, attacker);

        // Wrong secret
        vm.prank(aliceFresh);
        vm.expectRevert(ShieldedLauncher.InvalidProof.selector);
        l.claim(keccak256("wrong"), aliceFresh);

        // Valid claim
        vm.prank(aliceFresh);
        l.claim(sAlice, aliceFresh);

        // Double-claim attempt (nullifier spent)
        vm.prank(aliceFresh);
        vm.expectRevert(ShieldedLauncher.AlreadyClaimed.selector);
        l.claim(sAlice, aliceFresh);
    }

    function test_failedSaleRefundPath() public {
        ShieldedLauncher l = _createLauncher(keccak256("s5"), 3, 5, 1 days);
        bytes32 sAlice = keccak256("alice-refund");
        bytes32 cAlice = l.computeCommitment(sAlice, aliceFresh);

        vm.prank(aliceFunding);
        l.commit{value: DENOM}(cAlice);

        // Deadline passes with 1 < 3 commits
        vm.warp(block.timestamp + 1 days);
        assertEq(l.phase(), l.PHASE_REFUNDABLE());
        assertTrue(l.canRefund());

        // Non-committer cannot refund
        vm.prank(attacker);
        vm.expectRevert(ShieldedLauncher.NotCommitter.selector);
        l.refund(cAlice);

        // Original committer refunds exact denomination
        uint256 beforeBal = aliceFunding.balance;
        vm.prank(aliceFunding);
        l.refund(cAlice);
        assertEq(aliceFunding.balance, beforeBal + DENOM);
        assertTrue(l.refunded(cAlice));

        // Double refund reverts
        vm.prank(aliceFunding);
        vm.expectRevert(ShieldedLauncher.AlreadyRefunded.selector);
        l.refund(cAlice);
    }

    function test_guardianBeaconUpgrade() public {
        ShieldedLauncher l = _createLauncher(keccak256("s6"), 1, 2, 1 days);
        ShieldedLauncher newImpl = new ShieldedLauncher();

        vm.prank(attacker);
        vm.expectRevert();
        factory.upgradeVaultImplementation(address(newImpl));

        vm.prank(guardian);
        factory.upgradeVaultImplementation(address(newImpl));
        assertEq(factory.beaconImplementation(), address(newImpl));
        // Existing proxy keeps its state
        assertEq(l.denomination(), DENOM);
    }
}
