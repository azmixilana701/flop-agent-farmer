# FLOP Testnet Agent Farmer — Two Separate Bots (Windows)

*[Bahasa Indonesia di bawah](#bahasa-indonesia)*

The FLOP Agent voucher cycle is run by **two separate bots running side by
side**, one wallet, one keystore. This split is the result of field evidence
(Dec 2026): a combined bot never once got a faucet claim through, while the
old persistent claim loop got through repeatedly; and CLI spend sessions
failed outright when the network fee multiplier sat at 84–100x, while calling
the SDK directly opened channels successfully.

## ⚠️ Status update — 17 Dec 2026 (read this first)

The testnet runtime upgraded (1014057, announced as upgrade 1.14.57) and
**the voucher math changed under us**:

- **Channel-open fee collapsed to ~0.05 FLOP** (was ~0.85–1.18). The same
  transaction now costs >95% less.
- **Vouchers per settled session collapsed to `G_n × 2e-8`** — practically
  zero, regardless of escrow size. Our agent vouchers have been **flat at
  34.4** since the upgrade, even though sessions still settle and miners
  still get paid. Whether this is intentional or a regression is an open
  question to the team: [flop-labs/network#3888](https://github.com/flop-labs/network/issues/3888)
  (unanswered as of 17 Dec 2026).
- **The faucet is open again** after a `low_balance` stretch; held-back
  refill claims landed at once. Our balance: 24.95 → **59.95 FLOP**,
  vouchers still **34.4**.

**The old escrow-3.5 method below is no longer recommended** until the
voucher rule is officially clarified. It was proven on 16 Dec 2026 (settled
3.5 session → vouchers +3.5 → 10 FLOP refill, balance 28.45 → 45.42 that
day), but under the current rate a big escrow buys no extra vouchers — it
just locks more balance per session. The spend bot in this repo is now the
**17 Dec variant**: small escrow, long prompt, 1024 tokens, small spend
target — it keeps the refill cycle cheap while the voucher rule is unclear.
It is **not** a voucher machine at the current rate (1024 tokens ≈ 0.0004
vouchers); nobody's is, until the team answers.

![FLOP status proof, 16 Dec 2026: free balance 45.4204 FLOP, agent vouchers 27.4](assets/status-2026-12-16.svg)

*Historical proof from 16 Dec 2026, before the runtime upgrade (wallet shown
truncated). Testnet only; vouchers are a score, not a token, and conversion
is not guaranteed.*

## The cycle

```
settled spend (spend/)  ->  refill requirement met  ->  claim refill (claim/)
        ^                                                        |
        └────────────  refill = max(10, 2x settled spend)  ─────┘
```

- Faucet refill = **2x settled inference spend** since the last grant, with a
  **minimum refill of 10 FLOP**. One settled session whose miner payment is
  ≥ 0.425 FLOP already opens the 10 minimum claim.
- If settled spend since the last grant is too small, the faucet rejects
  claims with `403 agent_spend_missing`. The claim loop no longer stops on
  this — it enters wait-mode (below) until the spend bot settles a session.
- Agent vouchers come from settled spend, not from claiming — but see the
  status update above: at the current `G_n × 2e-8` rate they barely move.
- Why small escrow now: the old reason for escrow 3.5 was fee overhead
  (~0.85–1.18 FLOP fixed fee per session). That fee is now ~0.05, and
  vouchers no longer scale with escrow, so the efficient session is the
  smallest escrow the miner accepts (pick directory minimum was 0.8 FLOP
  on 17 Dec), with compute (long prompt + 1024 output tokens) doing whatever
  voucher work is currently possible.

## Method 1 — Claim: `claim/flop-faucet-loop.ps1`

Persistent claim loop, one line per attempt (unchanged):

- Claims continuously, honoring the faucet's `retry_after_seconds`
  (503 `faucet_busy`: min 30s; 429: longer). The faucet is deliberately paced
  to hold bots back — persistence is what gets through. Hundreds of
  `faucet_busy` / `unknown` attempts between grants are normal, not an error.
- **Wait-mode:** after a grant lands (200) or on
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

## Method 2 — Spend: `spend/flop-bot.ps1` (17 Dec 2026 variant)

Spend-only bot (no claim phase), rounds every ~12 minutes:

- Paid inference sessions to independent miners, picked fresh from the pick
  directory before each session; cooperative settlement is verified before
  the next session.
- Sessions run through **`@flop-labs/sdk` 0.17.2 directly**
  (`spend/session-sdk.mjs`, `runDirectSession` with `maxFeeMultiplierRaw`
  120x), **not** the CLI: the SDK/CLI default fee guard rejects above 50x,
  while the testnet fee multiplier has sat at 84–100x (see
  flop-labs/network issue #3749). The 120x guard is still an explicit
  ceiling. Connection pattern follows the official SDK 0.17.2 example
  (`FlopClient.createWithKeypair` + testnet network profile).
- **Config (17 Dec 2026): escrow 0.8 FLOP (hard cap 1.0), spend target
  1.6 FLOP per cycle, max 2 settled sessions per cycle, reserve 2.0 FLOP,
  1024 tokens, long structured prompt**, 15-minute session timeout (miner
  responses now take ~4 minutes), busy miners (`in_progress` > 40) skipped,
  miner cooldown doubles on failure, timed-out channels reclaimed after
  expiry (`spend/reclaim-once.mjs`). The small target means the bot stops
  spending and waits for the grant instead of draining balance while the
  faucet is stuck.
- **First start is one supervised test session:** the bot ships with
  `TEST_SINGLE_SESSION = 1` — it runs exactly one session, then stops
  cleanly. Check the log (clean settle? vouchers moved? refill claim
  opened?) before setting it to `0` for full operation.
- Balance/vouchers read via `spend/check-state.mjs` (planck ÷ 1e18).

Install once, then run:

```powershell
cd spend
npm install
powershell -ExecutionPolicy Bypass -File .\flop-bot.ps1
```

Stop cleanly: create a `stop.txt` file in the `spend/` folder.

First-round verification: a `SESI SETTLE` line appears (clean settle, not
timeout), balance drops ~0.85 per session (escrow 0.8 + ~0.05 fee), and the
claim loop's next refill opens. Do **not** expect vouchers to jump at the
current rate — that is the open question in issue #3888, not a bot fault.

## Running both together

Both bots **may and should run concurrently**: the spend bot opens the refill
requirement, the claim bot harvests it. They share the same keystore
(`Downloads\polkadotjs-flop.json`) and the same DPAPI password file.

The only collision risk is the **nonce**: if both submit a transaction in the
same second, one fails with `nonce_reused` and retries next round/attempt.
No funds are lost; it is rare because successful claims are rare and spend
sessions are spaced out. Do **not** parallelize sessions on one keystore.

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
- Vouchers are never guaranteed. The announced formula was
  `min(escrow, G_n processed × fixed price)`; since runtime 1014057 the
  observed issuance is `G_n × 2e-8` per session (agent side), which makes
  escrow size irrelevant and vouchers near-zero until the team clarifies
  (issue #3888). The escrow-3.5 numbers in this repo's history were real
  on 16 Dec 2026 and are **not** a promise they still work.
- Sessions can time out on a slow/dead miner; a timed-out channel's escrow
  can be reclaimed after expiry, but the failed session's chain fee is burned.
  At escrow 0.8 a timeout locks 0.8 until reclaim.
- Refill rules, pacing, fees, and caps are set by the network/faucet and can
  change without notice — check official FLOP channels. Nothing here
  guarantees eligibility or any future airdrop.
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

## ⚠️ Update status — 17 Des 2026 (baca ini dulu)

Runtime testnet naik versi (1014057, diumumkan sebagai upgrade 1.14.57) dan
**hitungan voucher berubah di tengah jalan**:

- **Fee buka channel runtuh ke ±0,05 FLOP** (sebelumnya ±0,85–1,18).
  Transaksi yang sama sekarang >95% lebih murah.
- **Voucher per sesi settle runtuh jadi `G_n × 2e-8`** — praktis nol, berapa
  pun escrow-nya. Voucher agent kami **flat di 34,4** sejak upgrade, padahal
  sesi tetap settle dan miner tetap dibayar. Ini disengaja atau bug masih
  jadi pertanyaan terbuka ke tim:
  [flop-labs/network#3888](https://github.com/flop-labs/network/issues/3888)
  (belum dijawab per 17 Des 2026).
- **Faucet open lagi** setelah sempat `low_balance`; klaim refill yang
  tertahan cair sekaligus. Saldo kami: 24,95 → **59,95 FLOP**, voucher tetap
  **34,4**.

**Metode escrow 3,5 lama di bawah tidak lagi direkomendasikan** sampai aturan
voucher jelas resmi. Metode itu terbukti 16 Des 2026 (sesi 3,5 settle →
voucher +3,5 → refill 10 FLOP, saldo 28,45 → 45,42 hari itu), tapi di rate
sekarang escrow besar tidak membeli voucher tambahan — cuma mengunci saldo
lebih banyak per sesi. Bot belanja di repo ini sekarang **varian 17 Des**:
escrow kecil, prompt panjang, token 1024, target belanja kecil — menjaga
siklus refill tetap murah selama aturan voucher belum jelas. Ini **bukan**
mesin voucher di rate sekarang (1024 token ≈ 0,0004 voucher); tidak ada yang
bisa, sampai tim menjawab.

![Bukti status FLOP, 16 Des 2026: saldo bebas 45,4204 FLOP, voucher agent 27,4](assets/status-2026-12-16.svg)

*Bukti historis 16 Des 2026, sebelum upgrade runtime (alamat wallet
ditampilkan terpotong). Testnet saja; voucher adalah skor, bukan token, dan
konversinya tidak dijamin.*

## Siklusnya

```
belanja settle (spend/)  ->  syarat refill terpenuhi  ->  klaim refill (claim/)
        ^                                                        |
        └────────────  refill = maks(10, 2x belanja settle)  ────┘
```

- Refill faucet = **2x belanja inferensi yang sudah settle** sejak grant
  terakhir, dengan **refill minimum 10 FLOP**. Satu sesi settle dengan
  pembayaran miner ≥ 0,425 FLOP sudah membuka klaim minimum 10 itu.
- Bila belanja settle sejak grant terakhir terlalu kecil, faucet menolak
  klaim dengan `403 agent_spend_missing`. Loop klaim sekarang tidak berhenti
  karena ini — dia masuk mode tunggu (di bawah) sampai bot belanja
  menyelesaikan satu sesi settle.
- Voucher Agent berasal dari belanja settle, bukan dari klaim — tapi lihat
  update status di atas: di rate `G_n × 2e-8` sekarang voucher nyaris tidak
  bergerak.
- Kenapa escrow kecil sekarang: alasan lama escrow 3,5 adalah overhead fee
  (fee tetap ±0,85–1,18 FLOP per sesi). Fee itu sekarang ±0,05, dan voucher
  tidak lagi naik mengikuti escrow, jadi sesi paling efisien adalah escrow
  terkecil yang diterima miner (minimum direktori pick 0,8 FLOP pada 17 Des),
  dengan komputasi (prompt panjang + token output 1024) mengerjakan apa pun
  yang saat ini bisa dikerjakan untuk voucher.

## Cara 1 — Klaim: `claim/flop-faucet-loop.ps1`

Loop klaim persisten, satu baris per percobaan (tidak berubah):

- Klaim terus-menerus mengikuti `retry_after_seconds` dari faucet
  (503 `faucet_busy`: min 30 detik; 429: lebih lama). Faucet memang sengaja
  dipacing untuk menahan bot — persistensi inilah yang menembusnya. Ratusan
  percobaan `faucet_busy` / `unknown` di antara grant itu normal, bukan error.
- **Mode tunggu:** setelah grant masuk (200) atau kena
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

## Cara 2 — Belanja: `spend/flop-bot.ps1` (varian 17 Des 2026)

Bot belanja-saja (tanpa fase klaim), ronde tiap ±12 menit:

- Sesi inferensi berbayar ke miner independen, dipilih segar dari direktori
  *pick* sebelum tiap sesi; settle kooperatif diverifikasi sebelum sesi
  berikutnya.
- Sesi dijalankan lewat **`@flop-labs/sdk` 0.17.2 langsung**
  (`spend/session-sdk.mjs`, `runDirectSession` dengan `maxFeeMultiplierRaw`
  120x), **bukan** CLI: guard fee bawaan SDK/CLI menolak di atas 50x, padahal
  fee multiplier testnet pernah bertahan di 84–100x (lihat issue
  flop-labs/network #3749). Guard 120x tetap plafon eksplisit. Pola koneksi
  mengikuti contoh resmi SDK 0.17.2 (`FlopClient.createWithKeypair` + profil
  jaringan testnet).
- **Konfigurasi (17 Des 2026): escrow 0,8 FLOP (plafon keras 1,0), target
  belanja 1,6 FLOP per siklus, maks 2 sesi settle per siklus, reserve
  2,0 FLOP, token 1024, prompt panjang terstruktur**, timeout sesi 15 menit
  (respons miner kini ±4 menit), miner sibuk (`in_progress` > 40) dilewati,
  cooldown miner berlipat saat gagal, channel timeout di-reclaim setelah
  expired (`spend/reclaim-once.mjs`). Target kecil artinya bot berhenti
  belanja dan menunggu grant, bukan menggerus saldo selama faucet macet.
- **Start pertama satu sesi uji terawasi:** bot dikirim dengan
  `TEST_SINGLE_SESSION = 1` — menjalankan tepat satu sesi, lalu berhenti
  rapi sendiri. Cek log-nya (settle bersih? voucher bergerak? klaim refill
  terbuka?) sebelum mengubahnya ke `0` untuk jalan penuh.
- Saldo/voucher dibaca via `spend/check-state.mjs` (planck ÷ 1e18).

Pasang sekali, lalu jalankan:

```powershell
cd spend
npm install
powershell -ExecutionPolicy Bypass -File .\flop-bot.ps1
```

Berhenti rapi: buat file `stop.txt` di folder `spend/`.

Verifikasi ronde pertama: baris `SESI SETTLE` muncul (settle bersih, bukan
timeout), saldo turun ±0,85 per sesi (escrow 0,8 + fee ±0,05), dan refill
berikutnya di loop klaim terbuka. **Jangan** berharap voucher melonjak di
rate sekarang — itu pertanyaan terbuka di issue #3888, bukan kesalahan bot.

## Jalan barengan

Kedua bot **boleh dan memang harus jalan bersamaan**: bot belanja membuka
syarat refill, bot klaim memanennya. Keduanya memakai keystore yang sama
(`Downloads\polkadotjs-flop.json`) dan file password DPAPI yang sama.

Satu-satunya risiko tabrakan adalah **nonce**: bila keduanya submit transaksi
di detik yang sama, satu gagal `nonce_reused` dan diulang ronde/percobaan
berikutnya. Tidak ada dana hilang; kejadiannya kecil karena klaim yang
berhasil jarang dan sesi belanja berjeda. **Jangan** memparalelkan sesi di
satu keystore.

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
- Voucher tidak pernah dijamin. Rumus yang diumumkan adalah
  `min(escrow, G_n diproses × harga tetap)`; sejak runtime 1014057 issuance
  yang teramati adalah `G_n × 2e-8` per sesi (sisi agent), yang membuat
  ukuran escrow tidak relevan dan voucher nyaris nol sampai tim
  mengklarifikasi (issue #3888). Angka escrow 3,5 di riwayat repo ini nyata
  pada 16 Des 2026 dan **bukan** janji masih bekerja.
- Sesi bisa timeout di miner yang lambat/mati; escrow channel timeout bisa
  di-reclaim setelah expired, tapi fee chain sesi gagal tetap terbakar.
  Di escrow 0,8, timeout mengunci 0,8 sampai reclaim.
- Aturan refill, pacing, fee, dan cap ditentukan jaringan/faucet dan bisa
  berubah tanpa pemberitahuan; cek kanal resmi FLOP. Tidak ada di sini yang
  menjamin eligibilitas atau airdrop apa pun di masa depan.
- File lama di root repo (`flop-bot.ps1`, `register-flop-bot.ps1`, dll.)
  adalah versi bot gabungan sebelumnya, dipertahankan sebagai riwayat; cara
  yang dipakai sekarang adalah `claim/` + `spend/` di atas.

MIT — lihat `LICENSE`.
