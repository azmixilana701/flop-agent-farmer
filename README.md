# FLOP Testnet Agent — Dua Cara Terpisah (Windows)

Siklus voucher Agent FLOP dijalankan oleh **dua bot terpisah yang jalan barengan**,
satu wallet, satu keystore. Pemisahan ini hasil bukti lapangan (Des 2026): bot
gabungan tidak pernah sekali pun menembus klaim faucet, sedangkan loop klaim
persisten lama tembus berulang; dan sesi belanja lewat CLI gagal total saat fee
multiplier jaringan 84–100x, sedangkan jalur SDK langsung berhasil membuka channel.

## Siklusnya

```
belanja settle (spend/)  ->  syarat refill terpenuhi  ->  klaim refill (claim/)
        ^                                                        |
        └────────────  refill = 2x belanja settle  ──────────────┘
```

- Refill faucet = **2x belanja inferensi yang sudah settle** sejak grant terakhir.
- Bila belanja settle sejak grant terakhir **< 0,5 FLOP**, faucet menolak klaim
  dengan `403 agent_spend_missing` — loop klaim berhenti sendiri; belanja dulu,
  baru klaim lagi.
- Voucher Agent berasal dari belanja settle, bukan dari klaim.

## Cara 1 — Klaim: `claim/flop-faucet-loop.ps1`

Loop klaim persisten gaya ringkas (satu baris per percobaan):

- Klaim terus-menerus mengikuti `retry_after_seconds` dari faucet
  (503 `faucet_busy`: min 30 detik; 429: lebih lama). Faucet memang sengaja
  dipacing untuk menahan bot — persistensi inilah yang menembusnya.
- Berhenti sendiri saat grant masuk (200) atau `403 agent_spend_missing`.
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
  *pick* sebelum tiap sesi; settle kooperatif diverifikasi sebelum sesi berikutnya.
- Sesi dijalankan lewat **`@flop-labs/sdk` langsung** (`spend/session-sdk.mjs`,
  `runDirectSession` dengan `maxFeeMultiplierRaw` 120x), **bukan** CLI:
  guard fee bawaan SDK/CLI menolak di atas 50x, padahal fee multiplier testnet
  bisa bertahan di 84–100x sehingga setiap `session run` CLI langsung gagal
  (lihat issue flop-labs/network #3749). Guard 120x tetap plafon eksplisit.
- Escrow 1,0 FLOP, target belanja 9,0, 256 token, miner sibuk
  (`in_progress` > 40) dilewati, cooldown miner berlipat saat gagal,
  channel timeout di-reclaim setelah expired (`spend/reclaim-once.mjs`).
- Saldo/voucher dibaca via `spend/check-state.mjs` (planck ÷ 1e18).

Pasang sekali, lalu jalankan:

```powershell
cd spend
npm install
powershell -ExecutionPolicy Bypass -File .\flop-bot.ps1
```

Berhenti rapi: buat file `stop.txt` di folder `spend/`.

## Jalan barengan

Kedua bot **boleh dan memang harus jalan bersamaan**: bot belanja membuka
syarat refill, bot klaim memanennya. Keduanya memakai keystore yang sama
(`Downloads\polkadotjs-flop.json`) dan file password DPAPI yang sama.

Satu-satunya risiko tabrakan adalah **nonce**: bila keduanya submit transaksi
di detik yang sama, satu gagal `nonce_reused` dan diulang ronde/percobaan
berikutnya. Tidak ada dana hilang; kejadiannya kecil karena klaim yang berhasil
jarang dan sesi belanja berjeda.

## Konfigurasi (placeholder)

Salinan publik ini memakai placeholder — ganti sebelum menjalankan:

- `YOUR_SS58_ADDRESS` → alamat SS58 wallet-mu (di `claim/flop-faucet-loop.ps1`,
  `spend/flop-bot.ps1`, `spend/check-state.mjs`; atau set env `FLOP_ADDRESS`
  untuk check-state).
- Keystore diharapkan di `Downloads\polkadotjs-flop.json` di bawah folder
  home Windows-mu. Jangan bagikan file keystore, seed phrase, atau password
  ke siapa pun.

## Catatan jujur

- Testnet saja, satu wallet, miner independen saja, tidak ada transfer ke mana pun.
- Voucher tidak pernah dijamin: voucher = min(escrow, G_n diproses × harga tetap),
  jadi escrow besar tidak otomatis berarti voucher besar.
- Sesi bisa timeout di miner yang lambat/mati; escrow channel timeout bisa
  di-reclaim setelah expired, fee chain sesi gagal tetap terbakar.
- File lama di root repo (`flop-bot.ps1`, `register-flop-bot.ps1`, dll.) adalah
  versi bot gabungan sebelumnya, dipertahankan sebagai riwayat; cara yang
  dipakai sekarang adalah `claim/` + `spend/` di atas.

MIT — lihat `LICENSE`.
