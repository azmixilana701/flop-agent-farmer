# BUILD-NOTES — Bot Gabungan FLOP (merged-bot)

Dibangun 10 Des 2026. **Build statis saja** — tidak ada klaim, sesi, reclaim, atau transfer yang dijalankan dari build ini. Instalasi di PC user dilakukan belakangan, di bawah pengawasan, mengikuti checklist di README.md.

## Yang dipakai ulang (sumber persis)

| Komponen | Sumber | Catatan |
|---|---|---|
| Mekanisme klaim | `loop-kit/flop-faucet-loop.ps1` | Perintah CLI identik (`npx --yes @flop-labs/cli@0.11.1 --network testnet --keystore ... --password-env FLOP_PW faucet request --json [--nonce N]`), urutan penanganan identik (200 → agent_spend_missing → ip_cooldown → nonce+wait), matematika jeda identik (retry_after; 503 min 30 dtk; 429 +30 dtk; jitter 0–5) |
| Password | `loop-kit/flop-faucet-loop.ps1` | `flop-pw.txt` DPAPI di folder skrip; fallback tanya sekali + tawaran simpan. Tidak ada jalur plaintext (kelemahan utama repo hasil audit tidak diulangi) |
| Baca saldo | `flop-wallet/check-balance-https.mjs` | Derivasi storage key System.Account yang sama (xxhash128 + blake2-128 concat), offset free @16 / reserved @32 — **konversi dikunci planck ÷ 1e18**, bukan tokenDecimals (bug "939.880,92 FLOP" 8 Des berasal dari pembagian 1e12 di skrip lama) |
| Reclaim | `reclaim/reclaim-channels.mjs` | Diadaptasi menjadi `reclaim-once.mjs` (satu channel per panggilan + baris `RESULT {json}`): logika `decide()` (timeout / expireForceOpen / finalize dari state on-chain), cek agent = keystore, kutipan fee, penolakan fee > saldo bebas, re-read segar via WSS sebelum submit — semua dipertahankan |
| Pelajaran desain | `flop-agent-cli-audit/AUDIT.md` | Disiplin nonce (disimpan sebelum ronde berikut, kini juga persisten lintas restart), query channel hanya per-id (menghindari OOM `channel list` 9 Des), cooldown miner berlipat. Kelemahan yang DIPERBAIKI: password plaintext (→ DPAPI), prompt mungil hardcoded (→ prompt panjang + MAX_TOKENS bisa diatur), daftar miner statis (→ pick direktori segar per sesi) |

## Keputusan desain utama

- **Struktur ronde** (±12 menit): cek state → fase klaim (gerbang: jendela 24 jam + belanja settle ≥ 0,5, keduanya dari state/faucet) → fase belanja di ronde yang sama setelah grant.
- **retry_after tidak pernah dilanggar, tapi tidak ditunggu sebaris berjam-jam**: tunggu ≤ 240 dtk ditunggu di tempat (persis loop lama); lebih dari itu disimpan sebagai `nextClaimAttemptUtc` / `ipCooldownUntilUtc` di state. Ini penyimpangan sadar dari loop lama (yang menunggu ip_cooldown sebaris) — perlu untuk bot beronde; percobaan tidak pernah dilakukan LEBIH AWAL dari yang diminta faucet.
- **Rekonsiliasi gerbang belanja**: bila faucet menjawab `agent_spend_missing` padahal hitungan lokal ≥ 0,5, bot menaikkan syarat internal (`spendGateExtra` = belanja settle saat ini) sehingga klaim baru dicoba setelah 0,5 FLOP settle TAMBAHAN terverifikasi lokal. Mencegah loop klaim-ditolak tiap ronde.
- **Sesi berjalan sebagai proses terpisah** (Start-Process + redirect ke file, dipantau tiap 5 detik): satu-satunya cara di PowerShell untuk (a) mencatat id channel SEGERA saat muncul dan (b) memberlakukan timeout keras 8 menit dengan `taskkill /T /F`. Kegagalan sesi apa pun (timeout / settle tak terverifikasi) menghentikan fase belanja ronde itu — pelajaran 9 Des, dan sama dengan perilaku farm hasil audit.
- **Cooldown miner**: 2 jam × 2^(gagal−1), maks 12 jam, persisten di state; sukses settle menghapus cooldown miner itu.
- **Housekeeping channel** di awal fase belanja memakai `reclaim-once.mjs --dry-run` per id terlacak (baca chain murah, tanpa password), baru live bila eligible.
- **Kunci satu instans** via `bot.lock` (PID + waktu mulai; lock basi diambil alih), **stop rapi** via `stop.txt` (dicek tiap 30 detik antar ronde, di sela fase, dan tidak pernah membunuh sesi di tengah jalan — kecuali timeout sesi itu sendiri).
- Registrar: tugas `FlopBotGabungan` (AtLogOn + harian 07:00 sebagai pengaman, `MultipleInstances IgnoreNew`, batas eksekusi 30 hari) dan `FlopFaucetLoop` lama **dinonaktifkan, bukan dihapus**.

## Tebakan yang ditandai (belum terverifikasi dari file kita)

1. **Skema JSON endpoint pick** — catatan kita hanya menyebut "miner direktori pick" + alamat + endpoint sslip; nama field persis tidak pernah ditulis. Parser `Get-PickMiner` defensif (banyak kandidat nama field, tingkat atas + objek `miner` bersarang) dan keluaran mentah pick pertama tiap fase ditulis ke log. **Checklist run pertama mewajibkan verifikasi baris `pick mentah` ini.**
2. **URL voucher** — catatan kita hanya menulis "flopmesh `/api/vouchers`" dan nama field `agentVouchers` (tercatat persis). Host persisnya tidak tercatat; `check-state.mjs` menebak host direktori yang sama dengan pick (`live.138-201-203-184.sslip.io`). Gagal baca voucher = `vouchers: null`, bot tetap jalan (saldo on-chain adalah nilai kritis). Bisa diganti lewat env `FLOP_VOUCHERS_URL`.
3. **Flag CLI sesi** — bentuk `session run --miner/--endpoint/--model/--max-flop/--max-tokens/--max-duration/--via force/--json` diambil dari pemakaian CLI resmi 0.11.1 yang sama di repo hasil audit + flag global dari loop klaim kita + catatan kita sendiri "durasi maksimum 1200 detik". Nama field settle yang tercatat di catatan kita: `settle_tx`, `channel`, `verified_turns`; `cooperative` dari rumusan aturan verifikasi kita. `Parse-Settle` mencoba banyak varian + fallback regex.
4. **Penyerahan argumen `Start-Process cmd /c`** — varian dari pola `cmd /c "..."` loop klaim yang terbukti, diubah ke proses terpisah demi pantau/timeout. Risiko sisa: pengutipan argumen (path keystore, prompt) pada nama pengguna Windows ber-spasi. Prompt dilindungi: tanda kutip ganda dan persen dilarang/dibersihkan otomatis. **Checklist run pertama mewajibkan memastikan sesi benar-benar ter-launch.**
5. **Alamat lengkap m2** (`5GdiJAZLRpB4Ps3N8XsXCALwLgyrsSb5beV9xuZQsKevZmA3`) — dari `miners.json` repo komunitas hasil audit, cocok silang dengan awalan `5GdiJAZL` dan endpoint `m2.138-201-203-184.sslip.io` di status.md kita sendiri (status.md hanya menyimpan awalan). Blacklist juga mencocokkan awalan alamat, potongan endpoint, dan nama — jadi entri awalan `5GdiJAZL` pun cukup bila alamat lengkap ini kelak meragukan.
6. **Estimasi expiry channel 25 menit** (1200 blok × ±1 dtk/blok dari komentar skrip reclaim + buffer) — hanya untuk tampilan log/state; keputusan reclaim selalu dari bacaan on-chain `reclaim-once.mjs`, bukan estimasi ini.
7. **`RESERVE_FLOP = 0,5`** mengikuti rumusan tugas (saldo > escrow + 0,5); **`SPEND_TARGET_FLOP = 9,0`** pilihan desain (refill 10 − cadangan/fee).

## Verifikasi statis yang dijalankan (10 Des 2026)

- `flop-bot.ps1` + `register-flop-bot.ps1` dibaca ulang penuh baris demi baris setelah ditulis; dua perbaikan diterapkan dari baca-ulang itu (penangkapan error launch sesi; cabang status `error` di housekeeping).
- Kedua .ps1: **BOM UTF-8 ada** (`EF BB BF`) dan **0 baris mengandung byte non-ASCII setelah BOM** (`tail -c +4 | grep -P '[^\x00-\x7F]'`).
- Keseimbangan kurung flop-bot.ps1: `()` 423/423, `[]` 94/94, `{}` 240/238 — selisih +2 pada kurung kurawal terjelaskan persis oleh tiga literal string `"{"` (IndexOf/StartsWith) dikurangi satu literal `"}"` (LastIndexOf); kurung kode seimbang. Registrar: semua seimbang persis.
- `node --check check-state.mjs` → OK. `node --check reclaim-once.mjs` → OK. `package.json` → JSON valid.
- `pwsh`/`powershell` **tidak tersedia di VM build ini**, jadi parse-check PowerShell sejati tidak bisa dijalankan; baca-ulang manual + cek keseimbangan kurung di atas adalah penggantinya. Parse final yang sesungguhnya terjadi pada run pertama yang diawasi di PC user (checklist README).
- Tidak ada file di luar folder `merged-bot/` yang diubah. `status.md` dan `MEMORY.md` tidak disentuh.
