// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPortalTypes, IPortal} from "src/flap/IPortal.sol";
import {Initializable} from "@openzeppelin-contracts-upgradeable/proxy/utils/Initializable.sol";
import {LauncherBase} from "src/flap/LauncherBase.sol";
import {Distribution, DistributionTarget} from "src/flap/Distribution.sol";
import {IStrategy} from "src/flap/IStrategy.sol";
import {LaunchExtensionHelper} from "src/flap/LaunchExtensionHelper.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {LauncherDescription} from "src/flap/LauncherHelper.sol";

// Display copy for `description()`. Chinese constants must be `unicode` literals.
string constant SHIELDED_TITLE_ZH = unicode"隐私固定面额预售";
string constant SHIELDED_TITLE_EN = "Shielded Fixed-Denomination Launch";
string constant SHIELDED_SUMMARY_ZH =
    unicode"所有参与者以固定面额 BNB 提交哈希承诺，不暴露领取地址。达到目标后一键注入 DEX 流动性并销毁 LP，随后可在全新钱包中凭秘密值与防双花 Nullifier 领取 50% 预售代币。";
string constant SHIELDED_SUMMARY_EN =
    "Participants commit fixed-denomination BNB with a domain-separated hash hiding their recipient wallet. Once the target is met, 100% of raised BNB and 50% of supply seed the DEX pool (LP burned), and fresh wallets claim the remaining 50% using secret + nullifier.";

/// @notice Payload passed to `Portal.newLauncher(factory, abi.encode(ShieldedConfig))`.
struct ShieldedConfig {
    string name;
    string symbol;
    string meta;
    bytes32 salt;
    uint256 denomination;
    uint256 minCommits;
    uint256 maxCommits;
    uint256 saleDuration;
}

/// @title ShieldedLauncher
/// @notice Privacy-preserving fixed-denomination Pool Launch presale on Flap.
///
///         Privacy & Security Model:
///           1. Every participant deposits the exact same fixed `denomination` of BNB along with a
///              domain-separated commitment:
///                `commitment = keccak256(abi.encode(block.chainid, address(this), secret, recipient))`
///              Uniform denominations prevent amount-based correlation between commits and claims.
///           2. Binding `recipient` inside the commitment prevents mempool front-running during `claim()`:
///              an observer who sees `secret` cannot redirect tokens to their own address.
///           3. Double-claiming is prevented by a domain-separated nullifier:
///                `nullifier = keccak256(abi.encode(block.chainid, address(this), secret))`
///              Claiming never reads `committerOf`, so the fresh `recipient` wallet has no on-chain
///              link to the funding wallet unless `secret` is revealed off-chain.
///           4. Once `maxCommits` is reached (or `saleDeadline` passes with `commitCount >= minCommits`),
///              anyone can call zero-arg `launch()` to deploy the Flap Tax Token, seed the DEX pool with
///              all raised BNB + 50% of supply, burn the LP, and hold the remaining 50% for shielded claims.
///           5. If `saleDeadline` passes with `commitCount < minCommits`, original committers can call
///              `refund(commitment)` to recover their exact `denomination`.
contract ShieldedLauncher is LauncherBase, Initializable, IStrategy {
    using SafeTransferLib for address;

    /// @notice Total token supply minted by Flap Pool Launch Portal: 1,000,000 tokens.
    uint256 public constant TOTAL_SUPPLY = 1_000_000 ether;
    /// @notice Pool liquidity allocation: 50% of total supply.
    uint256 public constant POOL_TOKEN = TOTAL_SUPPLY / 2;
    /// @notice Presale allocation reserved for shielded claims: 50% of total supply.
    uint256 public constant DISTRIBUTED_TOKEN = TOTAL_SUPPLY - POOL_TOKEN;

    /// @notice Lifecycle phases returned by `phase()`.
    uint8 public constant PHASE_COMMITTING = 0;
    uint8 public constant PHASE_READY_TO_LAUNCH = 1;
    uint8 public constant PHASE_LIVE_CLAIMABLE = 2;
    uint8 public constant PHASE_REFUNDABLE = 3;

    address public hub;
    address public creator;
    bytes32 public launchSalt;

    uint256 public denomination;
    uint256 public minCommits;
    uint256 public maxCommits;
    uint256 public saleDeadline;

    string public name;
    string public symbol;
    string public meta;

    uint256 public commitCount;
    uint256 public raised;

    mapping(bytes32 commitment => bool exists) public commitments;
    /// @dev Stored solely to enable failed-sale refunds; never read on successful launch/claim.
    mapping(bytes32 commitment => address committer) public committerOf;
    mapping(bytes32 commitment => bool isRefunded) public refunded;

    bool public launched;
    bool internal launching;
    bool internal distributionInitialized;

    address public token;
    address public pool;
    uint256 public tokensPerCommit;
    uint256 public claimedCount;
    mapping(bytes32 nullifier => bool spent) public nullifiers;

    event ShieldedCommitted(bytes32 indexed commitment, uint256 indexed commitIndex, uint256 denomination);
    event Launched(
        address indexed token,
        address indexed pool,
        uint256 poolQuote,
        uint256 poolToken,
        uint256 finalCommits,
        uint256 tokensPerCommit
    );
    event ShieldedClaimed(bytes32 indexed nullifier, address indexed recipient, uint256 amount);
    event Refunded(bytes32 indexed commitment, address indexed to, uint256 amount);

    error InvalidConfig();
    error SaleClosed();
    error WrongDenomination();
    error InvalidCommitment();
    error CommitmentAlreadyExists();
    error CapReached();
    error LaunchInProgress();
    error AlreadyLaunched();
    error LaunchNotReady();
    error UnauthorizedDistribution();
    error DistributionNotInitialized();
    error InvalidRecipient();
    error InvalidProof();
    error AlreadyClaimed();
    error RefundUnavailable();
    error NotCommitter();
    error AlreadyRefunded();
    error EthTransferFailed();

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /// @notice Called once by ShieldedLauncherFactory immediately after deploying the beacon proxy.
    function initialize(address hub_, address creator_, ShieldedConfig calldata c) external payable initializer {
        if (hub_ == address(0) || creator_ == address(0)) revert InvalidConfig();
        if (
            c.salt == bytes32(0) || c.denomination == 0 || c.minCommits == 0 || c.maxCommits < c.minCommits
                || c.saleDuration == 0
        ) revert InvalidConfig();

        hub = hub_;
        creator = creator_;
        launchSalt = c.salt;
        denomination = c.denomination;
        minCommits = c.minCommits;
        maxCommits = c.maxCommits;
        saleDeadline = block.timestamp + c.saleDuration;
        name = c.name;
        symbol = c.symbol;
        meta = c.meta;

        uint256 fee = IPortal(hub_).SALT_LOCK_FEE();
        if (msg.value != fee) revert InvalidConfig();
        IPortal(hub_).lockSalt{value: fee}(c.salt, uint8(IPortalTypes.LaunchKind.DIRECT_V2_POOL_TAX));
    }

    /// @inheritdoc LauncherBase
    function _getHub() internal view override returns (address) {
        return hub;
    }

    /// @inheritdoc LauncherBase
    function _description() internal view override returns (LauncherDescription memory d) {
        d.name = name;
        d.symbol = symbol;
        d.quoteToken = address(0);
        d.targetRaise = denomination * maxCommits;
        d.poolTokenRatio = (POOL_TOKEN * 1e18) / TOTAL_SUPPLY;
        d.titleZh = SHIELDED_TITLE_ZH;
        d.titleEn = SHIELDED_TITLE_EN;
        d.summaryZh = SHIELDED_SUMMARY_ZH;
        d.summaryEn = SHIELDED_SUMMARY_EN;
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Pure / View helpers (Privacy + UI)
    // ─────────────────────────────────────────────────────────────────────────

    /// @notice Domain-separated, front-run-proof commitment hash.
    function computeCommitment(bytes32 secret, address recipient) public view returns (bytes32) {
        return keccak256(abi.encode(block.chainid, address(this), secret, recipient));
    }

    /// @notice Domain-separated nullifier hash to prevent double-claims.
    function computeNullifier(bytes32 secret) public view returns (bytes32) {
        return keccak256(abi.encode(block.chainid, address(this), secret));
    }

    /// @notice Hardcap raise in wei (`denomination * maxCommits`).
    function targetRaise() external view returns (uint256) {
        return denomination * maxCommits;
    }

    /// @notice Softcap raise in wei (`denomination * minCommits`).
    function minRaise() external view returns (uint256) {
        return denomination * minCommits;
    }

    /// @notice True when `launch()` can currently succeed.
    function canLaunch() public view returns (bool) {
        if (launched || launching) return false;
        if (commitCount == maxCommits) return true;
        if (block.timestamp >= saleDeadline && commitCount >= minCommits) return true;
        return false;
    }

    /// @notice True when the presale expired below `minCommits` and refunds are open.
    function canRefund() public view returns (bool) {
        return !launched && block.timestamp >= saleDeadline && commitCount < minCommits;
    }

    /// @notice Current lifecycle phase: 0=Committing, 1=ReadyToLaunch, 2=LiveAndClaimable, 3=Refundable.
    function phase() external view returns (uint8) {
        if (launched) return PHASE_LIVE_CLAIMABLE;
        if (canLaunch()) return PHASE_READY_TO_LAUNCH;
        if (canRefund()) return PHASE_REFUNDABLE;
        return PHASE_COMMITTING;
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Core Presale Flow: Commit -> Launch -> Shielded Claim / Refund
    // ─────────────────────────────────────────────────────────────────────────

    /// @notice Deposit exact `denomination` BNB and register a shielded commitment.
    function commit(bytes32 commitment) external payable {
        if (launching) revert LaunchInProgress();
        if (launched) revert AlreadyLaunched();
        if (block.timestamp >= saleDeadline) revert SaleClosed();
        if (commitCount >= maxCommits) revert CapReached();
        if (msg.value != denomination) revert WrongDenomination();
        if (commitment == bytes32(0)) revert InvalidCommitment();
        if (commitments[commitment]) revert CommitmentAlreadyExists();

        commitments[commitment] = true;
        committerOf[commitment] = msg.sender;
        commitCount += 1;
        raised += denomination;

        emit ShieldedCommitted(commitment, commitCount, denomination);
    }

    /// @notice Zero-arg launch trigger (compatible with both Mini App v2 and `launcher-detail/v1`).
    ///         Seeds the DEX pool via Flap Pool Launch Portal, burns LP, and reserves 50% supply for claims.
    function launch() external {
        if (launching) revert LaunchInProgress();
        if (launched) revert AlreadyLaunched();
        if (!canLaunch()) revert LaunchNotReady();

        uint256 poolQuote = raised;
        IPortalTypes.CreateTaxTokenParams memory p = _buildParams(poolQuote);
        Distribution memory dist = Distribution({
            target: DistributionTarget.EXPLICIT,
            strategy: address(this),
            amount: uint128(DISTRIBUTED_TOKEN),
            configData: ""
        });
        IPortalTypes.CreatorBuyParams memory creatorBuy;

        launching = true;
        (address token_, address pool_) = IPortal(hub).launchTaxTokenV2{value: poolQuote}(p, dist, creatorBuy);
        launching = false;

        launched = true;
        token = token_;
        pool = pool_;
        tokensPerCommit = DISTRIBUTED_TOKEN / commitCount;

        emit Launched(token_, pool_, poolQuote, POOL_TOKEN, commitCount, tokensPerCommit);
    }

    /// @inheritdoc IStrategy
    function initializeDistribution(address token_, uint256 amount, bytes calldata, bytes32) external override onlyHub {
        if (!launching || distributionInitialized) revert UnauthorizedDistribution();
        if (token_ == address(0) || amount != DISTRIBUTED_TOKEN) revert InvalidConfig();

        distributionInitialized = true;
        token = token_;

        token_.safeTransferFrom(msg.sender, address(this), amount);
        emit FlapDistributionInitialized(token_, amount);
    }

    /// @notice Claim presale tokens to `recipient` (typically a fresh wallet) by revealing `secret`.
    ///         Front-run-proof because `recipient` is bound inside `commitment`.
    function claim(bytes32 secret, address recipient) external {
        if (!launched || !distributionInitialized) revert DistributionNotInitialized();
        if (recipient == address(0)) revert InvalidRecipient();

        bytes32 commitment = computeCommitment(secret, recipient);
        if (!commitments[commitment]) revert InvalidProof();

        bytes32 nullifier = computeNullifier(secret);
        if (nullifiers[nullifier]) revert AlreadyClaimed();

        nullifiers[nullifier] = true;
        claimedCount += 1;

        token.safeTransfer(recipient, tokensPerCommit);
        emit ShieldedClaimed(nullifier, recipient, tokensPerCommit);
    }

    /// @notice Recover exact `denomination` BNB if `saleDeadline` passed without reaching `minCommits`.
    function refund(bytes32 commitment) external {
        if (!canRefund()) revert RefundUnavailable();
        if (!commitments[commitment]) revert InvalidCommitment();
        if (refunded[commitment]) revert AlreadyRefunded();
        if (committerOf[commitment] != msg.sender) revert NotCommitter();

        refunded[commitment] = true;
        raised -= denomination;

        (bool ok,) = msg.sender.call{value: denomination}("");
        if (!ok) revert EthTransferFailed();
        emit Refunded(commitment, msg.sender, denomination);
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Flap Pool Launch Parameters
    // ─────────────────────────────────────────────────────────────────────────

    function _buildParams(uint256 poolQuote) private view returns (IPortalTypes.CreateTaxTokenParams memory p) {
        p.name = name;
        p.symbol = symbol;
        p.meta = meta;
        p.totalSupply = TOTAL_SUPPLY;
        p.salt = launchSalt;
        p.quoteToken = address(0); // native BNB
        p.dexId = 0;
        p.poolQuote = poolQuote;
        p.poolToken = POOL_TOKEN;
        p.buyTaxRate = 300;
        p.sellTaxRate = 500;
        p.taxDuration = 30 days;
        p.antiFarmerDuration = 1 days;
        p.feeConfigs = _feeConfigs();
        p.antiSniperMode = 0;
        p.exemptWindow = 0;
        p.exemptAddrs = new address[](0);
        p.creatorBuyQuote = 0;
        (p.extensionID, p.extensionData) = LaunchExtensionHelper.encodeCreator(creator);
        p.commissionReceiver = address(0);
    }

    function _feeConfigs() private pure returns (IPortalTypes.FeeConfig[] memory fees) {
        fees = new IPortalTypes.FeeConfig[](3);
        fees[0] = IPortalTypes.FeeConfig({feeType: IPortalTypes.FeeSlotType.DEFLATION, bps: 1000, configData: ""});
        fees[1] = IPortalTypes.FeeConfig({feeType: IPortalTypes.FeeSlotType.LP_BPS, bps: 1500, configData: ""});
        fees[2] = IPortalTypes.FeeConfig({
            feeType: IPortalTypes.FeeSlotType.DIVIDEND,
            bps: 7500,
            configData: abi.encode(
                IPortalTypes.FeeConfigDividend({
                    dividendToken: address(0),
                    minimumShareBalance: TOTAL_SUPPLY / 1000
                })
            )
        });
    }
}
