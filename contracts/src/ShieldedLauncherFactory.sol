// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {UpgradeableBeacon} from "solady/utils/UpgradeableBeacon.sol";
import {LibClone} from "solady/utils/LibClone.sol";

import {LauncherFactoryBase} from "src/flap/LauncherFactoryBase.sol";
import {LauncherDataSchema, FieldDescriptor} from "src/flap/IVaultSchemas.sol";
import {ShieldedLauncher, ShieldedConfig} from "src/ShieldedLauncher.sol";

/// @title ShieldedLauncherFactory
/// @notice Deploys ShieldedLauncher beacon proxies through Flap's Pool Launch Portal (spec `lf-v1`).
///         Exposes `resolveLauncher(address)` so Flap Mini App v2 can safely resolve and interact with
///         any ShieldedLauncher deployed by this factory via `resolvedContracts`.
contract ShieldedLauncherFactory is LauncherFactoryBase {
    address public immutable hub;
    address public immutable guardian;
    address public immutable beacon;

    mapping(address launcher => bool valid) public isLauncher;
    mapping(bytes32 salt => address launcher) public launcherBySalt;
    address[] public launchers;

    event ShieldedLauncherCreated(
        address indexed factory,
        address indexed launcher,
        address indexed creator,
        bytes32 salt,
        uint256 denomination,
        uint256 minCommits,
        uint256 maxCommits
    );

event FlapLauncherImplementationUpgraded(address indexed newImplementation);
    error ZeroAddress();

    constructor(address hub_, address guardian_) {
        if (hub_ == address(0) || guardian_ == address(0)) revert ZeroAddress();
        hub = hub_;
        guardian = guardian_;

        ShieldedLauncher impl = new ShieldedLauncher();
        beacon = address(new UpgradeableBeacon(address(this), address(impl)));
    }

    function _getHub() internal view override returns (address) {
        return hub;
    }

    function _getGuardian() internal view override returns (address) {
        return guardian;
    }

    /// @inheritdoc LauncherFactoryBase
    function _newLauncher(address creator, bytes calldata data) internal override returns (address launcher) {
        ShieldedConfig memory config = abi.decode(data, (ShieldedConfig));

        launcher = LibClone.deployDeterministicERC1967BeaconProxy(beacon, config.salt);
        ShieldedLauncher(launcher).initialize{value: msg.value}(hub, creator, config);

        isLauncher[launcher] = true;
        launcherBySalt[config.salt] = launcher;
        launchers.push(launcher);

        emit ShieldedLauncherCreated(
            address(this), launcher, creator, config.salt, config.denomination, config.minCommits, config.maxCommits
        );
    }

    /// @inheritdoc LauncherFactoryBase
    function upgradeVaultImplementation(address newImplementation) external override onlyGuardian {
        UpgradeableBeacon(beacon).upgradeTo(newImplementation);
        emit FlapLauncherImplementationUpgraded(newImplementation);
    }

    /// @notice Current implementation address held by the UpgradeableBeacon.
    function beaconImplementation() external view returns (address) {
        return UpgradeableBeacon(beacon).implementation();
    }

    /// @notice Total number of ShieldedLaunchers created by this factory.
    function launcherCount() external view returns (uint256) {
        return launchers.length;
    }

    /// @notice Return the ShieldedLauncher at `index`.
    function launcherAt(uint256 index) external view returns (address) {
        return launchers[index];
    }

    /// @notice Return the most recently created ShieldedLauncher, or address(0) if none.
    function latestLauncher() external view returns (address) {
        uint256 len = launchers.length;
        return len == 0 ? address(0) : launchers[len - 1];
    }

    /// @notice Resolver helper for Flap Mini App v2 `resolvedContracts`:
    ///         returns `launcher` iff it was deployed by this factory, else `address(0)`.
    function resolveLauncher(address launcher) external view returns (address) {
        return isLauncher[launcher] ? launcher : address(0);
    }

    /// @inheritdoc LauncherFactoryBase
    function launcherDataSchema() external pure override returns (LauncherDataSchema memory schema) {
        schema.description =
            "Shielded Fixed-Denomination Launch: participants commit uniform BNB with a domain-separated hash hiding their recipient wallet. Once the target is met, raised BNB and 50% of supply seed the DEX pool (LP burned), and fresh wallets claim the remaining 50% with secret + nullifier.";
        schema.isArray = false;

        FieldDescriptor[] memory fields = new FieldDescriptor[](8);
        fields[0] = FieldDescriptor({name: "name", fieldType: "string", description: "Token name", decimals: 0});
        fields[1] = FieldDescriptor({name: "symbol", fieldType: "string", description: "Token symbol", decimals: 0});
        fields[2] = FieldDescriptor({name: "meta", fieldType: "string", description: "Metadata URI (IPFS CID)", decimals: 0});
        fields[3] = FieldDescriptor({
            name: "salt",
            fieldType: "bytes32",
            description: "CREATE2 salt (vanity-mined so token address ends in 0x7777)",
            decimals: 0
        });
        fields[4] = FieldDescriptor({
            name: "denomination",
            fieldType: "uint256",
            description: "Fixed BNB deposit per shielded commit",
            decimals: 18
        });
        fields[5] = FieldDescriptor({
            name: "minCommits",
            fieldType: "uint256",
            description: "Softcap: minimum commits required to launch after deadline",
            decimals: 0
        });
        fields[6] = FieldDescriptor({
            name: "maxCommits",
            fieldType: "uint256",
            description: "Hardcap: commits that allow immediate launch",
            decimals: 0
        });
        fields[7] = FieldDescriptor({
            name: "saleDuration",
            fieldType: "uint256",
            description: "Commit window in seconds",
            decimals: 0
        });
        schema.fields = fields;
    }
}
