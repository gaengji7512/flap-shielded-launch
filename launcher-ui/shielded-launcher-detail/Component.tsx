import { useState } from "react";

type SubmitResult = Readonly<{
  hash?: string;
  status: "success" | "pending" | "reverted" | "unverified";
}>;

type LauncherProps = {
  context: Readonly<{
    identity: { chainId: number };
    launcherAddress: string | null;
    snapshot: Readonly<{
      denomination?: string | null;
      minCommits?: string | null;
      maxCommits?: string | null;
      commitCount?: string | null;
      raisedWei?: string | null;
      saleDeadline?: string | null;
      launched?: boolean | null;
      canLaunch?: boolean | null;
      canRefund?: boolean | null;
      phase?: string | null;
      tokenAddress?: string | null;
      poolAddress?: string | null;
      tokensPerCommit?: string | null;
      claimedCount?: string | null;
    }> | null;
  }>;
  messages: Record<string, string>;
  host: Readonly<{
    available?: boolean;
    redirect?(path: string): boolean;
    submit?(req: { kind: "action"; action: "launch" }): Promise<SubmitResult>;
    checkReceipt?(hash: string): Promise<SubmitResult>;
  }>;
};

function formatWei(wei: string | null | undefined, symbol: string): string {
  if (!wei) return "-";
  const digits = wei.padStart(19, "0");
  const fraction = digits.slice(-18).replace(/0+$/, "").slice(0, 6);
  const whole = digits.slice(0, -18).replace(/^0+/, "") || "0";
  return fraction ? `${whole}.${fraction} ${symbol}` : `${whole} ${symbol}`;
}

export function Launcher({ context, messages, host }: LauncherProps) {
  const [busy, setBusy] = useState(false);
  const [txHash, setTxHash] = useState<string | null>(null);
  const [txStatus, setTxStatus] = useState<string | null>(null);
  const [redirectFailed, setRedirectFailed] = useState(false);

  const { launcherAddress, snapshot } = context;
  const nativeSymbol = context.identity.chainId === 97 ? "tBNB" : "BNB";

  const phaseNum = snapshot?.phase ? Number(snapshot.phase) : -1;
  const phaseLabel =
    phaseNum === 0
      ? messages.phaseCommitting
      : phaseNum === 1
        ? messages.phaseReady
        : phaseNum === 2
          ? messages.phaseLive
          : phaseNum === 3
            ? messages.phaseRefundable
            : messages.phaseUnknown;

  const badgeBg =
    phaseNum === 2
      ? "#14532d"
      : phaseNum === 1
        ? "#1e3a8a"
        : phaseNum === 3
          ? "#7c2d12"
          : "#374151";

  const commits = Number(snapshot?.commitCount ?? "0");
  const maxCommits = Number(snapshot?.maxCommits ?? "0");
  const pct = maxCommits > 0 ? Math.min(100, Math.round((commits / maxCommits) * 100)) : 0;

  async function handleLaunch() {
    if (!host.submit || busy) return;
    setBusy(true);
    setTxStatus(null);
    try {
      const res = await host.submit({ kind: "action", action: "launch" });
      if (res.hash) setTxHash(res.hash);
      setTxStatus(res.status);
    } catch {
      setTxStatus("reverted");
    } finally {
      setBusy(false);
    }
  }

  async function handleCheckReceipt() {
    if (!host.checkReceipt || !txHash || busy) return;
    setBusy(true);
    try {
      const res = await host.checkReceipt(txHash);
      setTxStatus(res.status);
    } finally {
      setBusy(false);
    }
  }

  function handleOpenMiniApp() {
    const dest = launcherAddress
      ? `/apps/shielded-launch?launcher=${launcherAddress}`
      : "/apps/shielded-launch";
    const ok = host.redirect?.(dest) === true;
    setRedirectFailed(!ok);
  }

  return (
    <section
      style={{
        padding: 20,
        border: "1px solid #2d333b",
        borderRadius: 12,
        background: "#0d1117",
        color: "#e6edf3",
        overflowWrap: "anywhere",
      }}
    >
      <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", gap: 12, flexWrap: "wrap" }}>
        <div>
          <h2 style={{ margin: 0, fontSize: 18 }}>{messages.title}</h2>
          <p style={{ margin: "6px 0 0", fontSize: 13, color: "#9ba3af" }}>{messages.subtitle}</p>
        </div>
        <span
          style={{
            padding: "4px 10px",
            borderRadius: 999,
            fontSize: 12,
            fontWeight: 600,
            background: badgeBg,
            color: "#ffffff",
          }}
        >
          {phaseLabel}
        </span>
      </div>

      {launcherAddress ? (
        <div style={{ marginTop: 16 }}>
          <div style={{ height: 8, background: "#1f2937", borderRadius: 999, overflow: "hidden" }}>
            <div style={{ width: `${pct}%`, height: "100%", background: "#22c55e" }} />
          </div>

          <dl style={{ display: "grid", gridTemplateColumns: "repeat(auto-fit, minmax(180px, 1fr))", gap: 12, margin: "16px 0" }}>
            <div>
              <dt style={{ fontSize: 12, color: "#9ba3af" }}>{messages.denomination}</dt>
              <dd style={{ margin: "4px 0 0", fontWeight: 600 }}>{formatWei(snapshot?.denomination, nativeSymbol)}</dd>
            </div>
            <div>
              <dt style={{ fontSize: 12, color: "#9ba3af" }}>{messages.commitsProgress}</dt>
              <dd style={{ margin: "4px 0 0", fontWeight: 600 }}>
                {snapshot?.commitCount ?? "0"} / {snapshot?.maxCommits ?? "-"} ({messages.softcapLabel}: {snapshot?.minCommits ?? "-"})
              </dd>
            </div>
            <div>
              <dt style={{ fontSize: 12, color: "#9ba3af" }}>{messages.raised}</dt>
              <dd style={{ margin: "4px 0 0", fontWeight: 600 }}>{formatWei(snapshot?.raisedWei, nativeSymbol)}</dd>
            </div>
            {snapshot?.launched === true && (
              <div>
                <dt style={{ fontSize: 12, color: "#9ba3af" }}>{messages.claimedProgress}</dt>
                <dd style={{ margin: "4px 0 0", fontWeight: 600 }}>
                  {snapshot?.claimedCount ?? "0"} / {snapshot?.commitCount ?? "0"}
                </dd>
              </div>
            )}
          </dl>

          <dl style={{ display: "grid", gap: 6, margin: "12px 0", fontSize: 12 }}>
            <div>
              <dt style={{ color: "#9ba3af" }}>{messages.launcherAddress}</dt>
              <dd style={{ margin: 0 }}><code>{launcherAddress}</code></dd>
            </div>
            {snapshot?.tokenAddress && (
              <div>
                <dt style={{ color: "#9ba3af" }}>{messages.tokenAddress}</dt>
                <dd style={{ margin: 0 }}><code>{snapshot.tokenAddress}</code></dd>
              </div>
            )}
            {snapshot?.poolAddress && (
              <div>
                <dt style={{ color: "#9ba3af" }}>{messages.poolAddress}</dt>
                <dd style={{ margin: 0 }}><code>{snapshot.poolAddress}</code></dd>
              </div>
            )}
          </dl>
        </div>
      ) : (
        <p role="status" style={{ marginTop: 16, color: "#9ba3af" }}>{messages.noInstance}</p>
      )}

      <div style={{ display: "flex", gap: 10, flexWrap: "wrap", marginTop: 16 }}>
        {snapshot?.canLaunch === true && host.available && host.submit && (
          <button
            type="button"
            disabled={busy}
            onClick={handleLaunch}
            style={{
              minHeight: 44,
              padding: "0 16px",
              borderRadius: 8,
              border: "none",
              background: "#22c55e",
              color: "#052e16",
              fontWeight: 700,
              cursor: busy ? "not-allowed" : "pointer",
            }}
          >
            {busy ? messages.launching : messages.launchButton}
          </button>
        )}

        {txHash && (txStatus === "pending" || txStatus === "unverified") && host.checkReceipt && (
          <button
            type="button"
            disabled={busy}
            onClick={handleCheckReceipt}
            style={{ minHeight: 44, padding: "0 14px", borderRadius: 8, border: "1px solid #484f58", background: "transparent", color: "#e6edf3" }}
          >
            {messages.checkReceipt}
          </button>
        )}

        {host.redirect && (
          <button
            type="button"
            onClick={handleOpenMiniApp}
            style={{
              minHeight: 44,
              padding: "0 16px",
              borderRadius: 8,
              border: "1px solid #38bdf8",
              background: "#0c4a6e",
              color: "#e0f2fe",
              fontWeight: 600,
              cursor: "pointer",
            }}
          >
            {messages.openMiniApp}
          </button>
        )}
      </div>

      {txStatus === "success" && <p role="status" style={{ marginTop: 12, color: "#4ade80" }}>{messages.txSuccess}</p>}
      {(txStatus === "pending" || txStatus === "unverified") && <p role="status" style={{ marginTop: 12, color: "#facc15" }}>{messages.txPending}</p>}
      {txStatus === "reverted" && <p role="status" style={{ marginTop: 12, color: "#f87171" }}>{messages.txReverted}</p>}

      <p style={{ marginTop: 12, fontSize: 12, color: "#9ba3af" }}>{messages.miniAppHint}</p>
      {redirectFailed && <p role="status" style={{ marginTop: 8, fontSize: 12, color: "#fbbf24" }}>{messages.redirectUnavailable}</p>}
    </section>
  );
}
