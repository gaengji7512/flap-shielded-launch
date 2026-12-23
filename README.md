# Shielded Fixed-Denomination Pool Launch (Flap Track — BNB Chain Privacy Hackathon)

A privacy-preserving, fixed-denomination presale launcher built natively on **Flap Pool Launch** (BNB Chain Testnet, chainId `97`) and packaged with Flap's official **UI Component Template** (**Mini App v2** + **Launcher Detail `launcher-detail/v1`**).

## Setup (fresh clone)

Contract dependencies are pinned **git submodules** under `contracts/lib/` (same versions as Flap's `FlapPoolLaunchVaultExample`: forge-std v1.8.2, OpenZeppelin Contracts v4.9.5, OpenZeppelin Contracts Upgradeable v4.9.6, Solady v0.1.26). `ui-template/` is Flap's official `flap-sh/flap-vault-component-template` (commit `1665d13`, runtime 0.1.56) vendored with the `shielded-launch` Mini App added.

```bash
git clone --recurse-submodules https://github.com/gaengji7512/flap-shielded-launch.git
cd flap-shielded-launch
# if cloned without --recurse-submodules:
git submodule update --init --recursive

cd contracts && forge build && BSC_TESTNET_RPC_URL=https://bsc-testnet-dataseed.bnbchain.org forge test
cd ../ui-template && yarn install && yarn app:check shielded-launch
```

---

## 1. Problem & Solution

Public token presales leak two sensitive links on-chain:
1. **Amount correlation**: unique contribution sizes immediately identify who received which token allocation.
2. **Wallet-to-wallet linkage**: claiming presale tokens directly from the funding wallet permanently links a user's main treasury/funding address to their new token-holding address and future trading behavior.

**Shielded Fixed-Denomination Pool Launch** solves both cleanly on-chain without any centralized relayer or custom off-chain backend:
- **Uniform fixed denomination**: every participant commits the exact same BNB amount (`denomination`), eliminating amount-based correlation.
- **Domain-separated, front-run-proof commitment**:
  ```solidity
  commitment = keccak256(abi.encode(block.chainid, address(this), secret, recipient))
  ```
  Because `recipient` is bound inside `commitment`, a mempool observer who sees `claim(secret, recipient)` cannot front-run the transaction and substitute their own address.
- **Nullifier-gated fresh-wallet claim**:
  ```solidity
  nullifier = keccak256(abi.encode(block.chainid, address(this), secret))
  ```
  After launch, any fresh, unlinked wallet can call `claim(secret, recipient)` to receive its exact share of the 50% presale allocation. `claim()` never reads `committerOf`, so there is no on-chain link between the funding wallet and the fresh recipient wallet.
- **Zero-arg `launch()`**: once hardcap (`maxCommits`) is reached—or after `saleDeadline` if softcap (`minCommits`) is met—anyone can trigger `launch()` from either the Flap Mini App v2 or the lightweight `launcher-detail/v1` page. In a single atomic transaction, Flap's Pool Launch Portal mints the `0x7777` tax token, seeds the PancakeSwap V2 DEX pool with 100% of raised BNB + 50% of supply, burns the LP, and transfers the remaining 50% to the launcher via `IStrategy.initializeDistribution`.

---

## 2. Flap Building Blocks Used

| Building Block | Implementation |
| --- | --- |
| **Flap Pool Launch Portal** | `0x000042108465206185A077Edc3F3fd2b49060000` (BSC Testnet & Mainnet) — `lockSalt`, `newLauncher`, `launchTaxTokenV2` |
| **LauncherFactoryBase (`lf-v1`)** | `contracts/src/ShieldedLauncherFactory.sol` — ERC1967 Beacon Proxy factory with `UpgradeableBeacon`, Guardian upgrade hook, `launcherDataSchema()`, and `resolveLauncher(address)` for Mini App v2 |
| **LauncherBase + IStrategy** | `contracts/src/ShieldedLauncher.sol` — v1 JSON `description()` via `LauncherHelper`, `LaunchExtensionHelper.encodeCreator(creator)`, `initializeDistribution` callback |
| **Flap Official UI Template (Mini App v2)** | `ui-template/src/vaults/shielded-launch/` — `useFlapSdk({ chainId: 97 })`, `walletContracts` + `resolvedContracts`, host-owned `CopyButton`, zero `localStorage`, passed `app:check`, `app:e2e` (6/6 PC/iPad/H5), `app:package`, and `app:verify-package` |
| **Flap Launcher Detail (`launcher-detail/v1`)** | `launcher-ui/shielded-launcher-detail/` — live on-chain presale metrics, zero-arg `launch()` action, and `host.redirect("/apps/shielded-launch?launcher=...")` handoff, passed `launcher:check-source` and `launcher:package` |

---

## 3. Threat Model & Privacy Guarantees

| Property | Status | Explanation |
| --- | --- | --- |
| **Funding wallet -> Recipient wallet unlinkability** | Protected (within anonymity set) | All commits deposit the exact same `denomination`. `claim(secret, recipient)` checks `commitments[commitment]` and `nullifiers[nullifier]` without ever reading `committerOf`. Among `N` equal commits, a fresh recipient wallet cannot be linked on-chain to a specific funding wallet without knowing `secret`. |
| **Mempool front-running on `claim()`** | Protected | `recipient` is hashed inside `commitment`. Substituting a different recipient invalidates the commitment hash and reverts with `InvalidProof()`. |
| **Double-claiming** | Protected | `nullifier = keccak256(chainId, launcher, secret)` is marked spent on first claim; repeats revert with `AlreadyClaimed()`. |
| **Cross-chain / cross-launcher replay** | Protected | Both `commitment` and `nullifier` bind `block.chainid` and `address(this)`. |
| **Failed-sale refund safety** | Protected | `committerOf[commitment]` is stored solely so original committers can recover their exact `denomination` via `refund(commitment)` if `saleDeadline` expires below `minCommits`. It is never used when a sale succeeds. |
| **What remains public (known limitations)** | Disclosed | Funding wallet addresses, commit timestamps, and the fixed denomination are public on-chain. Anonymity set size equals the number of uniform commits (`commitCount`). Users should fund their fresh claim wallet with gas from an unrelated source (e.g., CEX or faucet) to avoid off-chain gas-funding linkage. |

---

## 4. Repository Layout

```
/workspace/flap-shielded-launch/
├── contracts/
│   ├── src/
│   │   ├── flap/                        # Immutable Flap Pool Launch interfaces & base contracts
│   │   ├── ShieldedLauncher.sol         # Fixed-denomination commit/launch/claim/refund Launcher
│   │   └── ShieldedLauncherFactory.sol  # Beacon proxy factory (lf-v1) + resolveLauncher()
│   ├── test/
│   │   ├── ShieldedLauncher.unit.t.sol          # 6 unit tests (happy path, softcap, security, refund, upgrade)
│   │   └── ShieldedLauncher.BSCTest.fork.t.sol  # 3 live BSC Testnet fork tests against Flap Portal
│   └── script/
│       └── DeployShieldedLauncher.s.sol # Foundry deployment script for BSC Testnet (chainId 97)
├── launcher-ui/
│   └── shielded-launcher-detail/        # Flap launcher-detail/v1 3-file component
├── ui-template/                         # Official flap-vault-component-template checkout (v0.1.56)
│   └── src/vaults/shielded-launch/      # Flap Mini App v2 (/apps/shielded-launch)
└── artifacts/
    ├── shielded-launch.zip                      # Verified Mini App v2 Workbench source package (format v7)
    └── shielded-launcher-detail-launcher.zip    # Verified Launcher Detail ZIP
```

---

## 5. Verification Results

### Smart Contracts (Foundry)
```bash
cd contracts
BSC_TESTNET_RPC_URL=https://bsc-testnet-dataseed.bnbchain.org forge test -vv
```
- **6 / 6 Unit Tests PASS** (`ShieldedLauncher.unit.t.sol`)
- **3 / 3 Live BNB Chain Testnet Fork Tests PASS** (`ShieldedLauncher.BSCTest.fork.t.sol`):
  - Full permissionless lifecycle on live Flap Pool Launch Portal: factory deploy -> `Portal.newLauncher` -> uniform commits -> zero-arg `launch()` -> real `0x7777` token deployed + PancakeSwap V2 pool seeded + LP burned -> fresh wallets claim exact 250,000 tokens each -> live DEX trades generate & dispatch tax.
  - All security reverts verified on fork (wrong `msg.value`, duplicate commitment, premature claim/refund, mempool front-run attempt, double-claim nullifier).
  - Failed-sale refund verified on fork.

### Flap UI Template Validation & Packaging
```bash
cd ui-template
yarn launcher:package ../launcher-ui/shielded-launcher-detail   # ok: true
yarn app:check shielded-launch                                  # ok: true (0 blocking)
yarn typecheck                                                  # 0 errors
yarn app:e2e shielded-launch                                    # ok: true (6/6 PC/iPad/H5 checks)
yarn app:package shielded-launch                                # ok: true (format v7, runtime 0.1.56)
yarn app:verify-package dist/shielded-launch.zip                # ok: true
```

---

## Live Deployment — BNB Chain Testnet (chainId 97)

Deployed on Dec 23, 2026 (KST) from the testnet-only deployer `0x4D0eadF28022180cF8DEa2Fa4249cD3Dff997Cee`.

| Contract | Address | Deployment tx |
|---|---|---|
| `ShieldedLauncherFactory` | [`0xA7e901f89b46d771E83Cce30C93CEcbB431bA5DB`](https://testnet.bscscan.com/address/0xA7e901f89b46d771E83Cce30C93CEcbB431bA5DB) | [`0xa6f69299…1ff94b`](https://testnet.bscscan.com/tx/0xa6f692990dcbfa6c23c52d53817cee65f587568166ee8df3b20624e9f41ff94b) |
| UpgradeableBeacon | [`0xcc20c7b9a821b2364598f2549B8911ED3545862f`](https://testnet.bscscan.com/address/0xcc20c7b9a821b2364598f2549B8911ED3545862f) | same tx as factory |
| `ShieldedLauncher` implementation | [`0xB4F62FC97B94b02f3BD234d751e89EA04655276F`](https://testnet.bscscan.com/address/0xB4F62FC97B94b02f3BD234d751e89EA04655276F) | same tx as factory |
| Demo `ShieldedLauncher` (SHLD) | [`0x8D85185C003399Af0c75e1946fE68C0a111c5916`](https://testnet.bscscan.com/address/0x8D85185C003399Af0c75e1946fE68C0a111c5916) | [`0x8eb0a79e…ffc2b`](https://testnet.bscscan.com/tx/0x8eb0a79e55332216b917c745e320b2c4a1250a42ca2078acc1b4ff1149effc2b) (via Pool Launch Portal `newLauncher`) |

Demo launcher parameters: denomination **0.5 tBNB**, min commits **6**, max commits **6** (hardcap **3.0 tBNB**, above the Portal `creationFloor` for a 50% pool), sale deadline **Jan 22, 2027 16:49 KST** (30 days), so it stays open for commits through the hackathon and judging. Anyone can commit `0.5 tBNB` from the Mini App.

The live factory address is wired into both UI packages (`ui-template/src/vaults/shielded-launch/manifest.json`, `Component.tsx`, and `launcher-ui/shielded-launcher-detail/manifest.json`). The final submission ZIPs in `artifacts/` use this address.

---

## 6. Deploying to BNB Chain Testnet & Requesting Flap Preview Links

1. **Prepare a BSC Testnet wallet** funded with tBNB:
   - Factory deploy + demo launcher salt lock fee (`0.005 tBNB`): ~`0.05 tBNB` is plenty.
   - To run a full live demo launch on BSC Testnet (50% pool share), note that Flap's Pool Launch Portal enforces a `creationFloor` of ~$1,500 (~**2.5–3.0 tBNB** total raise at testnet BNB price). For example, `1.5 tBNB x 2 commits = 3.0 tBNB` passes cleanly.
2. **Deploy `ShieldedLauncherFactory` (and optional demo launcher)**:
   ```bash
   cd contracts
   PRIVATE_KEY=0x<YOUR_TESTNET_KEY> CREATE_DEMO_LAUNCHER=true \
     forge script script/DeployShieldedLauncher.s.sol:DeployShieldedLauncher \
     --rpc-url https://bsc-testnet-dataseed.bnbchain.org \
     --broadcast
   ```
3. **Update the deployed factory address in both UI manifests** (currently the live factory `0xA7e901f89b46d771E83Cce30C93CEcbB431bA5DB`; the original placeholder was `0x0000000000000000000000000000000000000097`):
   - `ui-template/src/vaults/shielded-launch/manifest.json`
   - `ui-template/src/vaults/shielded-launch/Component.tsx` (`FACTORY_ADDRESS`)
   - `launcher-ui/shielded-launcher-detail/manifest.json`
4. **Re-run packaging** to regenerate the two ZIPs with your live testnet factory address:
   ```bash
   cd ui-template
   yarn launcher:package ../launcher-ui/shielded-launcher-detail
   yarn app:e2e shielded-launch
   yarn app:package shielded-launch
   yarn app:verify-package dist/shielded-launch.zip
   ```
5. **Submit to the Flap Developer Group** to obtain your official Flap UI Preview Links:
   - Attach `shielded-launch.zip` (Mini App v2) and `shielded-launcher-detail-launcher.zip` (Launcher Detail)
   - Provide `chainId: 97`, deployed `ShieldedLauncherFactory` address, demo `ShieldedLauncher` instance address, and GitHub repo URL.
