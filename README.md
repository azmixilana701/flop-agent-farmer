# Bot Gabungan FLOP Testnet — Klaim + Belanja (Windows)

Satu bot PowerShell yang menjalankan **seluruh siklus voucher Agent FLOP** di PC ini:

1. **Klaim** refill faucet (mekanisme persis loop klaim lama yang sudah terbukti).
2. **Belanja** sesi inferensi berbayar ke miner independen (metode terbukti 8 Des 2026: miner dipilih segar dari direktori *pick* sebelum tiap sesi, `session run --via force`, settle kooperatif diverifikasi sebelum sesi berikutnya).
3. **Reclaim** escrow dari channel yang nyangkut setelah expired (`computeChannel.timeout`, hanya kembali ke wallet yang sama).

Bot berjalan sebagai loop panjang dengan ronde tiap ±12 menit, mencatat semuanya ke `flop-bot.log` dan `state.json`.

> Testnet saja. Satu wallet. Miner independen saja. Tidak ada transfer ke mana pun. Bot ini tidak pernah menjanjikan voucher — lihat bagian "Soal ukuran voucher" di bawah.

## Isi folder

| File | Fungsi |
|---|---|
| `flop-bot.ps1` | Bot utama (klaim + belanja + pantau channel) |
| `register-flop-bot.ps1` | Mendaftarkan tugas terjadwal `FlopBotGabungan`, menonaktifkan `FlopFaucetLoop` lama |
| `check-state.mjs` | Helper baca saldo/blok/voucher lewat RPC HTTPS (konversi planck ÷ 1e18 — sudah diperbaiki dari bug desimal lama) |
| `reclaim-once.mjs` | Helper reclaim satu channel (dry-run / live, kutipan fee dulu, menolak bila fee > saldo bebas) |
| `package.json` | Dependensi Node untuk dua helper di atas |
| `state.json` | Dibuat bot: grant terakhir, belanja settle, channel terlacak, cooldown miner, total |
| `flop-bot.log` | Log bot (juga tampil di konsol) |
| `flop-pw.txt` | Password keystore terenkripsi DPAPI (sama seperti kit lama — **bukan** plaintext) |

## Instalasi (sekali saja)

1. **Salin seluruh isi folder `merged-bot`** ke folder kit loop lama di PC ini — folder yang berisi `flop-faucet-loop.ps1` dan `flop-pw.txt`. Dengan begitu `flop-pw.txt` yang sudah ada langsung terpakai dan tidak perlu mengetik password lagi.
   > **Catatan untuk salinan dari GitHub:** ganti `YOUR_SS58_ADDRESS` dengan alamat SS58 wallet-mu di `flop-bot.ps1` dan `check-state.mjs` sebelum menjalankan bot (atau set environment variable `FLOP_ADDRESS`).
2. Pastikan **keystore tetap di Downloads**: `Downloads\polkadotjs-flop.json`. Jangan pindahkan, jangan bagikan file ini / seed phrase / password ke siapa pun.
3. Buka PowerShell di folder bot, jalankan **sekali**:
   ```
   npm install
   ```
   (untuk helper `check-state.mjs` dan `reclaim-once.mjs`; butuh Node.js — sudah ada karena CLI FLOP memakainya.)
4. **Run pertama WAJIB diawasi** (lihat checklist di bawah): jalankan manual dari PowerShell:
   ```
   powershell -ExecutionPolicy Bypass -File .\flop-bot.ps1
   ```
   Kalau `flop-pw.txt` belum ada, bot akan meminta password keystore sekali dan menawarkan menyimpannya terenkripsi — jawab `y`.
5. Setelah run pertama bersih, hentikan bot (buat file `stop.txt`, lihat "Menghentikan bot"), lalu daftarkan tugas terjadwal:
   ```
   powershell -ExecutionPolicy Bypass -File .\register-flop-bot.ps1
   ```
   Registrar membuat tugas `FlopBotGabungan` (mulai saat login Windows + pengaman harian 07:00) dan **menonaktifkan** `FlopFaucetLoop` lama (tidak dihapus) supaya tidak ada klaim ganda.

## Checklist run pertama (diawasi)

- [ ] Baris awal log: `bot mulai | alamat YOUR_SS58_ADDRESS` dan tidak ada `BERHENTI:`.
- [ ] Baris saldo terbaca masuk akal (mis. `saldo bebas 8.9219 FLOP`) — **bukan** angka raksasa (itu bug desimal lama; helper baru sudah ÷1e18).
- [ ] Wajar bila ronde pertama hanya mencatat `klaim dilewati: ip_cooldown...` — grant terakhir (9 Des sore) membuka jendela 24 jam berikutnya sekitar 10 Des sore; bot menghormati cooldown faucet dan menyimpannya di state.
- [ ] Saat sesi pertama jalan, pastikan perintah sesi benar-benar ter- *launch* (ada baris `sesi mulai:` lalu keluaran sesi di file `session-out-*.txt`). Ini satu-satunya jalur yang belum pernah dipakai persis dalam bentuk ini (klaim memakai pola lama yang sama; sesi memakai proses terpisah supaya bisa dipantau + di-timeout).
- [ ] Baris `pick mentah (verifikasi format): {...}` — kirim cuplikan baris ini ke Onta; format JSON direktori *pick* tidak pernah tercatat persis, parser bot dibuat defensif dan log ini adalah verifikasinya.
- [ ] Sesi pertama idealnya berakhir `SESI SETTLE: ... settle_tx 0x...`. Bila `SESI TIDAK settle terverifikasi`, kirim cuplikan keluaran sesinya ke Onta sebelum melepas bot jalan sendiri.
- [ ] Uji berhenti rapi: buat `stop.txt`, bot harus berhenti dalam ≤30 detik di sela ronde (atau setelah sesi yang sedang berjalan selesai — sesi tidak pernah dibunuh di tengah jalan kecuali timeout).

## Konfigurasi (di kepala `flop-bot.ps1`)

| Variabel | Bawaan | Arti |
|---|---|---|
| `ESCROW_FLOP` | 1.0 | FLOP yang dikunci per sesi |
| `RESERVE_FLOP` | 0.5 | Saldo yang tidak pernah dibelanjakan (bantalan fee) |
| `MAX_SESSIONS_PER_CYCLE` | 6 | Maksimum sesi settle per fase belanja |
| `SPEND_TARGET_FLOP` | 9.0 | Target belanja settle sejak grant terakhir |
| `ROUND_MINUTES` | 12 | Jeda antar ronde |
| `SESSION_TIMEOUT_MIN` | 8 | Timeout keras satu sesi CLI |
| `MODEL` | qwen/qwen3-8b | Model inferensi |
| `MAX_TOKENS` | 1024 | **Tuas ukuran voucher** — lihat bawah |
| `PROMPT_TEXT` | (panjang) | **Tuas ukuran voucher** — lihat bawah |
| `BLACKLIST` | m2 | Miner yang tidak akan pernah dipakai (cocok awalan alamat / potongan endpoint / nama) |

## Soal ukuran voucher (penting)

Sejak pengumuman FLOP 9 Des 2026, voucher per sesi adalah:

```
voucher = min(escrow, G_n terproses × harga tetap)
```

dan berlaku **retroaktif**. Artinya prompt pendek ("say hello", 64 token seperti farm komunitas yang kemarin diaudit) menghasilkan voucher kecil berapa pun escrow-nya. Karena itu bot ini:

- memakai `PROMPT_TEXT` bawaan yang menuntut keluaran **panjang dan terstruktur** (12 bagian × ≥6 kalimat + tabel + checklist) dengan `MAX_TOKENS = 1024` — supaya compute yang terkirim mendekati nilai escrow;
- menyediakan `PROMPT_TEXT` + `MAX_TOKENS` sebagai **dua tuas penyetel** di kepala skrip. Begitu FLOP menerbitkan **harga tetap per G_n** dan **blok cutoff** resmi, kedua tuas ini ditinjau lagi dengan angka, bukan tebakan.

Sampai angka resmi itu terbit, **ukuran voucher per sesi tidak bisa dijamin** — yang bisa dijamin bot ini hanyalah siklusnya benar: klaim lolos gerbang, belanja settle terverifikasi, escrow tidak hilang tanpa jejak. Jangan pakai tanda kutip ganda (") atau persen (%) di dalam `PROMPT_TEXT`.

## Membaca log

Baris-baris penting di `flop-bot.log`:

- `*** GRANT LANDED ***` — refill/grant masuk; belanja lanjut di ronde yang sama.
- `SESI SETTLE: ... settle_tx 0x...` — satu sesi terbukti settle kooperatif; penghitung belanja naik.
- `klaim dilewati: ...` — normal: jendela 24 jam belum terbuka, gerbang belanja 0,5 FLOP belum terpenuhi, atau cooldown IP tersimpan.
- `*** GERBANG BELANJA: ... agent_spend_missing ...` — faucet menilai belanja settle belum cukup; bot menaikkan syarat internalnya 0,5 FLOP dan lanjut belanja dulu.
- `TIMEOUT: sesi melewati 8 menit` — CLI menggantung dan dimatikan; miner masuk cooldown berlipat (2 → 4 → 8 → maks 12 jam); fase belanja berhenti ronde itu. Ini perilaku yang disengaja (pelajaran 9 Des).
- `channel tercatat di state SEGERA: 0x...` — id channel sesi yang sedang berjalan sudah diamankan di `state.json`.
- `reclaim berhasil: escrow channel ... kembali ke wallet` — channel nyangkut yang expired berhasil ditarik pulang.

## Menghentikan bot

- **Sementara:** buat file kosong bernama `stop.txt` di folder bot (PowerShell: `New-Item stop.txt`). Bot berhenti rapi di sela ronde / setelah sesi berjalan selesai, lalu menghapus `stop.txt` itu sendiri.
- **Permanen:** `Disable-ScheduledTask -TaskName FlopBotGabungan` (atau `Unregister-ScheduledTask -TaskName FlopBotGabungan` untuk menghapus tugasnya).
- Bot menolak jalan dua instans (file `bot.lock`); bila bot mati paksa, lock basi diambil alih otomatis pada start berikut.

## Aturan keamanan yang dikunci di kode

- Satu wallet saja (`YOUR_SS58_ADDRESS`); keystore tidak pernah diubah/dipindah oleh bot.
- Password hanya dari `flop-pw.txt` terenkripsi DPAPI atau ketikan tersembunyi sekali — tidak pernah plaintext, tidak pernah ditulis ke log.
- Miner dari direktori *pick* resmi, selalu segar per sesi; miner blacklist dan miner yang sedang cooldown dilewati; miner kita sendiri tidak pernah dibayar (tidak ada jalur untuk itu).
- Tidak ada perintah transfer apa pun di seluruh kit. Reclaim hanya mengembalikan escrow ke wallet yang sama, dengan pemeriksaan agent on-chain + kutipan fee terlebih dahulu.
- Klaim tidak pernah mendahului `retry_after` faucet: waktu tunggu panjang disimpan di `state.json` (`nextClaimAttemptUtc` / `ipCooldownUntilUtc`), bukan dilanggar.
- Settle hanya diakui dengan empat bukti: `reply` + `channel` + `settle_tx` + `cooperative: true`. Gagal satu saja → sesi dihitung gagal, miner didinginkan, ronde berhenti belanja. Tidak ada rantai percobaan buta.
