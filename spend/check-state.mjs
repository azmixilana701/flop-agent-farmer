#!/usr/bin/env node
// check-state.mjs - read-only state check for the merged FLOP bot.
//
// Prints ONE JSON line to stdout:
//   {"ok":true,"address":"...","block":123,"freePlanck":"...","reservedPlanck":"...",
//    "freeFlop":8.9219,"reservedFlop":0,"vouchers":9.9,"vouchersSource":"flopagent-facade"|null,
//    "facadeFreeFlop":8.9219,"facadeReservedFlop":0}
// or, when the chain RPC cannot be read:
//   {"ok":false,"error":"..."}   (exit code 1)
//
// Balance method: same raw-RPC storage read as our proven
// check-balance-https.mjs (System.Account storage key via xxhash128 +
// blake2-128 concat), BUT the FLOP conversion here is hardcoded to
// planck / 1e18. The old helper divided by system_properties
// tokenDecimals (which reports 12 on this chain) and printed balances
// 1e6 times too large - that was the "939.880,92 FLOP" bug of 8 Dec.
// FLOP has 18 decimals; do not "fix" this back to tokenDecimals.
//
// Vouchers: best-effort read of the flopagent.tech community facade
// (GET /api/status?wallet=<SS58> -> vouchers.agent). Verified live on
// 10 Dec 2026: its freeFlop/vouchers matched the on-chain RPC read and
// FlopScan exactly. The previous guessed host
// (live.138-201-203-184.sslip.io/api/vouchers) turned out to be a stub
// that answers {"ok":true} to every query and never returns data.
// flopagent.tech is a THIRD-PARTY facade (not an official FLOP domain)
// and once returned 502, so ANY failure yields vouchers: null and ok
// stays true - the RPC balance below is the critical value and is never
// replaced by facade numbers. FlopScan remains the primary reference.
// See BUILD-NOTES.md ("Perbaikan pasca run pertama").

import { xxhashAsU8a, blake2AsU8a, decodeAddress } from "@polkadot/util-crypto";
import { u8aToHex, u8aConcat } from "@polkadot/util";

const ADDRESS = process.env.FLOP_ADDRESS || "YOUR_SS58_ADDRESS";
const RPC = process.env.FLOP_HTTP_RPC || "https://testnet.flop.network";
// Base URL of the community facade used ONLY for the best-effort
// voucher read (see header comment). Clear it (env FLOP_FACADE_BASE="")
// to disable the facade read entirely.
const FACADE_BASE = process.env.FLOP_FACADE_BASE || "https://flopagent.tech";
const FLOP_DECIMALS = 18n;

function planckToFlopNumber(planck) {
  // Precise to 6 decimal places without float overflow on huge planck.
  const p = BigInt(planck);
  const whole = p / 10n ** FLOP_DECIMALS;
  const frac6 = (p % 10n ** FLOP_DECIMALS) / 10n ** 12n;
  return Number(whole) + Number(frac6) / 1e6;
}

async function rpc(method, params = [], timeoutMs = 20000) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), timeoutMs);
  try {
    const r = await fetch(RPC, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
      signal: ctrl.signal,
    });
    const j = await r.json();
    if (j.error) throw new Error(JSON.stringify(j.error));
    return j.result;
  } finally {
    clearTimeout(timer);
  }
}

async function readFacade() {
  // Best-effort facade read: { vouchers, freeFlop, reservedFlop }.
  // Every field is null on ANY failure (non-200, timeout, bad JSON).
  // Timeout ~8s: the facade is slow, but it must never stall a round,
  // and it never feeds the primary balance numbers - RPC does.
  const empty = { vouchers: null, freeFlop: null, reservedFlop: null };
  if (!FACADE_BASE) return empty;
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 8000);
  try {
    const r = await fetch(`${FACADE_BASE}/api/status?wallet=${ADDRESS}`, {
      signal: ctrl.signal,
    });
    if (!r.ok) return empty;
    const j = await r.json();
    const num = (v) => {
      if (v == null) return null;
      const n = Number(v);
      return Number.isFinite(n) ? n : null;
    };
    return {
      vouchers: num(j?.vouchers?.agent),
      freeFlop: num(j?.freeFlop),
      reservedFlop: num(j?.reservedFlop),
    };
  } catch {
    return empty;
  } finally {
    clearTimeout(timer);
  }
}

async function main() {
  const pubkey = decodeAddress(ADDRESS);
  const key = u8aToHex(
    u8aConcat(
      xxhashAsU8a("System", 128),
      xxhashAsU8a("Account", 128),
      blake2AsU8a(pubkey, 128),
      pubkey
    )
  );

  const headHash = await rpc("chain_getFinalizedHead");
  const header = await rpc("chain_getHeader", [headHash]);
  const block = parseInt(header.number, 16);

  const raw = await rpc("state_getStorage", [key]);
  let free = 0n;
  let reserved = 0n;
  if (raw) {
    const buf = Buffer.from(raw.replace("0x", ""), "hex");
    // AccountInfo: nonce/consumers/providers/sufficients (4 x u32),
    // then data.free u128 @16, data.reserved u128 @32.
    free = buf.readBigUInt64LE(16) | (buf.readBigUInt64LE(24) << 64n);
    reserved = buf.readBigUInt64LE(32) | (buf.readBigUInt64LE(40) << 64n);
  }

  const facade = await readFacade();

  console.log(
    JSON.stringify({
      ok: true,
      address: ADDRESS,
      block,
      freePlanck: free.toString(),
      reservedPlanck: reserved.toString(),
      freeFlop: planckToFlopNumber(free),
      reservedFlop: planckToFlopNumber(reserved),
      vouchers: facade.vouchers,
      vouchersSource: facade.vouchers == null ? null : "flopagent-facade",
      facadeFreeFlop: facade.freeFlop,
      facadeReservedFlop: facade.reservedFlop,
    })
  );
  return 0;
}

main()
  .then((code) => process.exit(code ?? 0))
  .catch((err) => {
    console.log(
      JSON.stringify({ ok: false, error: String(err?.message || err).split("\n")[0] })
    );
    process.exit(1);
  });
