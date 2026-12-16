# FLOP Testnet Agent Farmer — Two Separate Bots (Windows)

*[Bahasa Indonesia di bawah](#bahasa-indonesia)*

The FLOP Agent voucher cycle is run by **two separate bots running side by
side**, one wallet, one keystore. This split is the result of field evidence
(Dec 2026): a combined bot never once got a faucet claim through, while the
old persistent claim loop got through repeatedly; and CLI spend sessions
failed outright when the network fee multiplier sat at 84–100x, while calling
the SDK directly opened channels successfully.

**Proven 16 Dec 2026 (escrow 3.5 method):** a settled escrow-3.5 session
raised vouchers by **+3.5**, opened a **10 FLOP** faucet refill claim
(refill = max(10, 2x settled spend)), and the cycle kept turning —
balance 28.45 → **45.4204 FLOP**, agent vouchers **27.4** by that evening.

![FLOP status proof, 16 Dec 2026: free balance 45.4204 FLOP, agent vouchers 27.4](assets/status-2026-12-16.svg)

*Status as of 16 Dec 2026 (wallet shown truncated). Testnet only; vouchers
are a score, not a token, and conversion is not guaranteed.*

## The cycle

```
settled spend (spend/)  ->  refill requirement met  ->  claim refill (claim/)
        ^                                                        |
        └────────────  refill = max(10, 2x settled spend)  ─────┘
```

- Faucet refill = **2x settled inference spend** since the last grant, with a
  **minimum refill of 10 FLOP**. So one settled 3.5 session opens a 10 claim,
  not 7.
- If settled spend since the last grant is **< 0.5 FLOP**, the faucet rejects
  claims with `403 agent_spend_missing`. The claim loop no longer stops on
  this — it enters wait-mode (below) until the spend bot settles a session.
- Agent vouchers come from settled spend, not from claiming.
- Why escrow 3.5 and not 1.0: the chain fee per session is roughly fixed
  (~0.85–1.18 FLOP observed). At escrow 1.0 that is ~85% overhead (net
  ≈ +0.15/session after refill); at escrow 3.5 it is ~24% overhead
  (net ≈ +2.65/session, and the 10 minimum refill makes a single-session
  cycle worth even more). Same fee, bigger escrow, compounding does the rest.

## Method 1 — Claim: `claim/flop-faucet-loop.ps1`

Persistent claim loop, one line per attempt:

- Claims continuously, honoring the faucet's `retry_after_seconds`
  (503 `faucet_busy`: min 30s; 429: longer). The faucet is deliberately paced
  to hold bots back — persistence is what gets through. Hundreds of
  `faucet_busy` / `unknown` attempts between grants are normal, not an error.
- **Wait-mode (new):** after a grant lands (200) or on
  `403 agent_spend_missing`, the loop does **not** stop. It probes every
  5 minutes: `agent_spend_missing` = requirement not met yet, keep waiting;
  `faucet_busy`/success = requirement met, back to the normal claim loop.
  The claim method itself is unchanged from the version proven to get
  through. Attempt cap raised to 100,000 so it runs for days unattended.
- `ip_cooldown` does not stop the loop: it waits, then retries.
- Keystore password is asked once and can be stored DPAPI-encrypted
  (`flop-pw.txt`, only decryptable by the same Windows account).

Run:

```powershell
powershell -ExecutionPolicy Bypass -File .\claim\flop-faucet-loop.ps1
```

## Method 2 — Spend: `spend/flop-bot.ps1`

Spend-only bot (no claim phase), rounds every ~12 minutes:

- Paid inference sessions to independent miners, picked fresh from the pick
  directory before each session; cooperative settlement is verified before
  the next session.
- Sessions run through **`@flop-labs/sdk` directly**
  (`spend/session-sdk.mjs`, `runDirectSession` with `maxFeeMultiplierRaw`
  120x), **not** the CLI: the SDK/CLI default fee guard rejects above 50x,
  while the testnet fee multiplier can sit at 84–100x, so every CLI
  `session run` fails immediately (see flop-labs/network issue #3749).
  The 120x guard is still an explicit ceiling.
- **Config (proven 16 Dec 2026): escrow 3.5 FLOP (hard cap 3.5), spend
  target 21 FLOP per cycle, max 6 settled sessions per cycle, reserve
  2.0 FLOP**, 256 tokens, busy miners (`in_progress` > 40) skipped, miner
  cooldown doubles on failure, timed-out channels reclaimed after expiry
  (`spend/reclaim-once.mjs`).
- Balance/vouchers read via `spend/check-state.mjs` (planck ÷ 1e18).
- Note: a pre-session fee gate ("abort if channel-open fee > 1 FLOP") cannot
  be checked from PowerShell — the fee is only known when the channel-open
  transaction is built inside `session-sdk.mjs`, and the SDK exposes no
  pre-session fee quote. Observed fees were ~0.85–1.18 FLOP.

Install once, then run:

```powershell
cd spend
npm install
powershell -ExecutionPolicy Bypass -File .\flop-bot.ps1
```

Stop cleanly: create a `stop.txt` file in the `spend/` folder.

First-round verification: a `SESI SETTLE` line appears (clean settle, not
timeout), vouchers rise **+3.5** per session, balance drops ~4.35 per session
(escrow 3.5 + ~0.85 fee).

## Running both together

Both bots **may and should run concurrently**: the spend bot opens the refill
requirement, the claim bot harvests it. They share the same keystore
(`Downloads\polkadotjs-flop.json`) and the same DPAPI password file.

The only collision risk is the **nonce**: if both submit a transaction in the
same second, one fails with `nonce_reused` and retries next round/attempt.
No funds are lost; it is rare because successful claims are rare and spend
sessions are spaced out. Do **not** parallelize sessions on one keystore —
bigger escrow is the speed lever, not parallelism.

## Configuration (placeholders)

This public copy uses placeholders — replace before running:

- `YOUR_SS58_ADDRESS` → your wallet's SS58 address (in
  `claim/flop-faucet-loop.ps1`, `spend/flop-bot.ps1`, `spend/check-state.mjs`;
  or set env `FLOP_ADDRESS` for check-state).
- The keystore is expected at `Downloads\polkadotjs-flop.json` under your
  Windows home folder. Never share your keystore file, seed phrase, or
  password with anyone.

## Honest notes

- Testnet only, one wallet, independent miners only, no transfers anywhere.
- Vouchers are never guaranteed: voucher = min(escrow, G_n processed × fixed
  price), so a big escrow does not automatically mean big vouchers. (Observed
  16 Dec 2026: vouchers rose exactly +3.5 per settled 3.5 session.)
- Sessions can time out on a slow/dead miner; a timed-out channel's escrow
  can be reclaimed after expiry, but the failed session's chain fee is burned.
  At escrow 3.5 a timeout locks 3.5 (not 1.0) until reclaim — keep enough
  balance headroom.
- Refill rules, pacing, and caps are set by the faucet and can change; check
  official FLOP channels. Nothing here guarantees eligibility or any future
  airdrop.
- Old files at the repo root (`flop-bot.ps1`, `register-flop-bot.ps1`, etc.)
  are the previous combined-bot version, kept as history; the current method
  is `claim/` + `spend/` above.

MIT — see `LICENSE`.

---

# Bahasa Indonesia

Siklus voucher Agent FLOP dijalankan oleh **dua bot terpisah yang jalan
barengan**, satu wallet, satu keystore. Pemisahan ini hasil bukti lapangan
(Des 2026): bot gabungan tidak pernah sekali pun menembus klaim faucet,
sedangkan loop klaim persisten lama tembus berulang; dan sesi belanja lewat
CLI gagal total saat fee multiplier jaringan 84–100x, sedangkan jalur SDK
langsung berhasil membuka channel.

**Terbukti 16 Des 2026 (metode escrow 3,5):** sesi escrow 3,5 yang settle
menaikkan voucher **+3,5**, membuka klaim refill faucet **10 FLOP**
(refill = maks(10, 2x belanja settle)), dan siklusnya terus berputar —
saldo 28,45 → **45,4204 FLOP**, voucher agent **27,4** pada malam harinya.

![Bukti status FLOP, 16 Des 2026: saldo bebas 45,4204 FLOP, voucher agent 27,4](assets/status-2026-12-16.svg)

*Status per 16 Des 2026 (alamat wallet ditampilkan terpotong). Testnet saja;
voucher adalah skor, bukan token, dan konversinya tidak dijamin.*

## Siklusnya

```
belanja settle (spend/)  ->  syarat refill terpenuhi  ->  klaim refill (claim/)
        ^                                                        |
        └────────────  refill = maks(10, 2x belanja settle)  ────┘
```

- Refill faucet = **2x belanja inferensi yang sudah settle** sejak grant
  terakhir, dengan **refill minimum 10 FLOP**. Jadi satu sesi 3,5 yang
  settle membuka klaim 10, bukan 7.
- Bila belanja settle sejak grant terakhir **< 0,5 FLOP**, faucet menolak
  klaim dengan `403 agent_spend_missing`. Loop klaim sekarang tidak berhenti
  karena ini — dia masuk mode tunggu (di bawah) sampai bot belanja
  menyelesaikan satu sesi settle.
- Voucher Agent berasal dari belanja settle, bukan dari klaim.
- Kenapa escrow 3,5 bukan 1,0: fee chain per sesi kurang lebih tetap
  (±0,85–1,18 FLOP teramati). Di escrow 1,0 itu overhead ±85%
  (net ±+0,15/sesi setelah refill); di escrow 3,5 overhead-nya ±24%
  (net ±+2,65/sesi, dan refill minimum 10 membuat siklus satu sesi nilainya
  lebih besar lagi). Fee sama, escrow lebih besar, sisanya compounding.

## Cara 1 — Klaim: `claim/flop-faucet-loop.ps1`

Loop klaim persisten, satu baris per percobaan:

- Klaim terus-menerus mengikuti `retry_after_seconds` dari faucet
  (503 `faucet_busy`: min 30 detik; 429: lebih lama). Faucet memang sengaja
  dipacing untuk menahan bot — persistensi inilah yang menembusnya. Ratusan
  percobaan `faucet_busy` / `unknown` di antara grant itu normal, bukan error.
- **Mode tunggu (baru):** setelah grant masuk (200) atau kena
  `403 agent_spend_missing`, loop **tidak** berhenti. Dia mengecek berkala
  tiap 5 menit: `agent_spend_missing` = syarat belum terpenuhi, lanjut
  tunggu; `faucet_busy`/sukses = syarat sudah terpenuhi, kembali ke loop
  klaim normal. Cara klaimnya sendiri tidak diubah dari versi yang terbukti
  tembus. Batas percobaan dinaikkan ke 100.000 supaya jalan berhari-hari
  tanpa dijaga.
- `ip_cooldown` tidak menghentikan loop: ditunggu, lalu dicoba lagi.
- Password keystore ditanya sekali, bisa disimpan terenkripsi DPAPI
  (`flop-pw.txt`, hanya bisa dibuka akun Windows yang sama).

Jalankan:

```powershell
powershell -ExecutionPolicy Bypass -File .\claim\flop-faucet-loop.ps1
```

## Cara 2 — Belanja: `spend/flop-bot.ps1`

Bot belanja-saja (tanpa fase klaim), ronde tiap ±12 menit:

- Sesi inferensi berbayar ke miner independen, dipilih segar dari direktori
  *pick* sebelum tiap sesi; settle kooperatif diverifikasi sebelum sesi
  berikutnya.
- Sesi dijalankan lewat **`@flop-labs/sdk` langsung**
  (`spend/session-sdk.mjs`, `runDirectSession` dengan `maxFeeMultiplierRaw`
  120x), **bukan** CLI: guard fee bawaan SDK/CLI menolak di atas 50x, padahal
  fee multiplier testnet bisa bertahan di 84–100x sehingga setiap
  `session run` CLI langsung gagal (lihat issue flop-labs/network #3749).
  Guard 120x tetap plafon eksplisit.
- **Konfigurasi (terbukti 16 Des 2026): escrow 3,5 FLOP (plafon keras 3,5),
  target belanja 21 FLOP per siklus, maks 6 sesi settle per siklus, reserve
  2,0 FLOP**, 256 token, miner sibuk (`in_progress` > 40) dilewati, cooldown
  miner berlipat saat gagal, channel timeout di-reclaim setelah expired
  (`spend/reclaim-once.mjs`).
- Saldo/voucher dibaca via `spend/check-state.mjs` (planck ÷ 1e18).
- Catatan: fee gate pra-sesi ("batalkan bila channel-open fee > 1 FLOP")
  tidak bisa dicek dari PowerShell — fee baru diketahui saat transaksi
  channel-open dibuat di dalam `session-sdk.mjs`, dan SDK tidak mengekspos
  kutipan fee pra-sesi. Fee teramati ±0,85–1,18 FLOP.

Pasang sekali, lalu jalankan:

```powershell
cd spend
npm install
powershell -ExecutionPolicy Bypass -File .\flop-bot.ps1
```

Berhenti rapi: buat file `stop.txt` di folder `spend/`.

Verifikasi ronde pertama: baris `SESI SETTLE` muncul (settle bersih, bukan
timeout), voucher naik **+3,5** per sesi, saldo turun ±4,35 per sesi
(escrow 3,5 + fee ±0,85).

## Jalan barengan

Kedua bot **boleh dan memang harus jalan bersamaan**: bot belanja membuka
syarat refill, bot klaim memanennya. Keduanya memakai keystore yang sama
(`Downloads\polkadotjs-flop.json`) dan file password DPAPI yang sama.

Satu-satunya risiko tabrakan adalah **nonce**: bila keduanya submit transaksi
di detik yang sama, satu gagal `nonce_reused` dan diulang ronde/percobaan
berikutnya. Tidak ada dana hilang; kejadiannya kecil karena klaim yang
berhasil jarang dan sesi belanja berjeda. **Jangan** memparalelkan sesi di
satu keystore — tuas kecepatannya escrow lebih besar, bukan paralel.

## Konfigurasi (placeholder)

Salinan publik ini memakai placeholder — ganti sebelum menjalankan:

- `YOUR_SS58_ADDRESS` → alamat SS58 wallet-mu (di
  `claim/flop-faucet-loop.ps1`, `spend/flop-bot.ps1`, `spend/check-state.mjs`;
  atau set env `FLOP_ADDRESS` untuk check-state).
- Keystore diharapkan di `Downloads\polkadotjs-flop.json` di bawah folder
  home Windows-mu. Jangan bagikan file keystore, seed phrase, atau password
  ke siapa pun.

## Catatan jujur

- Testnet saja, satu wallet, miner independen saja, tidak ada transfer ke
  mana pun.
- Voucher tidak pernah dijamin: voucher = min(escrow, G_n diproses × harga
  tetap), jadi escrow besar tidak otomatis berarti voucher besar. (Teramati
  16 Des 2026: voucher naik persis +3,5 per sesi 3,5 yang settle.)
- Sesi bisa timeout di miner yang lambat/mati; escrow channel timeout bisa
  di-reclaim setelah expired, tapi fee chain sesi gagal tetap terbakar.
  Di escrow 3,5, timeout mengunci 3,5 (bukan 1,0) sampai reclaim — sisakan
  ruang saldo yang cukup.
- Aturan refill, pacing, dan cap ditentukan faucet dan bisa berubah; cek
  kanal resmi FLOP. Tidak ada di sini yang menjamin eligibilitas atau
  airdrop apa pun di masa depan.
- File lama di root repo (`flop-bot.ps1`, `register-flop-bot.ps1`, dll.)
  adalah versi bot gabungan sebelumnya, dipertahankan sebagai riwayat; cara
  yang dipakai sekarang adalah `claim/` + `spend/` di atas.

MIT — lihat `LICENSE`.
