#!/usr/bin/env node
// reclaim-once.mjs - reclaim ONE stuck Flop testnet compute channel.
//
// Adapted from our proven ../reclaim/reclaim-channels.mjs (read in full
// and used live on 8 Dec 2026 to recover a 1.0 FLOP escrow via
// computeChannel.timeout). Differences vs the original:
//   - exactly ONE channel id per invocation (the bot calls it per channel)
//   - prints a final machine-readable line:  RESULT {json}
//   - keystore path from FLOP_KEYSTORE env (the bot points it at the
//     Downloads polkadotjs-flop.json); password from FLOP_PW env only.
//
// Safety rules kept from the original:
//   - only refunds escrow back to the SAME wallet (no transfers)
//   - refuses when the on-chain agent is not this keystore
//   - quotes the fee first and refuses when fee > free balance
//   - picks the call from on-chain state: Open past maxDuration ->
//     computeChannel.timeout; PendingAck past ack window ->
//     expireForceOpen; force-settled past challenge end -> finalize.
//     (Never use `flop channel finalize` for a plain Open channel -
//     wrong state, it fails and still burns the fee.)
//
// Usage:
//   node reclaim-once.mjs --dry-run <CHANNEL_ID>   (no password needed)
//   node reclaim-once.mjs <CHANNEL_ID>             (needs FLOP_PW)
//
// RESULT statuses: reclaimed | not_eligible | fee_too_high |
//                  agent_mismatch | missing | closed | error
// Exit codes: 0 = reclaimed / not_eligible / missing / closed,
//             2 = fee_too_high, 3 = agent_mismatch, 1 = error.

import { readFile } from "node:fs/promises";
import { ApiPromise, HttpProvider, WsProvider } from "@polkadot/api";
import { Keyring } from "@polkadot/keyring";
import { cryptoWaitReady } from "@polkadot/util-crypto";
import { hexToU8a } from "@polkadot/util";

const HTTP_RPC = process.env.FLOP_HTTP_RPC || "https://testnet.flop.network";
const WS_RPC = process.env.FLOP_WS_RPC || "wss://testnet.flop.network";
const FLOP = 10n ** 18n;
const ACK_WINDOW_FALLBACK = 600n;
const CHANNEL_ID_RE = /^0x[0-9a-fA-F]{64}$/;

function planckToFlopNumber(v) {
  const n = typeof v === "bigint" ? v : BigInt(v);
  const whole = n / FLOP;
  const frac6 = (n % FLOP) / 10n ** 12n;
  return Number(whole) + Number(frac6) / 1e6;
}

function planckToFlop(v) {
  const n = typeof v === "bigint" ? v : BigInt(v);
  const sign = n < 0n ? "-" : "";
  const a = n < 0n ? -n : n;
  const whole = a / FLOP;
  const frac = (a % FLOP).toString().padStart(18, "0").replace(/0+$/, "") || "0";
  return `${sign}${whole}.${frac}`;
}

function stateName(j, human) {
  if (human && typeof human.state === "string") return human.state;
  if (j && typeof j.state === "string") return j.state;
  if (j && j.state && typeof j.state === "object") {
    const k = Object.keys(j.state)[0];
    if (!k) return "unknown";
    return k.charAt(0).toUpperCase() + k.slice(1);
  }
  return "unknown";
}

async function sleep(ms) {
  await new Promise((r) => setTimeout(r, ms));
}

async function withRetry(label, fn, attempts = 5) {
  let delay = 5000;
  let last;
  for (let i = 1; i <= attempts; i++) {
    try {
      return await fn();
    } catch (err) {
      last = err;
      const msg = String(err?.message || err).split("\n")[0];
      console.error(`  ${label} failed (${i}/${attempts}): ${msg}`);
      if (i === attempts) break;
      await sleep(delay);
      delay = Math.min(delay * 2, 60000);
    }
  }
  throw last;
}

async function connectHttp() {
  const provider = new HttpProvider(HTTP_RPC);
  return ApiPromise.create({ provider, noInitWarn: true });
}

async function connectWs() {
  const timeoutMs = Number.parseInt(process.env.FLOP_RPC_TIMEOUT_MS || "120000", 10);
  const provider = new WsProvider(WS_RPC, 2_500, {}, timeoutMs);
  return ApiPromise.create({ provider, noInitWarn: true });
}

async function readKeystorePublicAddress(keystorePath) {
  const contents = await readFile(keystorePath, "utf8");
  const json = JSON.parse(contents);
  if (!json.address || typeof json.address !== "string") {
    throw new Error("keystore has no public address field");
  }
  return { address: json.address, json };
}

async function loadPair(keystorePath, expectedAddress) {
  let password = process.env.FLOP_PW;
  if (!password) throw new Error("set FLOP_PW first (live reclaim needs the keystore password)");
  await cryptoWaitReady();
  const { json } = await readKeystorePublicAddress(keystorePath);
  const keyring = new Keyring({ type: json.encoding?.content?.[1] ?? "sr25519", ss58Format: 42 });
  const pair = keyring.addFromJson(json);
  try {
    pair.decodePkcs8(password);
  } catch {
    password = "";
    throw new Error("keystore unlock failed (wrong password or damaged keystore)");
  }
  password = "";
  if (expectedAddress && pair.address !== expectedAddress) {
    throw new Error("unlocked keystore address does not match the file's public address");
  }
  return pair;
}

async function readAccount(api, address) {
  const account = await api.query.system.account(address);
  return {
    free: BigInt(account.data.free.toString()),
    reserved: BigInt(account.data.reserved.toString()),
  };
}

async function readHead(api) {
  const fin = await api.rpc.chain.getFinalizedHead();
  const header = await api.rpc.chain.getHeader(fin);
  return { block: BigInt(header.number.toString()) };
}

function extractChallengeEnd(j, human) {
  const state = j?.state;
  const inner = state && typeof state === "object" ? state[Object.keys(state)[0]] : null;
  const fromJson = inner?.challengeEnd ?? inner?.challenge_end ?? j?.challengeEnd;
  if (fromJson != null) return BigInt(fromJson.toString());
  const hs = human?.state;
  if (hs && typeof hs === "object") {
    const v = Object.values(hs)[0];
    const ce = v?.challengeEnd ?? v?.challenge_end;
    if (ce != null) return BigInt(String(ce).replace(/,/g, ""));
  }
  return null;
}

async function readChannel(api, id) {
  const raw = await api.query.computeChannel.channels(hexToU8a(id));
  const present = !(raw.isNone || raw.isEmpty);
  let authored = null;
  try {
    const a = await api.query.computeChannel.channelAuthoredOpenedAt(hexToU8a(id));
    if (a && a.isSome) authored = BigInt(a.unwrap().toString());
  } catch {
    // older metadata or missing map; ignore
  }
  if (!present) {
    return { present: false, authored, state: "missing", agent: null, escrow: null, openedAt: null, maxDuration: null, challengeEnd: null };
  }
  const ch = raw.unwrap ? raw.unwrap() : raw;
  const human = ch.toHuman ? ch.toHuman() : null;
  const j = ch.toJSON ? ch.toJSON() : null;
  const state = stateName(j, human);
  const agent = (j && j.agent) || (human && human.agent) || null;
  let escrow = null;
  try {
    const rawEscrow = j?.escrow ?? human?.escrow;
    if (typeof rawEscrow === "string" && rawEscrow.startsWith("0x")) escrow = BigInt(rawEscrow);
    else if (rawEscrow != null) escrow = BigInt(String(rawEscrow).replace(/,/g, ""));
  } catch {
    escrow = null;
  }
  let openedAt = null;
  try {
    openedAt = BigInt((j?.openedAt ?? String(human?.openedAt || "").replace(/,/g, "")).toString());
  } catch {
    openedAt = null;
  }
  let maxDuration = null;
  try {
    const sla = j?.sla || human?.sla;
    maxDuration = BigInt(String(sla.maxDuration ?? sla.max_duration).replace(/,/g, ""));
  } catch {
    maxDuration = null;
  }
  return { present: true, authored, state, agent, escrow, openedAt, maxDuration, challengeEnd: extractChallengeEnd(j, human) };
}

async function quoteCall(api, method, id, address) {
  const tx = api.tx.computeChannel[method](id);
  const info = await tx.paymentInfo(address);
  return { method, fee: BigInt(info.partialFee.toString()), tx };
}

function decide(ch, block, ackWindow) {
  const st = String(ch.state);
  if (!ch.present || /missing/i.test(st)) {
    return { call: null, eligible: false, status: "missing", reason: "channel not on chain (purged or never existed)" };
  }
  if (/closed|settled|timedout|expired|refund/i.test(st)) {
    return { call: null, eligible: false, status: "closed", reason: "already settled, refunded, or closed" };
  }
  if (/pendingack/i.test(st)) {
    const start = ch.authored ?? ch.openedAt;
    if (start != null && ackWindow > 0n) {
      const deadline = start + ackWindow;
      if (block > deadline) return { call: "expireForceOpen", eligible: true, deadline, reason: `PendingAck past ack deadline (block ${deadline})` };
      return { call: "expireForceOpen", eligible: false, deadline, reason: `PendingAck; not expired until block ${deadline}` };
    }
    return { call: null, eligible: false, reason: "PendingAck, but ack deadline could not be derived" };
  }
  if (/settl/i.test(st)) {
    const deadline = ch.challengeEnd;
    if (deadline != null && block > deadline) return { call: "finalize", eligible: true, deadline, reason: `force-settled, challenge window ended at block ${deadline}` };
    if (deadline != null) return { call: "finalize", eligible: false, deadline, reason: `force-settled; wait until block ${deadline} before finalize` };
    return { call: "finalize", eligible: false, reason: "force-settled, but challengeEnd was not readable" };
  }
  if (/^open$/i.test(st)) {
    if (ch.openedAt != null && ch.maxDuration != null) {
      const deadline = ch.openedAt + ch.maxDuration;
      if (block > deadline) return { call: "timeout", eligible: true, deadline, reason: `Open past maxDuration (timeout at block ${deadline})` };
      return { call: "timeout", eligible: false, deadline, reason: `Open; not expired until block ${deadline}` };
    }
    return { call: null, eligible: false, reason: "Open, but openedAt or maxDuration was missing" };
  }
  return { call: null, eligible: false, reason: `unhandled state ${st}; not submitting` };
}

async function submitAndWatch(api, pair, tx, method) {
  return new Promise((resolve, reject) => {
    let unsub;
    const timer = setTimeout(() => {
      try { unsub && unsub(); } catch {}
      reject(new Error(`${method} not finalized within 180s`));
    }, 180000);
    tx.signAndSend(pair, ({ status, dispatchError }) => {
      if (dispatchError) {
        let msg = dispatchError.toString();
        if (dispatchError.isModule) {
          const meta = api.registry.findMetaError(dispatchError.asModule);
          msg = `${meta.section}.${meta.name}: ${meta.docs.join(" ")}`.trim();
        }
        clearTimeout(timer);
        try { unsub && unsub(); } catch {}
        reject(new Error(msg));
        return;
      }
      if (status.isFinalized) {
        clearTimeout(timer);
        try { unsub && unsub(); } catch {}
        resolve({ status: "finalized" });
      }
    }).then((u) => { unsub = u; }).catch((err) => {
      clearTimeout(timer);
      reject(err);
    });
  });
}

function emitResult(obj, exitCode) {
  console.log(`RESULT ${JSON.stringify(obj)}`);
  return exitCode;
}

async function main() {
  const argv = process.argv.slice(2);
  const dryRun = argv.includes("--dry-run") || argv.includes("--status");
  const ids = argv.filter((a) => !a.startsWith("-"));
  if (ids.length !== 1 || !CHANNEL_ID_RE.test(ids[0])) {
    console.error("usage: node reclaim-once.mjs [--dry-run] <CHANNEL_ID>");
    return emitResult({ status: "error", reason: "bad arguments" }, 1);
  }
  const id = ids[0].toLowerCase();
  const keystore = process.env.FLOP_KEYSTORE || "wallet.json";
  const { address } = await readKeystorePublicAddress(keystore);

  const api = await withRetry("RPC connect", connectHttp);
  try {
    const head = await withRetry("finalized head", () => readHead(api));
    const acct = await withRetry("balance", () => readAccount(api, address));
    const ackWindow = (() => {
      try {
        const c = api.consts.computeChannel;
        const v = c.ackWindow ?? c.forceOpenAckBlocks ?? c.ackWindowBlocks;
        return v != null ? BigInt(v.toString()) : ACK_WINDOW_FALLBACK;
      } catch {
        return ACK_WINDOW_FALLBACK;
      }
    })();

    const ch = await withRetry("channel read", () => readChannel(api, id));
    const decision = decide(ch, head.block, ackWindow);

    console.log(`channel ${id}`);
    console.log(`  state: ${ch.state}   finalized block: ${head.block}`);
    console.log(`  escrow: ${ch.escrow != null ? planckToFlop(ch.escrow) : "?"} FLOP   wallet free: ${planckToFlop(acct.free)} FLOP`);
    console.log(`  decision: ${decision.reason}`);

    const base = {
      channel: id,
      state: ch.state,
      call: decision.call || null,
      eligible: !!decision.eligible,
      escrowFlop: ch.escrow != null ? planckToFlopNumber(ch.escrow) : null,
      freeBefore: planckToFlopNumber(acct.free),
      feeFlop: null,
      freeAfter: null,
      reason: decision.reason,
    };

    if (decision.status === "missing") return emitResult({ ...base, status: "missing" }, 0);
    if (decision.status === "closed") return emitResult({ ...base, status: "closed" }, 0);

    if (ch.present && ch.agent && ch.agent !== address) {
      return emitResult({ ...base, status: "agent_mismatch", reason: "on-chain agent is not this keystore; refusing" }, 3);
    }
    if (!decision.eligible || !decision.call) {
      return emitResult({ ...base, status: "not_eligible" }, 0);
    }

    const q = await withRetry("fee quote", () => quoteCall(api, decision.call, id, address));
    base.feeFlop = planckToFlopNumber(q.fee);
    console.log(`  call: computeChannel.${decision.call}   fee quote: ${planckToFlop(q.fee)} FLOP`);

    if (q.fee > acct.free) {
      return emitResult({ ...base, status: "fee_too_high", reason: "fee quote is higher than free balance; refusing" }, 2);
    }
    if (dryRun) {
      return emitResult({ ...base, status: "eligible_dry_run", reason: "dry-run: eligible, would submit computeChannel." + decision.call }, 0);
    }

    const pair = await loadPair(keystore, address);
    let ws;
    try {
      ws = await withRetry("WSS connect", connectWs);
      // Re-read fresh state over WSS before submitting (same discipline as the original).
      const fresh = await withRetry("re-read channel", () => readChannel(ws, id));
      const head2 = await readHead(ws);
      const d2 = decide(fresh, head2.block, ackWindow);
      if (!d2.eligible || !d2.call) {
        return emitResult({ ...base, status: "not_eligible", reason: `fresh re-read: ${d2.reason}` }, 0);
      }
      if (fresh.agent !== address) {
        return emitResult({ ...base, status: "agent_mismatch", reason: "fresh re-read: agent is not this keystore" }, 3);
      }
      const q2 = await withRetry("fee quote (fresh)", () => quoteCall(ws, d2.call, id, address));
      const bal2 = await readAccount(ws, address);
      base.feeFlop = planckToFlopNumber(q2.fee);
      if (q2.fee > bal2.free) {
        return emitResult({ ...base, status: "fee_too_high", reason: "fresh fee quote is higher than free balance; refusing" }, 2);
      }
      console.log(`  submitting computeChannel.${d2.call} ...`);
      await submitAndWatch(ws, pair, q2.tx, d2.call);
      const after = await readAccount(ws, address);
      base.freeAfter = planckToFlopNumber(after.free);
      console.log(`  finalized. wallet free now: ${planckToFlop(after.free)} FLOP`);
      return emitResult({ ...base, status: "reclaimed", call: d2.call }, 0);
    } finally {
      try { if (ws) await ws.disconnect(); } catch {}
    }
  } finally {
    try { await api.disconnect(); } catch {}
  }
}

main()
  .then((code) => process.exit(code ?? 0))
  .catch((err) => {
    console.log(`RESULT ${JSON.stringify({ status: "error", reason: String(err?.message || err).split("\n")[0] })}`);
    process.exit(1);
  });
