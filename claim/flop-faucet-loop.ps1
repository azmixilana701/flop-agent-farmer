# Loop klaim faucet FLOP testnet - gaya ringkas: satu baris per percobaan.
# Contoh output:
#   [19:36:54] attempt 91 "status": 503 "reason": "faucet_busy"
#   [19:37:40] attempt 92 "status": 200
#   *** GRANT LANDED ***
# Jeda mengikuti retry_after_seconds dari balasan faucet (503: min 30 dtk; 429: lebih lama).
# Setelah grant masuk (200) atau 403 agent_spend_missing: TIDAK berhenti - masuk mode tunggu syarat belanja,
# coba klaim berkala tiap 5 menit; agent_spend_missing = syarat belum terpenuhi (lanjut tunggu),
# faucet_busy/sukses = syarat sudah terpenuhi, kembali ke loop klaim normal persis seperti semula.
# ip_cooldown TIDAK menghentikan loop: ditunggu sesuai retry_after (atau 10 menit), lalu dicoba lagi - supaya tugas sore tetap tembus walau jam cooldown bergeser.
# Keystore: polkadotjs-flop.json di folder Downloads ini. Password ditanya sekali;
# bisa disimpan terenkripsi Windows (DPAPI, hanya bisa dibuka akun Windows kamu) di flop-pw.txt.

$Address  = "YOUR_SS58_ADDRESS"
$Keystore = Join-Path $HOME "Downloads\polkadotjs-flop.json"
$PwFile   = Join-Path $PSScriptRoot "flop-pw.txt"
$MaxAttempts = 100000
$ProbeWaitSeconds = 300  # jeda mode tunggu syarat belanja (5 menit)

if (-not (Test-Path $Keystore)) { Write-Host "Keystore tidak ditemukan: $Keystore"; exit 1 }

# --- Password: pakai simpanan terenkripsi bila ada, kalau tidak tanya sekali ---
if (Test-Path $PwFile) {
  $secure = Get-Content $PwFile | ConvertTo-SecureString
  $env:FLOP_PW = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
} else {
  $secure = Read-Host "Password keystore FLOP (tidak ditampilkan)" -AsSecureString
  $env:FLOP_PW = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
  $save = Read-Host "Simpan terenkripsi untuk besok? (y/n)"
  if ($save -eq "y") { $secure | ConvertFrom-SecureString | Set-Content $PwFile; Write-Host "Tersimpan terenkripsi di flop-pw.txt" }
}

$pendingNonce = $null
$probeMode = $false  # true = menunggu syarat belanja refill berikutnya terpenuhi
for ($i = 1; $i -le $MaxAttempts; $i++) {
  $ts = Get-Date -Format "HH:mm:ss"
  $nonceArg = if ($pendingNonce) { " --nonce $pendingNonce" } else { "" }
  $raw = cmd /c "npx --yes @flop-labs/cli@0.11.1 --network testnet --keystore `"$Keystore`" --password-env FLOP_PW faucet request --json$nonceArg 2>&1"
  $text = ($raw | Out-String)
  $json = $null
  $start = $text.IndexOf("{")
  if ($start -ge 0) { try { $json = $text.Substring($start) | ConvertFrom-Json } catch { } }

  if ($json -and $json.status -eq 200) {
    Write-Host "[$ts] attempt $i `"status`": 200"
    Write-Host "*** GRANT LANDED ***"
    Write-Host "Menunggu syarat belanja refill berikutnya (belanja settle >= 0,5 sejak grant ini) - cek berkala tiap $($ProbeWaitSeconds/60) menit, loop tidak berhenti."
    $probeMode = $true
    $pendingNonce = $null
    Start-Sleep -Seconds $ProbeWaitSeconds
    continue
  }

  $status = if ($json) { $json.status } else { "?" }
  $reason = if ($json -and $json.reason) { $json.reason } elseif ($json -and $json.error) { $json.error } else { "unknown" }
  Write-Host "[$ts] attempt $i `"status`": $status `"reason`": `"$reason`""
  if ($probeMode -and $reason -ne "agent_spend_missing") {
    Write-Host "Syarat belanja terpenuhi - kembali ke loop klaim normal."
    $probeMode = $false
  }

  if ($reason -eq "agent_spend_missing") {
    Write-Host "Syarat belanja belum terpenuhi (403 agent_spend_missing) - menunggu $($ProbeWaitSeconds/60) menit lalu cek lagi (loop tidak berhenti; bot belanja yang membereskan syaratnya)."
    $probeMode = $true
    $pendingNonce = $null
    Start-Sleep -Seconds $ProbeWaitSeconds
    continue
  }
  if ($reason -eq "ip_cooldown") {
    $cdWait = 600
    if ($json -and $json.retry_after_seconds) { $cdWait = [int]$json.retry_after_seconds }
    Write-Host "Cooldown grant 24 jam belum selesai - menunggu $cdWait detik, lalu mencoba lagi (loop tidak berhenti)."
    Start-Sleep -Seconds $cdWait
    continue
  }

  # Nonce dari kegagalan yang sempat mencapai faucet dipakai sekali untuk rekonsiliasi percobaan berikut.
  $pendingNonce = if ($json -and $json.nonce) { $json.nonce } else { $null }

  $wait = 60
  if ($json -and $json.retry_after_seconds) { $wait = [int]$json.retry_after_seconds }
  if ($status -eq 503 -and $wait -lt 30) { $wait = 30 }
  if ($status -eq 429) { $wait += 30 }
  $wait += Get-Random -Minimum 0 -Maximum 6
  Start-Sleep -Seconds $wait
}
$env:FLOP_PW = $null
