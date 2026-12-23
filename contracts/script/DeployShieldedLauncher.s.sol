// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console} from "forge-std/Script.sol";
import {ClonesUpgradeable} from "@openzeppelin-contracts-upgradeable/proxy/ClonesUpgradeable.sol";

import {ShieldedLauncherFactory} from "src/ShieldedLauncherFactory.sol";
import {ShieldedConfig} from "src/ShieldedLauncher.sol";
import {IPortal} from "src/flap/IPortal.sol";
import {LaunchVaultAddresses} from "src/flap/LaunchVaultAddresses.sol";

/// @title DeployShieldedLauncher
/// @notice Deploys ShieldedLauncherFactory to BNB Chain Testnet (chainId 97) and optionally creates
///         a live demo ShieldedLauncher instance through Flap's Pool Launch Portal.
///
/// @dev Usage (dry-run simulation — no broadcast):
///        forge script script/DeployShieldedLauncher.s.sol:DeployShieldedLauncher \
///          --rpc-url https://bsc-testnet-dataseed.bnbchain.org
///
///      Usage (live broadcast to BSC Testnet):
///        PRIVATE_KEY=0x... forge script script/DeployShieldedLauncher.s.sol:DeployShieldedLauncher \
///          --rpc-url https://bsc-testnet-dataseed.bnbchain.org \
///          --broadcast
///
///      Optional env vars to also create a demo launcher in the same script:
///        CREATE_DEMO_LAUNCHER=true
///        DEMO_DENOMINATION_WEI=1500000000000000000   # 1.5 tBNB (x2 = 3.0 tBNB, above BSC Testnet creationFloor)
///        DEMO_MIN_COMMITS=2
///        DEMO_MAX_COMMITS=2
///        DEMO_DURATION_SEC=86400
contract DeployShieldedLauncher is Script {
    address internal constant POOL_LAUNCH_PORTAL = 0x000042108465206185A077Edc3F3fd2b49060000;
    address internal constant BSC_TESTNET_GUARDIAN = 0x00004d58290854c5E9880F4b5B1993c6Ad8b0000;
    address internal constant DIRECT_TAX_TOKEN_IMPL = 0x7777c57ff7dc441c1715b2e36fa581c48B782222;

    function _mineVanity7777Salt(bytes32 seed) internal pure returns (bytes32 salt) {
        for (uint256 i = 1; i < 5_000_000; ++i) {
            salt = keccak256(abi.encode(seed, i));
            address predicted = ClonesUpgradeable.predictDeterministicAddress(
                DIRECT_TAX_TOKEN_IMPL, salt, POOL_LAUNCH_PORTAL
            );
            if (uint16(uint160(predicted)) == 0x7777) return salt;
        }
        revert("vanity salt not found");
    }

    function run() external {
        uint256 pk = vm.envOr("PRIVATE_KEY", uint256(0));
        if (pk != 0) {
            vm.startBroadcast(pk);
        } else {
            vm.startBroadcast();
        }

        address hub = block.chainid == 97 ? POOL_LAUNCH_PORTAL : LaunchVaultAddresses.hub();
        address guardian = block.chainid == 97 ? BSC_TESTNET_GUARDIAN : LaunchVaultAddresses.guardian();

        ShieldedLauncherFactory factory = new ShieldedLauncherFactory(hub, guardian);
        console.log("ShieldedLauncherFactory:", address(factory));
        console.log("UpgradeableBeacon:      ", factory.beacon());
        console.log("Implementation:         ", factory.beaconImplementation());
        console.log("Pool Launch Portal:     ", hub);
        console.log("Guardian:               ", guardian);

        bool createDemo = vm.envOr("CREATE_DEMO_LAUNCHER", false);
        if (createDemo) {
            // Note: On BSC Testnet, 50% pool share requires >= ~2.5 tBNB total poolQuote to pass creationFloor.
            uint256 denom = vm.envOr("DEMO_DENOMINATION_WEI", uint256(1.5 ether));
            uint256 minC = vm.envOr("DEMO_MIN_COMMITS", uint256(2));
            uint256 maxC = vm.envOr("DEMO_MAX_COMMITS", uint256(2));
            uint256 dur = vm.envOr("DEMO_DURATION_SEC", uint256(1 days));
            bytes32 salt = _mineVanity7777Salt(keccak256(abi.encode("shielded-demo", block.timestamp)));

            ShieldedConfig memory cfg = ShieldedConfig({
                name: "Shielded Privacy Launch",
                symbol: "SHLD",
                meta: "bafkreig4y5nwb4izyilbbmiydumvkld446d4k7j4ohg3x3q2lfel3fo4yq",
                salt: salt,
                denomination: denom,
                minCommits: minC,
                maxCommits: maxC,
                saleDuration: dur
            });

            uint256 fee = IPortal(hub).SALT_LOCK_FEE();
            address launcher = IPortal(hub).newLauncher{value: fee}(address(factory), abi.encode(cfg));
            console.log("Demo ShieldedLauncher:  ", launcher);
            console.logBytes32(salt);
        }

        vm.stopBroadcast();
    }
}
