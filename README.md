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
| `check-state.mjs` | Helper baca saldo/blok lewat RPC HTTPS (konversi planck ÷ 1e18 — sudah diperbaiki dari bug desimal lama) + voucher best-effort dari facade komunitas flopagent.tech |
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
- [ ] Baris `pick mentah (verifikasi format): {...}` — format JSON direktori *pick* sudah terkonfirmasi pada run pertama 10 Des (`miner`, `endpoint`, `min_escrow_flop`, ...); baris ini tetap ditulis tiap fase belanja untuk berjaga bila format berubah.
- [ ] Sesi pertama idealnya berakhir `SESI SETTLE: ... settle_tx 0x...`. Bila `SESI TIDAK settle terverifikasi`, kirim cuplikan keluaran sesinya ke Onta sebelum melepas bot jalan sendiri.
- [ ] Uji berhenti rapi: buat `stop.txt`, bot harus berhenti dalam ≤30 detik di sela ronde (atau setelah sesi yang sedang berjalan selesai — sesi tidak pernah dibunuh di tengah jalan kecuali timeout).

## Konfigurasi (di kepala `flop-bot.ps1`)

| Variabel | Bawaan | Arti |
|---|---|---|
| `ESCROW_FLOP` | 1.0 | Escrow yang diinginkan per sesi (dinaikkan otomatis ke minimum miner bila perlu, tidak pernah di atas `ESCROW_MAX_FLOP`) |
| `ESCROW_MAX_FLOP` | 1.0 | Plafon keras escrow — miner dengan `min_escrow_flop` di atas ini dilewati |
| `MAX_IN_PROGRESS` | 10 | Penjaga miner sibuk — miner hasil *pick* dengan `in_progress` di atas ini dilewati dan diambil *pick* lagi; bila field itu tidak terbaca, sesi tidak diblokir |
| `TEST_SINGLE_SESSION` | 0 | 1 = uji terawasi tepat satu sesi, lalu bot berhenti sendiri |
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

## Escrow minimum direktori & uji terawasi 3,5

Direktori *pick* mengumumkan escrow minimum per miner (`min_escrow_flop`). Bot **menghormati** angka itu: escrow sesi = minimum miner bila lebih besar dari `ESCROW_FLOP`, selama tidak melewati plafon keras `ESCROW_MAX_FLOP` (bawaan 1,0). Miner yang minimumnya di atas plafon dilewati dan dicatat di log; bila semua pick seperti itu, log menyebut escrow minimum direktori saat ini.

Pada run pertama (10 Des 2026) minimum direktori untuk qwen/qwen3-8b adalah **3,5 FLOP** — naik dari 0,9–1,0 pada 8 Des. Untuk menguji apakah sesi 3,5 bisa settle, ada mode uji terawasi satu sesi:

1. Di kepala `flop-bot.ps1`, set `ESCROW_MAX_FLOP = 3.5` dan `TEST_SINGLE_SESSION = 1`.
2. Jalankan bot manual dari PowerShell dan **awasi** sampai sesi selesai.
3. Bot menjalankan **tepat satu sesi** (hasil apa pun: settle / timeout / tidak terverifikasi), lalu berhenti sendiri dengan rapi setelah ronde itu.
4. Kembalikan `TEST_SINGLE_SESSION = 0` — dan putuskan soal `ESCROW_MAX_FLOP` — sebelum menjalankan bot normal/terjadwal.

**Varian diagnostik:** set `MAX_TOKENS = 256` dan `TEST_SINGLE_SESSION = 1` (escrow/plafon seperti biasa) untuk satu sesi terawasi. Ini uji satu variabel — vouchernya memang kecil, tujuannya hanya menjawab apakah sesi bisa *settle* sekarang dengan beban keluaran yang lebih ringan. Kembalikan `MAX_TOKENS = 1024` dan `TEST_SINGLE_SESSION = 0` sesudahnya.

## Pelajaran uji 10 Des 2026 sore

- Sesi uji terawasi (miner m7, escrow 1,0, minimum direktori sudah turun ke 0,9 — jadi escrow **di atas** minimum) tetap **timeout** di batas keras 8 menit, tanpa id channel yang terbaca. Hipotesis "timeout karena escrow di bawah minimum" gugur sebagai penyebab tunggal.
- *Pick* m7 menunjukkan `in_progress: 37`, `waiting: 3` — miner sangat terbebani. Tersangka tersisa: miner kelebihan beban + beban `MAX_TOKENS = 1024` tidak selesai dalam 8 menit, atau CLI menggantung sebelum channel terbuka.
- Karena itu ditambah penjaga miner sibuk `MAX_IN_PROGRESS` (bawaan 10): miner hasil *pick* yang `in_progress`-nya di atas angka itu dilewati dengan satu baris log per lewatan, lalu diambil *pick* lagi; aturan miner-sama-dilewati-2×-berturut-turut tetap berlaku. Bila `in_progress` tidak ada/tidak terbaca, sesi tidak diblokir.

## Pelajaran run pertama (10 Des 2026)

- Minimum escrow direktori **bergerak**: 0,9–1,0 FLOP (8 Des) → **3,5 FLOP** (10 Des) untuk model yang sama. Bot versi pertama memaksa escrow 1,0 di bawah minimum itu; satu-satunya sesi hari itu (miner m17) **timeout** di batas keras 8 menit, tanpa id channel yang terbaca, saldo −1,009 FLOP, 0 settle.
- Perlindungan bekerja seperti dirancang: timeout membunuh proses dan menghentikan belanja ronde itu, miner yang gagal masuk cooldown, miner blacklist ditolak. Tapi direktori mengembalikan miner yang sama berulang kali (m2 sampai 5× dalam satu ronde), jadi bot sekarang berhenti mengambil *pick* setelah miner yang sama dilewati 2× berturut-turut.
- Baca voucher dipindah dari tebakan host lama — ternyata *stub* yang selalu menjawab `{"ok":true}` dan tidak pernah memberi data — ke facade komunitas **flopagent.tech** (`/api/status?wallet=`), best-effort dengan fallback null. Angka facade terbukti cocok dengan bacaan on-chain dan FlopScan pada 10 Des, tapi facade ini pihak ketiga dan pernah mengembalikan 502 — **FlopScan tetap rujukan utama**.

## Membaca log

Baris-baris penting di `flop-bot.log`:

- `*** GRANT LANDED ***` — refill/grant masuk; belanja lanjut di ronde yang sama.
- `SESI SETTLE: ... settle_tx 0x...` — satu sesi terbukti settle kooperatif; penghitung belanja naik.
- `klaim dilewati: ...` — normal: jendela 24 jam belum terbuka, gerbang belanja 0,5 FLOP belum terpenuhi, atau cooldown IP tersimpan.
- `*** GERBANG BELANJA: ... agent_spend_missing ...` — faucet menilai belanja settle belum cukup; bot menaikkan syarat internalnya 0,5 FLOP dan lanjut belanja dulu.
- `miner m7 sibuk (in_progress 37 > maks 10) - dilewati, ambil pick lagi` — penjaga miner sibuk bekerja; bot mengambil *pick* lain.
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
