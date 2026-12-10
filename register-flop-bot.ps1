# Daftarkan bot gabungan FLOP (klaim + belanja) ke Windows Task Scheduler.
# Jalankan file ini SATU KALI saja (klik kanan > Run with PowerShell, atau
# dari PowerShell di folder ini).
#
# Tugas "FlopBotGabungan":
#   - mulai otomatis saat kamu login Windows
#   - mulai lagi tiap hari 07:00 sebagai pengaman bila bot sempat mati
#     (MultipleInstances IgnoreNew: bila bot masih jalan, start 07:00
#     diabaikan - tidak pernah ada dua instans)
# Tugas lama "FlopFaucetLoop" DINONAKTIFKAN (tidak dihapus) supaya dua
# bot tidak pernah klaim bersamaan.
#
# Syarat sebelum menjalankan file ini:
#   - flop-pw.txt sudah ada (dari run manual pertama flop-bot.ps1, jawab
#     "y" saat ditanya simpan password) - kalau belum, run terjadwal akan
#     berhenti sendiri dengan pesan jelas di flop-bot.log.
#   - npm install sudah pernah dijalankan sekali di folder ini.

$BotScript = Join-Path $PSScriptRoot "flop-bot.ps1"
if (-not (Test-Path $BotScript)) { Write-Host "flop-bot.ps1 tidak ditemukan di folder ini."; exit 1 }
if (-not (Test-Path (Join-Path $PSScriptRoot "check-state.mjs"))) { Write-Host "check-state.mjs tidak ditemukan di folder ini - salin SEMUA isi folder merged-bot."; exit 1 }
if (-not (Test-Path (Join-Path $PSScriptRoot "reclaim-once.mjs"))) { Write-Host "reclaim-once.mjs tidak ditemukan di folder ini - salin SEMUA isi folder merged-bot."; exit 1 }
if (-not (Test-Path (Join-Path $PSScriptRoot "node_modules"))) {
  Write-Host "PERINGATAN: folder node_modules belum ada. Jalankan dulu di folder ini: npm install"
}
if (-not (Test-Path (Join-Path $PSScriptRoot "flop-pw.txt"))) {
  Write-Host "PERINGATAN: flop-pw.txt belum ada. Jalankan dulu flop-bot.ps1 sekali secara manual dan jawab 'y' saat ditanya simpan password - kalau tidak, run terjadwal akan berhenti sendiri (mode -NoPrompt tidak bisa mengetik password)."
}

$action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$BotScript`" -NoPrompt" -WorkingDirectory $PSScriptRoot
$triggerLogon = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
$triggerDaily = New-ScheduledTaskTrigger -Daily -At 07:00
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Days 30)
Register-ScheduledTask -TaskName "FlopBotGabungan" -Action $action -Trigger @($triggerLogon, $triggerDaily) -Settings $settings -Description "Bot gabungan FLOP testnet: klaim faucet + belanja sesi inferensi untuk voucher Agent" -Force | Out-Null
Write-Host "Berhasil: tugas 'FlopBotGabungan' akan menjalankan flop-bot.ps1 saat login Windows dan tiap hari 07:00 (pengaman), selama PC menyala dan kamu sudah login Windows."

$old = Get-ScheduledTask -TaskName "FlopFaucetLoop" -ErrorAction SilentlyContinue
if ($old) {
  Disable-ScheduledTask -TaskName "FlopFaucetLoop" | Out-Null
  Write-Host "Tugas lama 'FlopFaucetLoop' sudah DINONAKTIFKAN (tidak dihapus) - supaya tidak klaim bersamaan dengan bot gabungan."
  Write-Host "Aktifkan lagi bila perlu: Enable-ScheduledTask -TaskName FlopFaucetLoop"
} else {
  Write-Host "Tugas lama 'FlopFaucetLoop' tidak ditemukan - tidak ada yang dinonaktifkan."
}

Write-Host "Cek status: Get-ScheduledTask -TaskName FlopBotGabungan"
Write-Host "Hapus tugas bot: Unregister-ScheduledTask -TaskName FlopBotGabungan"
Write-Host "Menghentikan bot yang sedang jalan: buat file stop.txt di folder ini."
