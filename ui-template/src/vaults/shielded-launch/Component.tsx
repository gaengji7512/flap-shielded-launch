"use client";

import { useState, useMemo, type ChangeEvent } from "react";
import { encodeAbiParameters, formatEther, isAddress, isHex, keccak256, type Hex } from "viem";
import { Shield, Lock, Rocket, KeyRound, RotateCcw, Upload, RefreshCw } from "lucide-react";
import { useFlapSdk } from "@/src/sdk";
import { AddressLink, Alert, Button, Card, CopyButton, Input, StatusBadge } from "@/src/ui";
import { SHIELDED_FACTORY_ABI, SHIELDED_LAUNCHER_ABI } from "./VaultABI";

const CHAIN_ID = 97n;
const FACTORY_ADDRESS = "0xA7e901f89b46d771E83Cce30C93CEcbB431bA5DB" as const;

type TabId = "commit" | "launch" | "claim" | "refund";

type LauncherState = {
  address: `0x${string}`;
  denomination: bigint;
  minCommits: bigint;
  maxCommits: bigint;
  commitCount: bigint;
  raised: bigint;
  saleDeadline: bigint;
  launched: boolean;
  canLaunch: boolean;
  canRefund: boolean;
  phase: number;
  token: `0x${string}`;
  pool: `0x${string}`;
  tokensPerCommit: bigint;
  claimedCount: bigint;
};

function randomBytes32(): `0x${string}` {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  let hex = "0x";
  for (let i = 0; i < bytes.length; i += 1) {
    hex += bytes[i].toString(16).padStart(2, "0");
  }
  return hex as `0x${string}`;
}

function isBytes32(v: string): v is `0x${string}` {
  return isHex(v) && v.length === 66;
}

function computeCommitment(launcher: `0x${string}`, secret: `0x${string}`, recipient: `0x${string}`): `0x${string}` {
  return keccak256(
    encodeAbiParameters(
      [{ type: "uint256" }, { type: "address" }, { type: "bytes32" }, { type: "address" }],
      [CHAIN_ID, launcher, secret, recipient]
    )
  );
}

function computeNullifier(launcher: `0x${string}`, secret: `0x${string}`): `0x${string}` {
  return keccak256(
    encodeAbiParameters(
      [{ type: "uint256" }, { type: "address" }, { type: "bytes32" }],
      [CHAIN_ID, launcher, secret]
    )
  );
}

export default function Component() {
  const sdk = useFlapSdk({ chainId: 97 });
  const { wallet, i18n } = sdk;

  const [activeTab, setActiveTab] = useState<TabId>("commit");
  const [launcherInput, setLauncherInput] = useState("");
  const [launcherState, setLauncherState] = useState<LauncherState | null>(null);
  const [loadingState, setLoadingState] = useState(false);
  const [statusMsg, setStatusMsg] = useState<{ kind: "info" | "success" | "danger"; text: string } | null>(null);
  const [txBusy, setTxBusy] = useState(false);

  // Commit tab state (strictly in-memory; NO browser storage)
  const [secret, setSecret] = useState<string>(() => randomBytes32());
  const [recipient, setRecipient] = useState<string>("");
  const [receiptDownloaded, setReceiptDownloaded] = useState(false);

  // Claim tab state
  const [claimSecret, setClaimSecret] = useState<string>("");
  const [claimRecipient, setClaimRecipient] = useState<string>("");
  const [proofStatus, setProofStatus] = useState<"idle" | "valid" | "spent" | "missing">("idle");

  // Refund tab state
  const [refundCommitment, setRefundCommitment] = useState<string>("");

  const activeLauncherAddr = launcherState?.address ?? (isAddress(launcherInput) ? (launcherInput as `0x${string}`) : null);

  const commitPreview = useMemo(() => {
    if (!activeLauncherAddr || !isBytes32(secret) || !isAddress(recipient)) return null;
    const commitment = computeCommitment(activeLauncherAddr, secret, recipient as `0x${string}`);
    const nullifier = computeNullifier(activeLauncherAddr, secret);
    return { commitment, nullifier };
  }, [activeLauncherAddr, secret, recipient]);

  const receiptJson = useMemo(() => {
    if (!activeLauncherAddr || !commitPreview || !isBytes32(secret) || !isAddress(recipient)) return "";
    return JSON.stringify(
      {
        protocol: "FlapShieldedPoolLaunch",
        chainId: 97,
        launcher: activeLauncherAddr,
        secret,
        recipient,
        commitment: commitPreview.commitment,
        nullifier: commitPreview.nullifier,
        denominationWei: launcherState ? launcherState.denomination.toString() : undefined,
      },
      null,
      2
    );
  }, [activeLauncherAddr, commitPreview, secret, recipient, launcherState]);

  async function loadLauncher(targetAddr?: string) {
    const addr = (targetAddr ?? launcherInput).trim();
    if (!isAddress(addr)) {
      setStatusMsg({ kind: "danger", text: i18n.t("invalidAddress") });
      return;
    }
    setLoadingState(true);
    setStatusMsg(null);
    try {
      const handle = await sdk.resolveContract("shielded-launcher", [addr as `0x${string}`]);
      const [
        denomination,
        minCommits,
        maxCommits,
        commitCount,
        raised,
        saleDeadline,
        launched,
        canLaunch,
        canRefund,
        phaseRaw,
        token,
        pool,
        tokensPerCommit,
        claimedCount,
      ] = await Promise.all([
        sdk.readContract<bigint>({ contract: handle, abi: SHIELDED_LAUNCHER_ABI, functionName: "denomination" }),
        sdk.readContract<bigint>({ contract: handle, abi: SHIELDED_LAUNCHER_ABI, functionName: "minCommits" }),
        sdk.readContract<bigint>({ contract: handle, abi: SHIELDED_LAUNCHER_ABI, functionName: "maxCommits" }),
        sdk.readContract<bigint>({ contract: handle, abi: SHIELDED_LAUNCHER_ABI, functionName: "commitCount" }),
        sdk.readContract<bigint>({ contract: handle, abi: SHIELDED_LAUNCHER_ABI, functionName: "raised" }),
        sdk.readContract<bigint>({ contract: handle, abi: SHIELDED_LAUNCHER_ABI, functionName: "saleDeadline" }),
        sdk.readContract<boolean>({ contract: handle, abi: SHIELDED_LAUNCHER_ABI, functionName: "launched" }),
        sdk.readContract<boolean>({ contract: handle, abi: SHIELDED_LAUNCHER_ABI, functionName: "canLaunch" }),
        sdk.readContract<boolean>({ contract: handle, abi: SHIELDED_LAUNCHER_ABI, functionName: "canRefund" }),
        sdk.readContract<number | bigint>({ contract: handle, abi: SHIELDED_LAUNCHER_ABI, functionName: "phase" }),
        sdk.readContract<`0x${string}`>({ contract: handle, abi: SHIELDED_LAUNCHER_ABI, functionName: "token" }),
        sdk.readContract<`0x${string}`>({ contract: handle, abi: SHIELDED_LAUNCHER_ABI, functionName: "pool" }),
        sdk.readContract<bigint>({ contract: handle, abi: SHIELDED_LAUNCHER_ABI, functionName: "tokensPerCommit" }),
        sdk.readContract<bigint>({ contract: handle, abi: SHIELDED_LAUNCHER_ABI, functionName: "claimedCount" }),
      ]);
      setLauncherInput(addr);
      setLauncherState({
        address: addr as `0x${string}`,
        denomination,
        minCommits,
        maxCommits,
        commitCount,
        raised,
        saleDeadline,
        launched,
        canLaunch,
        canRefund,
        phase: Number(phaseRaw),
        token,
        pool,
        tokensPerCommit,
        claimedCount,
      });
    } catch {
      setStatusMsg({ kind: "danger", text: i18n.t("factoryNotDeployed") });
    } finally {
      setLoadingState(false);
    }
  }

  async function handleLoadLatest() {
    setLoadingState(true);
    setStatusMsg(null);
    try {
      const latest = await sdk.readContract<`0x${string}`>({
        address: FACTORY_ADDRESS,
        abi: SHIELDED_FACTORY_ABI,
        functionName: "latestLauncher",
      });
      if (!latest || BigInt(latest) === 0n) {
        setStatusMsg({ kind: "info", text: i18n.t("factoryNotDeployed") });
        return;
      }
      await loadLauncher(latest);
    } catch {
      setStatusMsg({ kind: "danger", text: i18n.t("factoryNotDeployed") });
    } finally {
      setLoadingState(false);
    }
  }

  function handleGenerateSecret() {
    setSecret(randomBytes32());
    setReceiptDownloaded(false);
  }

  function handleUploadReceipt(e: ChangeEvent<HTMLInputElement>) {
    const file = e.target.files?.[0];
    if (!file) return;
    file.text().then((txt) => {
      try {
        const parsed = JSON.parse(txt) as {
          launcher?: string;
          secret?: string;
          recipient?: string;
          commitment?: string;
        };
        if (parsed.launcher && isAddress(parsed.launcher)) setLauncherInput(parsed.launcher);
        if (parsed.secret && isBytes32(parsed.secret)) setClaimSecret(parsed.secret);
        if (parsed.recipient && isAddress(parsed.recipient)) setClaimRecipient(parsed.recipient);
        if (parsed.commitment && isBytes32(parsed.commitment)) setRefundCommitment(parsed.commitment);
        setProofStatus("idle");
      } catch {
        setStatusMsg({ kind: "danger", text: i18n.t("invalidBytes32") });
      }
    });
  }

  async function handleCommit() {
    if (!launcherState || !commitPreview || !receiptDownloaded || txBusy) return;
    setTxBusy(true);
    setStatusMsg({ kind: "info", text: i18n.t("txPending") });
    try {
      const handle = await sdk.resolveContract("shielded-launcher", [launcherState.address]);
      const prepared = await sdk.simulateContract({
        contract: handle,
        abi: SHIELDED_LAUNCHER_ABI,
        functionName: "commit",
        args: [commitPreview.commitment as Hex],
        value: launcherState.denomination,
      });
      const hash = await sdk.writeContract(prepared.request);
      const receipt = await sdk.waitForTx(hash);
      if (receipt.status !== "success") throw new Error("reverted");
      setStatusMsg({ kind: "success", text: i18n.t("txSuccess") });
      await loadLauncher(launcherState.address);
    } catch {
      setStatusMsg({ kind: "danger", text: i18n.t("txFailed") });
    } finally {
      setTxBusy(false);
    }
  }

  async function handleLaunch() {
    if (!launcherState || txBusy) return;
    setTxBusy(true);
    setStatusMsg({ kind: "info", text: i18n.t("txPending") });
    try {
      const handle = await sdk.resolveContract("shielded-launcher", [launcherState.address]);
      const prepared = await sdk.simulateContract({
        contract: handle,
        abi: SHIELDED_LAUNCHER_ABI,
        functionName: "launch",
      });
      const hash = await sdk.writeContract(prepared.request);
      const receipt = await sdk.waitForTx(hash);
      if (receipt.status !== "success") throw new Error("reverted");
      setStatusMsg({ kind: "success", text: i18n.t("txSuccess") });
      await loadLauncher(launcherState.address);
    } catch {
      setStatusMsg({ kind: "danger", text: i18n.t("txFailed") });
    } finally {
      setTxBusy(false);
    }
  }

  async function handleVerifyClaim() {
    if (!activeLauncherAddr || !isBytes32(claimSecret) || !isAddress(claimRecipient)) {
      setStatusMsg({ kind: "danger", text: i18n.t("invalidBytes32") });
      return;
    }
    setStatusMsg(null);
    try {
      const handle = await sdk.resolveContract("shielded-launcher", [activeLauncherAddr]);
      const c = computeCommitment(activeLauncherAddr, claimSecret, claimRecipient as `0x${string}`);
      const n = computeNullifier(activeLauncherAddr, claimSecret);
      const [exists, spent] = await Promise.all([
        sdk.readContract<boolean>({ contract: handle, abi: SHIELDED_LAUNCHER_ABI, functionName: "commitments", args: [c] }),
        sdk.readContract<boolean>({ contract: handle, abi: SHIELDED_LAUNCHER_ABI, functionName: "nullifiers", args: [n] }),
      ]);
      if (!exists) setProofStatus("missing");
      else if (spent) setProofStatus("spent");
      else setProofStatus("valid");
    } catch {
      setStatusMsg({ kind: "danger", text: i18n.t("factoryNotDeployed") });
    }
  }

  async function handleClaim() {
    if (!activeLauncherAddr || !isBytes32(claimSecret) || !isAddress(claimRecipient) || txBusy) return;
    setTxBusy(true);
    setStatusMsg({ kind: "info", text: i18n.t("txPending") });
    try {
      const handle = await sdk.resolveContract("shielded-launcher", [activeLauncherAddr]);
      const prepared = await sdk.simulateContract({
        contract: handle,
        abi: SHIELDED_LAUNCHER_ABI,
        functionName: "claim",
        args: [claimSecret as Hex, claimRecipient as `0x${string}`],
      });
      const hash = await sdk.writeContract(prepared.request);
      const receipt = await sdk.waitForTx(hash);
      if (receipt.status !== "success") throw new Error("reverted");
      setProofStatus("spent");
      setStatusMsg({ kind: "success", text: i18n.t("txSuccess") });
      if (launcherState) await loadLauncher(launcherState.address);
    } catch {
      setStatusMsg({ kind: "danger", text: i18n.t("txFailed") });
    } finally {
      setTxBusy(false);
    }
  }

  async function handleRefund() {
    if (!activeLauncherAddr || !isBytes32(refundCommitment) || txBusy) return;
    setTxBusy(true);
    setStatusMsg({ kind: "info", text: i18n.t("txPending") });
    try {
      const handle = await sdk.resolveContract("shielded-launcher", [activeLauncherAddr]);
      const prepared = await sdk.simulateContract({
        contract: handle,
        abi: SHIELDED_LAUNCHER_ABI,
        functionName: "refund",
        args: [refundCommitment as Hex],
      });
      const hash = await sdk.writeContract(prepared.request);
      const receipt = await sdk.waitForTx(hash);
      if (receipt.status !== "success") throw new Error("reverted");
      setStatusMsg({ kind: "success", text: i18n.t("txSuccess") });
      if (launcherState) await loadLauncher(launcherState.address);
    } catch {
      setStatusMsg({ kind: "danger", text: i18n.t("txFailed") });
    } finally {
      setTxBusy(false);
    }
  }

  const phaseText = !launcherState
    ? i18n.t("phaseUnknown")
    : launcherState.phase === 0
      ? i18n.t("phaseCommitting")
      : launcherState.phase === 1
        ? i18n.t("phaseReady")
        : launcherState.phase === 2
          ? i18n.t("phaseLive")
          : i18n.t("phaseRefundable");

  const progressPct =
    launcherState && launcherState.maxCommits > 0n
      ? Math.min(100, Number((launcherState.commitCount * 100n) / launcherState.maxCommits))
      : 0;

  return (
    <div className="min-h-screen w-full bg-[#090d14] text-white px-4 py-6 sm:px-6">
      <div className="mx-auto max-w-3xl space-y-5">
        <Card className="p-5 bg-[#111827] border border-white/10">
          <div className="flex flex-wrap items-start justify-between gap-4">
            <div className="space-y-1">
              <div className="flex items-center gap-2">
                <Shield className="h-5 w-5 text-emerald-400 shrink-0" />
                <h1 className="text-xl font-bold tracking-tight">{i18n.t("title")}</h1>
              </div>
              <p className="text-sm text-white/65">{i18n.t("subtitle")}</p>
            </div>
            <div className="flex items-center gap-2">
              <StatusBadge
                tone={
                  launcherState?.phase === 2
                    ? "success"
                    : launcherState?.phase === 1
                      ? "warning"
                      : launcherState?.phase === 3
                        ? "danger"
                        : "neutral"
                }
              >
                {phaseText}
              </StatusBadge>
              {!wallet.isConnected ? (
                <Button onClick={() => wallet.connect()}>{i18n.t("walletConnect")}</Button>
              ) : wallet.isWrongNetwork ? (
                <Button onClick={() => wallet.switchChain()}>{i18n.t("walletSwitchChain")}</Button>
              ) : (
                <span className="rounded-lg bg-white/10 px-3 py-1.5 text-xs font-mono">
                  {wallet.address?.slice(0, 6)}...{wallet.address?.slice(-4)}
                </span>
              )}
            </div>
          </div>

          <div className="mt-4 flex flex-col gap-2 sm:flex-row">
            <div className="flex-1">
              <Input
                value={launcherInput}
                onChange={(e) => setLauncherInput(e.target.value)}
                placeholder={i18n.t("launcherPlaceholder")}
                aria-label={i18n.t("launcherInputLabel")}
              />
            </div>
            <div className="flex gap-2">
              <Button disabled={loadingState} onClick={() => loadLauncher()}>
                {i18n.t("loadLauncher")}
              </Button>
              <Button variant="secondary" disabled={loadingState} onClick={handleLoadLatest}>
                {i18n.t("loadLatest")}
              </Button>
              {launcherState && (
                <Button variant="secondary" disabled={loadingState} onClick={() => loadLauncher(launcherState.address)}>
                  <RefreshCw className="h-4 w-4" />
                </Button>
              )}
            </div>
          </div>
        </Card>

        {launcherState && (
          <Card className="p-5 bg-[#111827] border border-white/10 space-y-4">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <div className="text-sm font-mono text-white/80 break-all">{launcherState.address}</div>
              <div className="text-xs text-white/60">
                {i18n.t("metricSoftcap")}: {launcherState.minCommits.toString()} / {launcherState.maxCommits.toString()}
              </div>
            </div>

            <div className="h-2.5 w-full rounded-full bg-white/10 overflow-hidden">
              <div className="h-full bg-emerald-400 transition-all" style={{ width: `${progressPct}%` }} />
            </div>

            <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
              <div className="rounded-lg bg-white/5 p-3">
                <div className="text-xs text-white/60">{i18n.t("metricDenom")}</div>
                <div className="mt-1 text-sm font-semibold">{formatEther(launcherState.denomination)} tBNB</div>
              </div>
              <div className="rounded-lg bg-white/5 p-3">
                <div className="text-xs text-white/60">{i18n.t("metricCommits")}</div>
                <div className="mt-1 text-sm font-semibold">
                  {launcherState.commitCount.toString()} / {launcherState.maxCommits.toString()}
                </div>
              </div>
              <div className="rounded-lg bg-white/5 p-3">
                <div className="text-xs text-white/60">{i18n.t("metricRaised")}</div>
                <div className="mt-1 text-sm font-semibold">{formatEther(launcherState.raised)} tBNB</div>
              </div>
              <div className="rounded-lg bg-white/5 p-3">
                <div className="text-xs text-white/60">{i18n.t("metricClaimed")}</div>
                <div className="mt-1 text-sm font-semibold">
                  {launcherState.claimedCount.toString()} / {launcherState.commitCount.toString()}
                </div>
              </div>
            </div>

            {launcherState.launched && (
              <div className="flex flex-wrap gap-4 pt-2 text-xs text-white/75">
                <div className="flex items-center gap-2">
                  <span>{i18n.t("tokenLabel")}:</span>
                  <AddressLink address={launcherState.token} />
                </div>
                <div className="flex items-center gap-2">
                  <span>{i18n.t("poolLabel")}:</span>
                  <AddressLink address={launcherState.pool} />
                </div>
              </div>
            )}
          </Card>
        )}

        <div className="grid grid-cols-2 gap-2 sm:grid-cols-4">
          {(
            [
              ["commit", i18n.t("tabCommit"), Lock],
              ["launch", i18n.t("tabLaunch"), Rocket],
              ["claim", i18n.t("tabClaim"), KeyRound],
              ["refund", i18n.t("tabRefund"), RotateCcw],
            ] as const
          ).map(([id, label, Icon]) => (
            <button
              key={id}
              type="button"
              onClick={() => setActiveTab(id)}
              className={`flex items-center justify-center gap-1.5 rounded-lg border px-3 py-2.5 text-xs font-semibold transition ${
                activeTab === id
                  ? "border-emerald-400 bg-emerald-500/15 text-emerald-300"
                  : "border-white/10 bg-[#111827] text-white/70 hover:bg-white/5"
              }`}
            >
              <Icon className="h-3.5 w-3.5 shrink-0" />
              <span>{label}</span>
            </button>
          ))}
        </div>

        {statusMsg && <Alert tone={statusMsg.kind}>{statusMsg.text}</Alert>}

        {activeTab === "commit" && (
          <Card className="p-5 bg-[#111827] border border-white/10 space-y-4">
            <p className="text-sm text-white/70">{i18n.t("commitDesc")}</p>

            <div className="space-y-1.5">
              <div className="flex items-center justify-between">
                <label className="text-xs font-medium text-white/75">{i18n.t("secretLabel")}</label>
                <Button variant="secondary" onClick={handleGenerateSecret}>
                  {i18n.t("generateSecret")}
                </Button>
              </div>
              <Input
                value={secret}
                onChange={(e) => {
                  setSecret(e.target.value);
                  setReceiptDownloaded(false);
                }}
              />
            </div>

            <div className="space-y-1.5">
              <label className="text-xs font-medium text-white/75">{i18n.t("recipientLabel")}</label>
              <Input
                value={recipient}
                onChange={(e) => {
                  setRecipient(e.target.value);
                  setReceiptDownloaded(false);
                }}
                placeholder={i18n.t("recipientPlaceholder")}
              />
            </div>

            {commitPreview && (
              <div className="rounded-lg bg-black/30 p-3 space-y-2 text-xs font-mono break-all">
                <div>
                  <span className="text-white/50">{i18n.t("commitmentLabel")}: </span>
                  <span className="text-emerald-300">{commitPreview.commitment}</span>
                </div>
                <div>
                  <span className="text-white/50">{i18n.t("nullifierLabel")}: </span>
                  <span className="text-sky-300">{commitPreview.nullifier}</span>
                </div>
              </div>
            )}

            {receiptJson && (
              <div className="space-y-2 rounded-lg border border-white/10 bg-black/40 p-3">
                <pre className="max-h-40 overflow-auto text-[11px] font-mono text-white/80 whitespace-pre-wrap break-all">{receiptJson}</pre>
                <div className="flex flex-wrap items-center gap-3">
                  <span onClick={() => setReceiptDownloaded(true)}>
                    <CopyButton value={receiptJson} label={i18n.t("copyReceipt")} />
                  </span>
                  <label className="inline-flex cursor-pointer items-center gap-2 text-xs text-white/80">
                    <input
                      type="checkbox"
                      checked={receiptDownloaded}
                      onChange={(e) => setReceiptDownloaded(e.target.checked)}
                    />
                    <span>{i18n.t("downloadReceipt")}</span>
                  </label>
                </div>
              </div>
            )}

            <p className="text-xs text-amber-300/90">
              {receiptDownloaded ? i18n.t("receiptSaved") : i18n.t("receiptRequiredHint")}
            </p>

            <Button
              disabled={!launcherState || !commitPreview || !receiptDownloaded || !wallet.isConnected || wallet.isWrongNetwork || txBusy}
              onClick={handleCommit}
            >
              {i18n.t("commitButton")}
              {launcherState ? ` (${formatEther(launcherState.denomination)} tBNB)` : ""}
            </Button>
          </Card>
        )}

        {activeTab === "launch" && (
          <Card className="p-5 bg-[#111827] border border-white/10 space-y-4">
            <p className="text-sm text-white/70">{i18n.t("launchDesc")}</p>
            <Alert tone={launcherState?.launched ? "success" : launcherState?.canLaunch ? "info" : "warning"}>
              {launcherState?.launched
                ? i18n.t("launchAlreadyDone")
                : launcherState?.canLaunch
                  ? i18n.t("launchReady")
                  : i18n.t("launchNotReady")}
            </Alert>
            <Button
              disabled={!launcherState?.canLaunch || !wallet.isConnected || wallet.isWrongNetwork || txBusy}
              onClick={handleLaunch}
            >
              {i18n.t("launchButton")}
            </Button>
          </Card>
        )}

        {activeTab === "claim" && (
          <Card className="p-5 bg-[#111827] border border-white/10 space-y-4">
            <p className="text-sm text-white/70">{i18n.t("claimDesc")}</p>

            <label className="inline-flex cursor-pointer items-center gap-2 rounded-lg border border-white/15 bg-white/5 px-3 py-2 text-xs font-medium hover:bg-white/10">
              <Upload className="h-4 w-4" />
              <span>{i18n.t("uploadReceipt")}</span>
              <input type="file" accept=".json,application/json" className="hidden" onChange={handleUploadReceipt} />
            </label>

            <div className="space-y-1.5">
              <label className="text-xs font-medium text-white/75">{i18n.t("claimSecretLabel")}</label>
              <Input value={claimSecret} onChange={(e) => setClaimSecret(e.target.value)} placeholder="0x..." />
            </div>

            <div className="space-y-1.5">
              <label className="text-xs font-medium text-white/75">{i18n.t("claimRecipientLabel")}</label>
              <Input value={claimRecipient} onChange={(e) => setClaimRecipient(e.target.value)} placeholder="0x..." />
            </div>

            {proofStatus === "valid" && <Alert tone="success">{i18n.t("proofValid")}</Alert>}
            {proofStatus === "spent" && <Alert tone="warning">{i18n.t("proofAlreadySpent")}</Alert>}
            {proofStatus === "missing" && <Alert tone="danger">{i18n.t("proofNotFound")}</Alert>}

            <div className="flex flex-wrap gap-2">
              <Button variant="secondary" onClick={handleVerifyClaim}>
                {i18n.t("verifyProof")}
              </Button>
              <Button
                disabled={!activeLauncherAddr || !isBytes32(claimSecret) || !isAddress(claimRecipient) || !wallet.isConnected || wallet.isWrongNetwork || txBusy}
                onClick={handleClaim}
              >
                {i18n.t("claimButton")}
              </Button>
            </div>
          </Card>
        )}

        {activeTab === "refund" && (
          <Card className="p-5 bg-[#111827] border border-white/10 space-y-4">
            <p className="text-sm text-white/70">{i18n.t("refundDesc")}</p>
            {launcherState && !launcherState.canRefund && (
              <Alert tone="info">{i18n.t("refundUnavailable")}</Alert>
            )}
            <div className="space-y-1.5">
              <label className="text-xs font-medium text-white/75">{i18n.t("refundCommitmentLabel")}</label>
              <Input value={refundCommitment} onChange={(e) => setRefundCommitment(e.target.value)} placeholder="0x..." />
            </div>
            <Button
              disabled={!launcherState?.canRefund || !isBytes32(refundCommitment) || !wallet.isConnected || wallet.isWrongNetwork || txBusy}
              onClick={handleRefund}
            >
              {i18n.t("refundButton")}
            </Button>
          </Card>
        )}
      </div>
    </div>
  );
}
