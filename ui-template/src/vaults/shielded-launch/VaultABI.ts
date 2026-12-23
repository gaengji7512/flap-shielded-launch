import { parseAbi } from "viem";

export const SHIELDED_FACTORY_ABI = parseAbi([
  "function resolveLauncher(address launcher) view returns (address)",
  "function latestLauncher() view returns (address)",
  "function launcherCount() view returns (uint256)",
  "function launcherAt(uint256 index) view returns (address)",
]);

export const SHIELDED_LAUNCHER_ABI = parseAbi([
  "function denomination() view returns (uint256)",
  "function minCommits() view returns (uint256)",
  "function maxCommits() view returns (uint256)",
  "function commitCount() view returns (uint256)",
  "function raised() view returns (uint256)",
  "function saleDeadline() view returns (uint256)",
  "function launched() view returns (bool)",
  "function canLaunch() view returns (bool)",
  "function canRefund() view returns (bool)",
  "function phase() view returns (uint8)",
  "function token() view returns (address)",
  "function pool() view returns (address)",
  "function tokensPerCommit() view returns (uint256)",
  "function claimedCount() view returns (uint256)",
  "function commitments(bytes32 commitment) view returns (bool)",
  "function nullifiers(bytes32 nullifier) view returns (bool)",
  "function committerOf(bytes32 commitment) view returns (address)",
  "function refunded(bytes32 commitment) view returns (bool)",
  "function commit(bytes32 commitment) payable",
  "function launch()",
  "function claim(bytes32 secret, address recipient)",
  "function refund(bytes32 commitment)",
]);
