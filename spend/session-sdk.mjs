// session-sdk.mjs - SATU sesi inferensi FLOP testnet via @flop-labs/sdk
// 0.17.2 langsung (bukan CLI), dengan maxFeeMultiplierRaw 120x.
// Varian 17 Des 2026: pola koneksi mengikuti contoh resmi SDK 0.17.2
// (FlopClient.createWithKeypair + getFlopNetworkProfile testnet,
// ask.flop.finance/docs/send-to-specific-miner). via tetap "force"
// karena miner kita dari direktori pick, bukan signed offer mailbox.
// Start pertama wajib satu sesi terawasi
// (TEST_SINGLE_SESSION=1 di flop-bot.ps1).
//
// Kenapa: fee multiplier jaringan testnet lagi 84-100x, sedangkan guard
// bawaan SDK/CLI menolak di atas 50x, jadi `flop session run` selalu
// gagal sebelum mulai (issue flop-labs/network #3749). SDK menerima
// override maxFeeMultiplierRaw; CLI tidak mengeksposnya.
//
// Dipanggil oleh flop-bot.ps1 (fase belanja). Output: SATU baris JSON
// ke stdout: { reply, channel, settle_tx, cooperative, miner_paid,
// aggregate_gn } - bentuk yang sama dengan yang dibaca Parse-Settle.
// Error: JSON { error, channel? } ke stdout, exit code 1.
// Password HANYA dari environment variable (nama via --password-env).

import { readFileSync } from "node:fs";
import { Keyring } from "@polkadot/keyring";
import { cryptoWaitReady } from "@polkadot/util-crypto";
import { FlopClient, getFlopNetworkProfile, runDirectSession } from "@flop-labs/sdk";

const MAX_FEE_MULTIPLIER_RAW = 120n * 10n ** 18n; // 120x (1e18 = 1x)

function arg(name, required = true) {
  const i = process.argv.indexOf("--" + name);
  const v = i >= 0 ? process.argv[i + 1] : undefined;
  if (required && (v === undefined || v === "")) {
    throw new Error("argumen --" + name + " wajib diisi");
  }
  return v;
}

function fail(msg, channel) {
  const out = { error: String(msg) };
  if (channel) out.channel = channel;
  process.stdout.write(JSON.stringify(out) + "\n");
  process.exit(1);
}

async function main() {
  const miner = arg("miner");
  const endpoint = arg("endpoint");
  const model = arg("model");
  const escrowFlop = Number(arg("escrow"));
  const maxTokens = Number(arg("max-tokens", false) || 1024);
  const maxDuration = Number(arg("max-duration", false) || 1200);
  const keystorePath = arg("keystore");
  const passwordEnv = arg("password-env", false) || "FLOP_PW";
  const prompt = process.env.FLOP_PROMPT || arg("prompt", false) || "Hello.";
  if (!Number.isFinite(escrowFlop) || escrowFlop <= 0) throw new Error("escrow tidak valid");

  const password = process.env[passwordEnv];
  if (!password) throw new Error("env " + passwordEnv + " kosong");

  await cryptoWaitReady();
  const keystoreJson = JSON.parse(readFileSync(keystorePath, "utf8"));
  const keyring = new Keyring({ type: "sr25519", ss58Format: 42 });
  const pair = keyring.addFromJson(keystoreJson);
  pair.decodePkcs8(password);

  const { rpc, expectedGenesisHash } = getFlopNetworkProfile("testnet");
  const client = await FlopClient.createWithKeypair(rpc, pair, { expectedGenesisHash });
  try {
    const result = await runDirectSession({
      api: client.api,
      signer: pair,
      miner,
      model,
      prompt,
      maxTokens,
      maxDurationSeconds: maxDuration,
      maxFlop: BigInt(Math.round(escrowFlop * 1e6)) * 10n ** 12n,
      via: "force",
      endpoint,
      maxFeeMultiplierRaw: MAX_FEE_MULTIPLIER_RAW,
    });
    const s = result.settlement || {};
    process.stdout.write(JSON.stringify({
      reply: result.reply,
      channel: result.channelId,
      settle_tx: result.settleTx,
      cooperative: s.cooperative === true,
      miner_paid: s.minerPaid !== undefined ? s.minerPaid.toString() : null,
      aggregate_gn: s.aggregateGn !== undefined ? s.aggregateGn.toString() : null,
    }) + "\n");
  } finally {
    await client.disconnect().catch(() => {});
  }
}

main().catch((e) => fail(e && e.message ? e.message : e, e && e.channelId));
