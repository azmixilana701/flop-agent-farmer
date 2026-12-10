# =====================================================================
# flop-bot.ps1 - Bot gabungan FLOP testnet: KLAIM faucet + BELANJA sesi
# inferensi dalam satu loop panjang di PC ini.
#
# Gabungan dari:
#   - flop-faucet-loop.ps1 (mekanisme klaim yang sudah terbukti:
#     CLI resmi 0.11.1, nonce rekonsiliasi, retry_after dihormati,
#     jeda 503/429 + jitter, ip_cooldown ditunggu, berhenti jelas saat
#     agent_spend_missing)
#   - metode belanja terbukti 8 Des 2026: miner dipilih SEGAR dari
#     direktori pick sebelum tiap sesi, session run --via force,
#     settle kooperatif diverifikasi (reply + channel + settle_tx +
#     cooperative) sebelum sesi berikutnya, channel nyangkut di-reclaim
#     via computeChannel.timeout setelah expired.
#
# Pelajaran 9 Des 2026 yang dikunci di sini:
#   - timeout keras per sesi; CLI menggantung = proses dimatikan,
#     miner masuk cooldown, fase belanja BERHENTI ronde itu (tidak ada
#     rantai percobaan buta).
#   - id channel dicatat ke state.json SEGERA saat muncul di keluaran,
#     sebelum verifikasi settle selesai.
#   - query channel hanya per id yang dikenal (BUKAN channel list -
#     itu pernah timeout/OOM).
#
# Password keystore: HANYA dari flop-pw.txt terenkripsi DPAPI di folder
# ini (persis cara loop lama). TIDAK ADA password plaintext di mana pun.
#
# Berhenti dengan rapi: buat file stop.txt di folder ini.
# =====================================================================

param([switch]$NoPrompt)

# ==================== KONFIGURASI (ubah di sini) ====================
$Address = "YOUR_SS58_ADDRESS"

# Escrow per sesi inferensi (FLOP). Aturan voucher 9 Des 2026:
# voucher = min(escrow, G_n terproses x harga tetap). Escrow besar
# TIDAK menaikkan voucher melewati compute yang benar-benar terkirim.
$ESCROW_FLOP = 1.0

# Plafon keras escrow (FLOP). Direktori pick mengumumkan escrow
# minimum per miner (min_escrow_flop); pada run pertama 10 Des 2026
# minimum itu 3,5 FLOP untuk qwen/qwen3-8b - NAIK dari 0,9-1,0 pada
# 8 Des 2026. Bila minimum miner di atas ESCROW_FLOP, sesi memakai
# minimum itu sebagai escrow efektif, TAPI tidak pernah di atas
# ESCROW_MAX_FLOP: miner seperti itu dilewati. Bawaan 1,0 = tidak ada
# sesi di atas 1,0 FLOP sampai user menaikkannya dengan sadar.
$ESCROW_MAX_FLOP = 1.0

# Penjaga miner sibuk: lewati miner hasil pick yang in_progress-nya
# di atas angka ini. Pada uji sore 10 Des 2026 miner m7 punya
# in_progress 37 (waiting 3) dan sesinya timeout di batas keras
# 8 menit meski escrow 1,0 sudah di atas minimum direktori 0,9.
# Bila in_progress tidak ada/tidak terbaca di JSON pick, sesi tidak
# diblokir (dianggap tidak diketahui, jalan seperti sebelumnya).
$MAX_IN_PROGRESS = 10

# Mode uji terawasi SATU sesi: 1 = fase belanja menjalankan TEPAT satu
# sesi (hasil apa pun), lalu bot berhenti sendiri dengan rapi setelah
# ronde itu. Dipakai untuk uji escrow 3,5 yang diawasi: set
# ESCROW_MAX_FLOP = 3.5 dan TEST_SINGLE_SESSION = 1, jalankan manual
# sambil diawasi, bot berhenti sendiri setelah satu sesi. Bawaan 0.
$TEST_SINGLE_SESSION = 0

# Cadangan saldo yang TIDAK pernah dibelanjakan (untuk fee chain).
# Sesi baru hanya dibuka bila saldo bebas > ESCROW_FLOP + RESERVE_FLOP.
$RESERVE_FLOP = 0.5

# Maksimum sesi settle per fase belanja (per ronde).
$MAX_SESSIONS_PER_CYCLE = 6

# Target belanja settle sejak grant terakhir (FLOP). Refill = 10 FLOP;
# target 9,0 menyisakan bantalan fee dan cadangan.
$SPEND_TARGET_FLOP = 9.0

# Jeda antar ronde (menit). Ronde sendiri berjalan selama perlu.
$ROUND_MINUTES = 12

# Timeout keras satu sesi CLI (menit). Lewat ini proses dimatikan.
$SESSION_TIMEOUT_MIN = 8

# Model inferensi dan endpoint direktori pick (metode terbukti kita).
$MODEL = "qwen/qwen3-8b"
$PICK_URL_BASE = "https://live.138-201-203-184.sslip.io/pick"

# --- Dua tuas ukuran voucher (aturan 9 Des 2026) ---
# voucher per sesi = min(escrow, G_n terproses x harga tetap FLOP).
# Supaya sisi compute tidak menjadi pembatas kecil, prompt bawaan
# menuntut keluaran PANJANG dan terstruktur, dan MAX_TOKENS besar.
# PROMPT_TEXT dan MAX_TOKENS inilah tuas penyetel ukuran voucher;
# tinjau lagi begitu FLOP menerbitkan harga tetap per G_n dan blok
# cutoff resmi. JANGAN pakai tanda kutip ganda (") atau persen (%) di
# dalam PROMPT_TEXT - keduanya merusak baris perintah cmd.
$MAX_TOKENS = 1024
$PROMPT_TEXT = "Write a detailed explainer about how decentralized GPU compute networks work. Structure it in exactly 12 numbered sections. Each section must have a heading line followed by at least 6 full sentences of explanation and one concrete example. After the 12 sections, add a plain text summary table comparing 5 key concepts, then a final checklist of 10 takeaways. Be thorough and do not shorten any section."

# Batas durasi sesi di sisi chain (detik), diteruskan ke CLI.
$MAX_DURATION_SEC = 1200

# Blacklist miner: entri dicocokkan sebagai AWALAN alamat SS58, atau
# potongan string endpoint, atau nama miner. Bawaan: m2 - miner yang
# dua sesinya menggantung pada kegagalan 9 Des 2026 (alamat lengkap
# dari miners.json repo komunitas yang sudah diaudit, cocok dengan
# awalan 5GdiJAZL dan endpoint m2 di catatan status kita sendiri).
$BLACKLIST = @("5GdiJAZLRpB4Ps3N8XsXCALwLgyrsSb5beV9xuZQsKevZmA3")

# Batas percobaan klaim per ronde dan batas tunggu sebaris (detik).
# retry_after dari faucet TIDAK pernah dilanggar: bila faucet meminta
# tunggu lebih lama dari batas sebaris, waktu percobaan berikut
# disimpan di state dan ronde ini selesai (bukan dicoba lebih awal).
$CLAIM_MAX_ATTEMPTS = 12
$CLAIM_INLINE_WAIT_CAP_SEC = 240

$CLI_VERSION = "0.11.1"
# ================== AKHIR KONFIGURASI ==================

$ScriptRoot   = $PSScriptRoot
$Keystore     = Join-Path $HOME "Downloads\polkadotjs-flop.json"
$PwFile       = Join-Path $ScriptRoot "flop-pw.txt"
$StateFile    = Join-Path $ScriptRoot "state.json"
$LogFile      = Join-Path $ScriptRoot "flop-bot.log"
$LockFile     = Join-Path $ScriptRoot "bot.lock"
$StopFile     = Join-Path $ScriptRoot "stop.txt"
$CheckStateJs = Join-Path $ScriptRoot "check-state.mjs"
$ReclaimJs    = Join-Path $ScriptRoot "reclaim-once.mjs"

$ErrorActionPreference = "Continue"
$script:State = $null
$script:RpcFailStreak = 0
$script:AbortRound = $false
$script:StopAfterRound = $false

# ==================== HELPER DASAR ====================
function Write-Log([string]$Msg) {
  $line = "[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Msg
  Write-Host $line
  Add-Content -Path $LogFile -Value $line -Encoding ASCII
}

function To-IsoUtc([DateTime]$Dt) {
  return $Dt.ToUniversalTime().ToString("o")
}

function Parse-IsoUtc($S) {
  if (-not $S) { return $null }
  try {
    return [DateTimeOffset]::Parse([string]$S, [Globalization.CultureInfo]::InvariantCulture).UtcDateTime
  } catch { return $null }
}

function Fmt-Flop($V) {
  if ($null -eq $V) { return "?" }
  return ([double]$V).ToString("0.0000", [Globalization.CultureInfo]::InvariantCulture)
}

function Fmt-Voucher($V) {
  if ($null -eq $V) { return "tidak terbaca" }
  return ([double]$V).ToString("0.####", [Globalization.CultureInfo]::InvariantCulture)
}

function Short-Addr($A) {
  if (-not $A -or $A.Length -lt 14) { return "$A" }
  return $A.Substring(0, 8) + "..." + $A.Substring($A.Length - 4)
}

function Truncate([string]$S, [int]$N) {
  if (-not $S) { return "" }
  if ($S.Length -le $N) { return $S }
  return $S.Substring(0, $N) + "..."
}

function Get-FieldString($Obj, [string[]]$Names) {
  if ($null -eq $Obj) { return $null }
  foreach ($n in $Names) {
    $p = $Obj.PSObject.Properties[$n]
    if ($p -and ($p.Value -is [string]) -and $p.Value.Length -gt 0) { return $p.Value }
  }
  return $null
}

function Get-FieldNumber($Obj, [string[]]$Names) {
  if ($null -eq $Obj) { return $null }
  foreach ($n in $Names) {
    $p = $Obj.PSObject.Properties[$n]
    if ($p -and $null -ne $p.Value -and -not (($p.Value -is [string]) -and $p.Value.Length -eq 0)) {
      try { return [double]$p.Value } catch { }
    }
  }
  return $null
}

# ==================== STATE ====================
function New-DefaultState {
  return [PSCustomObject]@{
    version                = 1
    createdUtc             = To-IsoUtc ([DateTime]::UtcNow)
    lastGrantUtc           = $null
    settledSpendSinceGrant = 0.0
    spendGateExtra         = 0.0
    vouchersLast           = $null
    balanceLast            = $null
    blockLast              = $null
    pendingNonce           = $null
    ipCooldownUntilUtc     = $null
    nextClaimAttemptUtc    = $null
    trackedChannels        = @()
    minerCooldowns         = [PSCustomObject]@{}
    totals                 = [PSCustomObject]@{
      grants           = 0
      sessionsSettled  = 0
      sessionsFailed   = 0
      reclaims         = 0
      totalSettledSpend = 0.0
    }
  }
}

function Ensure-Prop($Obj, [string]$Name, $Default) {
  if ($null -eq $Obj.PSObject.Properties[$Name]) {
    $Obj | Add-Member -NotePropertyName $Name -NotePropertyValue $Default
  }
}

function Load-State {
  if (Test-Path $StateFile) {
    try {
      $s = (Get-Content $StateFile -Raw) | ConvertFrom-Json
      Ensure-Prop $s "lastGrantUtc" $null
      Ensure-Prop $s "settledSpendSinceGrant" 0.0
      Ensure-Prop $s "spendGateExtra" 0.0
      Ensure-Prop $s "vouchersLast" $null
      Ensure-Prop $s "balanceLast" $null
      Ensure-Prop $s "blockLast" $null
      Ensure-Prop $s "pendingNonce" $null
      Ensure-Prop $s "ipCooldownUntilUtc" $null
      Ensure-Prop $s "nextClaimAttemptUtc" $null
      Ensure-Prop $s "trackedChannels" @()
      Ensure-Prop $s "minerCooldowns" ([PSCustomObject]@{})
      Ensure-Prop $s "totals" ([PSCustomObject]@{ grants = 0; sessionsSettled = 0; sessionsFailed = 0; reclaims = 0; totalSettledSpend = 0.0 })
      $s.trackedChannels = @($s.trackedChannels | Where-Object { $_ })
      return $s
    } catch {
      Write-Log ("state.json rusak, dibuat ulang dari nol: " + $_.Exception.Message)
    }
  }
  return New-DefaultState
}

function Save-State {
  $tmp = "$StateFile.tmp"
  $script:State | ConvertTo-Json -Depth 8 | Set-Content -Path $tmp -Encoding UTF8
  Move-Item -Path $tmp -Destination $StateFile -Force
}

# ==================== COOLDOWN MINER ====================
function Get-MinerCooldown($Addr) {
  $p = $script:State.minerCooldowns.PSObject.Properties[$Addr]
  if ($p) { return $p.Value }
  return $null
}

function Set-MinerCooldown($Addr, $UntilIso, [int]$Fails, [string]$Reason) {
  $entry = [PSCustomObject]@{ untilUtc = $UntilIso; fails = $Fails; reason = $Reason }
  $existing = $script:State.minerCooldowns.PSObject.Properties[$Addr]
  if ($existing) { $existing.Value = $entry }
  else { $script:State.minerCooldowns | Add-Member -NotePropertyName $Addr -NotePropertyValue $entry }
}

function Set-MinerFailure($Addr, [string]$Reason) {
  $cd = Get-MinerCooldown $Addr
  $fails = 1
  if ($cd -and $cd.fails) { $fails = [int]$cd.fails + 1 }
  $hours = [Math]::Min(2 * [Math]::Pow(2, $fails - 1), 12)
  $until = ([DateTime]::UtcNow).AddHours($hours)
  Set-MinerCooldown $Addr (To-IsoUtc $until) $fails $Reason
  Save-State
  Write-Log ("miner " + (Short-Addr $Addr) + " masuk cooldown " + $hours + " jam (kegagalan ke-" + $fails + "): " + $Reason)
}

function Clear-MinerCooldown($Addr) {
  $cd = Get-MinerCooldown $Addr
  if ($cd) {
    Set-MinerCooldown $Addr $null 0 ""
    Save-State
  }
}

function Test-MinerCooling($Addr) {
  $cd = Get-MinerCooldown $Addr
  if ($cd -and $cd.untilUtc) {
    $u = Parse-IsoUtc $cd.untilUtc
    if ($u -and ([DateTime]::UtcNow) -lt $u) { return $true }
  }
  return $false
}

function Test-Blacklisted($Miner) {
  foreach ($b in $BLACKLIST) {
    if (-not $b) { continue }
    if ($Miner.Address -and $Miner.Address.StartsWith($b)) { return $true }
    if ($Miner.Endpoint -and $Miner.Endpoint.IndexOf($b, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    if ($Miner.Name -and $Miner.Name -eq $b) { return $true }
  }
  return $false
}

# ==================== CEK STATE (saldo + voucher) ====================
function Invoke-CheckState {
  try {
    $out = & node $CheckStateJs 2>&1 | Out-String
  } catch {
    Write-Log ("check-state gagal dijalankan: " + $_.Exception.Message)
    return $null
  }
  $line = $null
  foreach ($l in ($out -split "`n")) {
    $t = $l.Trim()
    if ($t.StartsWith("{")) { $line = $t }
  }
  if (-not $line) { return $null }
  try { $j = $line | ConvertFrom-Json } catch { return $null }
  if (-not $j.ok) { return $null }
  return $j
}

function Update-BalanceFromCheck($Chk) {
  $script:State.balanceLast = [double]$Chk.freeFlop
  $script:State.blockLast = [int]$Chk.block
  if ($null -ne $Chk.vouchers) { $script:State.vouchersLast = [double]$Chk.vouchers }
  Save-State
}

# ==================== FASE KLAIM ====================
# Mekanisme inti sama persis dengan flop-faucet-loop.ps1: perintah CLI
# yang sama, nonce kegagalan dipakai sekali untuk rekonsiliasi,
# retry_after_seconds dihormati, 503 minimal 30 detik, 429 ditambah
# buffer 30 detik, jitter 0-5 detik. Bedanya untuk bot beronde:
# ip_cooldown dan waktu tunggu panjang DISIMPAN di state (bukan
# ditunggu sebaris berjam-jam), dan jumlah percobaan per ronde dibatasi.
# Hasil: granted | spend_missing | cooldown | busy | skipped
function Invoke-ClaimPhase {
  $now = [DateTime]::UtcNow

  if ($script:State.ipCooldownUntilUtc) {
    $cd = Parse-IsoUtc $script:State.ipCooldownUntilUtc
    if ($cd -and $now -lt $cd) {
      Write-Log ("klaim dilewati: ip_cooldown tersimpan sampai " + $script:State.ipCooldownUntilUtc + " UTC")
      return "cooldown"
    }
  }
  if ($script:State.nextClaimAttemptUtc) {
    $na = Parse-IsoUtc $script:State.nextClaimAttemptUtc
    if ($na -and $now -lt $na) {
      Write-Log ("klaim dilewati: percobaan berikut baru pada " + $script:State.nextClaimAttemptUtc + " UTC (retry_after faucet)")
      return "busy"
    }
  }

  $neverGranted = ($null -eq $script:State.lastGrantUtc)
  $windowOk = $true
  if (-not $neverGranted) {
    $lg = Parse-IsoUtc $script:State.lastGrantUtc
    if ($lg) { $windowOk = (($now - $lg).TotalSeconds -ge (86400 - 300)) }
  }
  $need = 0.5 + [double]$script:State.spendGateExtra
  $spendOk = $neverGranted -or ([double]$script:State.settledSpendSinceGrant -ge $need)

  if (-not ($windowOk -and $spendOk)) {
    if (-not $windowOk) { Write-Log "klaim dilewati: jendela 24 jam sejak grant terakhir belum terbuka" }
    if (-not $spendOk) {
      Write-Log ("klaim dilewati: belanja settle sejak grant terakhir " + (Fmt-Flop $script:State.settledSpendSinceGrant) + " FLOP < syarat " + (Fmt-Flop $need) + " FLOP (gerbang faucet 0,5 FLOP)")
    }
    return "skipped"
  }

  $rawLogged = $false
  for ($i = 1; $i -le $CLAIM_MAX_ATTEMPTS; $i++) {
    $ts = Get-Date -Format "HH:mm:ss"
    $nonceArg = if ($script:State.pendingNonce) { " --nonce $($script:State.pendingNonce)" } else { "" }
    $raw = cmd /c "npx --yes @flop-labs/cli@$CLI_VERSION --network testnet --keystore `"$Keystore`" --password-env FLOP_PW faucet request --json$nonceArg 2>&1"
    $text = ($raw | Out-String)
    $json = $null
    $start = $text.IndexOf("{")
    if ($start -ge 0) { try { $json = $text.Substring($start) | ConvertFrom-Json } catch { } }

    if ($json -and $json.status -eq 200) {
      Write-Log "[$ts] claim attempt $i `"status`": 200"
      Write-Log "*** GRANT LANDED ***"
      if ($json.amount) { Write-Log ("jumlah grant: " + $json.amount + " FLOP") }
      $script:State.lastGrantUtc = To-IsoUtc ([DateTime]::UtcNow)
      $script:State.settledSpendSinceGrant = 0.0
      $script:State.spendGateExtra = 0.0
      $script:State.pendingNonce = $null
      $script:State.nextClaimAttemptUtc = $null
      $script:State.totals.grants = [int]$script:State.totals.grants + 1
      Save-State
      return "granted"
    }

    $status = if ($json -and $null -ne $json.status -and ([string]$json.status).Length -gt 0) { $json.status } else { "?" }
    $reason = if ($json -and $json.reason) { $json.reason } elseif ($json -and $json.error) { $json.error } else { "unknown" }
    if ($status -eq "?") {
      # Status kosong/hilang terlihat di log run pertama (percobaan
      # ke-12): perlakukan sebagai percobaan transient biasa dengan
      # jeda normal di bawah, dan catat respons mentah sekali per
      # ronde untuk diagnosis.
      if (-not $rawLogged) {
        Write-Log ("klaim: respons faucet tanpa status (transient) - mentah: " + (Truncate (($text -replace "\s+", " ")) 300))
        $rawLogged = $true
      }
    }
    Write-Log "[$ts] claim attempt $i `"status`": $status `"reason`": `"$reason`""

    if ($reason -eq "agent_spend_missing") {
      Write-Log "*** GERBANG BELANJA: faucet menyatakan belanja settle belum cukup (403 agent_spend_missing). Bot lanjut ke fase belanja; klaim dicoba lagi setelah belanja settle bertambah 0,5 FLOP dari titik ini. ***"
      $script:State.spendGateExtra = [double]$script:State.settledSpendSinceGrant
      Save-State
      return "spend_missing"
    }
    if ($reason -eq "ip_cooldown") {
      $cdWait = 600
      if ($json -and $json.retry_after_seconds) { $cdWait = [int]$json.retry_after_seconds }
      $script:State.ipCooldownUntilUtc = To-IsoUtc (([DateTime]::UtcNow).AddSeconds($cdWait))
      Save-State
      Write-Log ("ip_cooldown: cooldown grant 24 jam belum selesai - tersimpan sampai " + $script:State.ipCooldownUntilUtc + " UTC; ronde-ronde berikut melewati klaim sampai lewat (loop tidak berhenti)")
      return "cooldown"
    }

    # Nonce dari kegagalan yang sempat mencapai faucet dipakai sekali
    # untuk rekonsiliasi percobaan berikut (disimpan di state supaya
    # aman dari restart bot).
    $script:State.pendingNonce = if ($json -and $json.nonce) { $json.nonce } else { $null }
    Save-State

    $wait = 60
    if ($json -and $json.retry_after_seconds) { $wait = [int]$json.retry_after_seconds }
    if ($status -eq 503 -and $wait -lt 30) { $wait = 30 }
    if ($status -eq 429) { $wait += 30 }
    $wait += Get-Random -Minimum 0 -Maximum 6

    if ($wait -gt $CLAIM_INLINE_WAIT_CAP_SEC) {
      $script:State.nextClaimAttemptUtc = To-IsoUtc (([DateTime]::UtcNow).AddSeconds($wait))
      Save-State
      Write-Log ("faucet meminta tunggu $wait detik (di atas batas tunggu sebaris $CLAIM_INLINE_WAIT_CAP_SEC) - waktu percobaan berikut disimpan di state, ronde ini selesai")
      return "busy"
    }
    Start-Sleep -Seconds $wait
    if (Test-Path $StopFile) { return "busy" }
  }
  Write-Log "klaim: batas percobaan per ronde tercapai - dilanjutkan ronde berikut"
  return "busy"
}

# ==================== PELACAKAN CHANNEL ====================
function Find-ChannelId([string]$Text) {
  if (-not $Text) { return $null }
  $m = [regex]::Match($Text, '"channel"\s*:\s*"(0x[0-9a-fA-F]{64})"')
  if ($m.Success) { return $m.Groups[1].Value.ToLower() }
  $m2 = [regex]::Match($Text, 'channel[^0-9a-fA-F]{0,20}(0x[0-9a-fA-F]{64})', [Text.RegularExpressions.RegexOptions]::IgnoreCase)
  if ($m2.Success) { return $m2.Groups[1].Value.ToLower() }
  # Fallback longgar (perbaikan 10 Des): hex 0x+64 pertama di teks.
  # Pola berkunci "channel" di atas selalu didahulukan; id hasil
  # fallback tetap dicatat ke state - housekeeping akan menandainya
  # "missing" bila ternyata bukan channel.
  $m3 = [regex]::Match($Text, '(0x[0-9a-fA-F]{64})')
  if ($m3.Success) { return $m3.Groups[1].Value.ToLower() }
  return $null
}

function Add-TrackedChannel($Cid, $Miner) {
  foreach ($c in @($script:State.trackedChannels)) {
    if ($c.id -eq $Cid) { return }
  }
  $now = [DateTime]::UtcNow
  $entry = [PSCustomObject]@{
    id                = $Cid
    miner             = $Miner.Address
    minerName         = $Miner.Name
    openedUtc         = To-IsoUtc $now
    expiryEstimateUtc = To-IsoUtc ($now.AddMinutes(25))
    expiryBlock       = $null
    status            = "open"
    settleTx          = $null
  }
  $script:State.trackedChannels = @($script:State.trackedChannels) + $entry
  Save-State
  Write-Log ("channel tercatat di state SEGERA: " + $Cid + " (miner " + $Miner.Name + ")")
}

function Set-ChannelStatus($Cid, [string]$Status, $SettleTx) {
  foreach ($c in @($script:State.trackedChannels)) {
    if ($c.id -eq $Cid) {
      $c.status = $Status
      if ($SettleTx) { $c.settleTx = $SettleTx }
    }
  }
  Save-State
}

# ==================== PICK MINER ====================
# Skema JSON endpoint pick TERKONFIRMASI dari log run pertama
# 10 Des 2026: {"model","miner","endpoint","max_flop",
# "min_escrow_flop","waiting","in_progress","note","command"} di
# tingkat atas. Parser mengutamakan nama field terkonfirmasi itu dan
# mempertahankan fallback ringan (varian nama + objek miner
# bersarang) untuk berjaga bila direktori berubah lagi. Keluaran
# mentah pick pertama tiap fase belanja tetap ditulis ke log.
function Get-PickMiner {
  $flopParam = $ESCROW_FLOP.ToString("0.##", [Globalization.CultureInfo]::InvariantCulture)
  $url = $PICK_URL_BASE + "?model=" + $MODEL + "&flop=" + $flopParam
  try {
    $resp = Invoke-RestMethod -Uri $url -Method Get -TimeoutSec 25 -UseBasicParsing
  } catch {
    Write-Log ("pick gagal: " + $_.Exception.Message)
    return $null
  }
  if ($null -eq $resp) { return $null }

  $addr = Get-FieldString $resp @("minerAddress", "miner_address", "address", "ss58", "account")
  if (-not $addr -and ($resp.miner -is [string])) { $addr = $resp.miner }
  if (-not $addr -and $resp.miner) { $addr = Get-FieldString $resp.miner @("address", "ss58", "minerAddress", "account") }

  $endpoint = Get-FieldString $resp @("endpoint", "url", "baseUrl", "minerEndpoint")
  if (-not $endpoint -and $resp.miner) { $endpoint = Get-FieldString $resp.miner @("endpoint", "url", "baseUrl") }

  $name = Get-FieldString $resp @("name", "minerName", "id")
  if (-not $name -and $resp.miner) { $name = Get-FieldString $resp.miner @("name", "id") }
  if (-not $name -and $endpoint) {
    try { $name = ([Uri]$endpoint).Host.Split(".")[0] } catch { $name = "?" }
  }

  $minEscrow = Get-FieldNumber $resp @("min_escrow_flop", "minEscrowFlop", "min_escrow", "minEscrow")
  if ($null -eq $minEscrow -and $resp.miner) { $minEscrow = Get-FieldNumber $resp.miner @("min_escrow_flop", "minEscrowFlop", "min_escrow", "minEscrow") }

  $inProgress = Get-FieldNumber $resp @("in_progress", "inProgress", "inprogress")
  if ($null -eq $inProgress -and $resp.miner) { $inProgress = Get-FieldNumber $resp.miner @("in_progress", "inProgress", "inprogress") }

  if (-not $addr -or -not $endpoint) {
    Write-Log ("pick tidak terbaca (alamat/endpoint kosong). Mentah: " + (Truncate (($resp | ConvertTo-Json -Depth 6 -Compress)) 400))
    return $null
  }
  return @{
    Address = $addr
    Endpoint = $endpoint
    Name = $name
    MinEscrowFlop = $minEscrow
    InProgress = $inProgress
    RawJson = ($resp | ConvertTo-Json -Depth 6 -Compress)
  }
}

# ==================== SESI INFERENSI ====================
# Bentuk perintah persis metode terbukti kita: CLI resmi, --via force,
# miner + endpoint publik dari pick, escrow dari konfigurasi.
# Keluaran dialihkan ke file dan DIPANTAU selama sesi berjalan: id
# channel dicatat ke state begitu muncul. Timeout keras: pohon proses
# dimatikan dengan taskkill /T /F.
function Invoke-SessionRun($Miner, [double]$EscrowFlop) {
  $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
  $outPath = Join-Path $ScriptRoot "session-out-$stamp.txt"
  $errPath = Join-Path $ScriptRoot "session-err-$stamp.txt"
  $escrowStr = $EscrowFlop.ToString("0.##", [Globalization.CultureInfo]::InvariantCulture)
  $cmdLine = "npx --yes @flop-labs/cli@$CLI_VERSION --network testnet --keystore `"$Keystore`" --password-env FLOP_PW session run --via force --miner $($Miner.Address) --endpoint $($Miner.Endpoint) --model $MODEL --max-flop $escrowStr --max-tokens $MAX_TOKENS --max-duration $MAX_DURATION_SEC --prompt `"$PROMPT_TEXT`" --json"

  Write-Log ("sesi mulai: miner " + $Miner.Name + " (" + (Short-Addr $Miner.Address) + ") escrow " + $escrowStr + " FLOP endpoint " + $Miner.Endpoint)
  try {
    $proc = Start-Process -FilePath "cmd.exe" -ArgumentList ("/c " + $cmdLine) -RedirectStandardOutput $outPath -RedirectStandardError $errPath -PassThru -WindowStyle Hidden
  } catch {
    Write-Log ("sesi GAGAL diluncurkan: " + $_.Exception.Message)
    return @{ Text = ("LAUNCH ERROR: " + $_.Exception.Message); TimedOut = $false; ChannelId = $null; OutPath = $outPath }
  }

  $started = Get-Date
  $timedOut = $false
  $channelRecorded = $null
  while (-not $proc.HasExited) {
    if (((Get-Date) - $started).TotalMinutes -ge $SESSION_TIMEOUT_MIN) {
      $timedOut = $true
      Write-Log ("TIMEOUT: sesi melewati $SESSION_TIMEOUT_MIN menit - pohon proses dimatikan")
      & taskkill /PID $proc.Id /T /F | Out-Null
      Start-Sleep -Seconds 3
      break
    }
    Start-Sleep -Seconds 5
    $proc.Refresh()
    if (-not $channelRecorded) {
      # Pindai stdout DAN stderr selama sesi berjalan (perbaikan
      # 10 Des: sebelumnya hanya stdout) supaya id channel tertangkap
      # sebelum timeout bila CLI menulisnya ke salah satu aliran.
      $partial = ""
      if (Test-Path $outPath) { $partial += (Get-Content $outPath -Raw -ErrorAction SilentlyContinue) }
      if (Test-Path $errPath) { $partial += "`n" + (Get-Content $errPath -Raw -ErrorAction SilentlyContinue) }
      $cid = Find-ChannelId $partial
      if ($cid) {
        $channelRecorded = $cid
        Add-TrackedChannel $cid $Miner
      }
    }
  }

  $text = ""
  if (Test-Path $outPath) { $text += (Get-Content $outPath -Raw -ErrorAction SilentlyContinue) }
  if (Test-Path $errPath) {
    $errText = Get-Content $errPath -Raw -ErrorAction SilentlyContinue
    if ($errText) { $text += "`n" + $errText }
  }
  if (-not $channelRecorded) {
    $cid2 = Find-ChannelId $text
    if ($cid2) {
      $channelRecorded = $cid2
      Add-TrackedChannel $cid2 $Miner
    }
  }
  return @{ Text = $text; TimedOut = $timedOut; ChannelId = $channelRecorded; OutPath = $outPath }
}

# Settle hanya diakui bila KEEMPAT bukti ada: reply + channel +
# settle_tx + cooperative true (pola verifikasi 8 Des 2026). Nama
# field dicoba beberapa varian yang tercatat/masuk akal, di tingkat
# atas maupun satu tingkat bersarang, plus fallback regex pada teks.
function Parse-Settle([string]$Text) {
  $res = @{ Verified = $false; Channel = $null; SettleTx = $null; Cooperative = $false; ReplyPresent = $false; VerifiedTurns = $null }
  if (-not $Text) { return $res }

  $json = $null
  $start = $Text.IndexOf("{")
  $end = $Text.LastIndexOf("}")
  if ($start -ge 0 -and $end -gt $start) {
    try { $json = $Text.Substring($start, $end - $start + 1) | ConvertFrom-Json } catch { }
  }
  if ($json) {
    $bags = @($json)
    foreach ($k in @("result", "session", "settlement", "data")) {
      $p = $json.PSObject.Properties[$k]
      if ($p -and $p.Value) { $bags += $p.Value }
    }
    foreach ($b in $bags) {
      if (-not $res.Channel) {
        $v = Get-FieldString $b @("channel", "channel_id", "channelId")
        if ($v) { $res.Channel = $v.ToLower() }
      }
      if (-not $res.SettleTx) {
        $v = Get-FieldString $b @("settle_tx", "settleTx", "settlement_tx", "settlementTx", "settle_transaction")
        if ($v) { $res.SettleTx = $v }
      }
      $cp = $b.PSObject.Properties["cooperative"]
      if ($cp -and $cp.Value -eq $true) { $res.Cooperative = $true }
      foreach ($f in @("reply", "response", "output", "answer")) {
        $p2 = $b.PSObject.Properties[$f]
        if ($p2 -and $p2.Value) { $res.ReplyPresent = $true }
      }
      $vt = $b.PSObject.Properties["verified_turns"]
      if ($vt) { $res.VerifiedTurns = $vt.Value }
      $vt2 = $b.PSObject.Properties["verifiedTurns"]
      if ($vt2) { $res.VerifiedTurns = $vt2.Value }
    }
  }
  if (-not $res.Channel) { $res.Channel = Find-ChannelId $Text }
  if (-not $res.SettleTx) {
    $m = [regex]::Match($Text, '"settle_tx"\s*:\s*"(0x[0-9a-fA-F]{64})"')
    if ($m.Success) { $res.SettleTx = $m.Groups[1].Value }
  }
  if (-not $res.Cooperative -and $Text -match '"cooperative"\s*:\s*true') { $res.Cooperative = $true }
  if (-not $res.ReplyPresent -and $Text -match '"reply"\s*:') { $res.ReplyPresent = $true }

  $res.Verified = ($res.ReplyPresent -and $res.Channel -and $res.SettleTx -and $res.Cooperative)
  return $res
}

# ==================== RECLAIM ====================
function Invoke-Reclaim($ChannelId, [bool]$DryRun) {
  $env:FLOP_KEYSTORE = $Keystore
  $argList = @($ReclaimJs)
  if ($DryRun) { $argList += "--dry-run" }
  $argList += $ChannelId
  try {
    $out = & node @argList 2>&1 | Out-String
  } catch {
    Write-Log ("reclaim-once gagal dijalankan: " + $_.Exception.Message)
    return $null
  }
  $resLine = $null
  foreach ($l in ($out -split "`n")) {
    $t = $l.Trim()
    if ($t.StartsWith("RESULT ")) { $resLine = $t.Substring(7) }
  }
  if (-not $resLine) {
    Write-Log ("reclaim: keluaran tidak terbaca untuk channel " + $ChannelId)
    return $null
  }
  try { return ($resLine | ConvertFrom-Json) } catch { return $null }
}

# Di awal fase belanja: channel tercatat yang masih terbuka menahan
# sesi baru (pola 8 Des: jangan buka sesi baru sebelum escrow jelas).
# Status dibaca per id dari chain (BUKAN channel list). Yang sudah
# expired di-reclaim live; fee di atas saldo bebas = reclaim ditunda.
# Hasil $true = belanja boleh lanjut.
function Invoke-ChannelHousekeeping {
  $open = @($script:State.trackedChannels | Where-Object { $_.status -eq "open" -or $_.status -eq "unknown" })
  if ($open.Count -eq 0) { return $true }
  foreach ($c in $open) {
    $dry = Invoke-Reclaim $c.id $true
    if ($null -eq $dry) {
      Write-Log ("channel " + $c.id + ": status on-chain tidak terbaca - fase belanja ditunda ronde ini")
      return $false
    }
    if ($dry.status -eq "closed" -or $dry.status -eq "missing") {
      Set-ChannelStatus $c.id $dry.status $null
      Write-Log ("channel " + $c.id + " ternyata sudah " + $dry.status + " di chain - ditandai selesai di state")
      continue
    }
    if ($dry.status -eq "agent_mismatch") {
      Set-ChannelStatus $c.id "agent_mismatch" $null
      Write-Log ("PERINGATAN: channel " + $c.id + " agent on-chain-nya BUKAN wallet kita - ditandai, perlu pemeriksaan manual")
      continue
    }
    if ($dry.status -eq "error") {
      Write-Log ("channel " + $c.id + ": reclaim-once error (" + $dry.reason + ") - fase belanja ditunda ronde ini")
      return $false
    }
    if ($dry.eligible -eq $true) {
      Write-Log ("channel " + $c.id + " sudah expired - reclaim live (kutipan fee " + (Fmt-Flop $dry.feeFlop) + " FLOP)")
      $live = Invoke-Reclaim $c.id $false
      if ($live -and $live.status -eq "reclaimed") {
        Set-ChannelStatus $c.id "reclaimed" $null
        $script:State.totals.reclaims = [int]$script:State.totals.reclaims + 1
        Save-State
        Write-Log ("reclaim berhasil: escrow channel " + $c.id + " kembali ke wallet")
        continue
      }
      if ($live -and $live.status -eq "fee_too_high") {
        Write-Log "reclaim ditunda: fee lebih besar dari saldo bebas"
        return $false
      }
      Write-Log ("reclaim tidak tuntas untuk channel " + $c.id + " - fase belanja ditunda ronde ini")
      return $false
    }
    Write-Log ("channel " + $c.id + " masih terbuka dan belum expired - menunggu; fase belanja ditunda ronde ini")
    return $false
  }
  return $true
}

# ==================== FASE BELANJA ====================
function Invoke-SpendPhase {
  if (-not (Invoke-ChannelHousekeeping)) { return }
  $settledThisPhase = 0
  while ($true) {
    if (Test-Path $StopFile) { Write-Log "stop.txt terlihat - fase belanja berhenti"; return }
    if ($settledThisPhase -ge $MAX_SESSIONS_PER_CYCLE) {
      Write-Log ("batas sesi per siklus tercapai (" + $MAX_SESSIONS_PER_CYCLE + " sesi settle)")
      return
    }
    if ([double]$script:State.settledSpendSinceGrant -ge $SPEND_TARGET_FLOP) {
      Write-Log ("target belanja siklus tercapai: " + (Fmt-Flop $script:State.settledSpendSinceGrant) + " FLOP >= " + (Fmt-Flop $SPEND_TARGET_FLOP) + " FLOP")
      return
    }

    $chk = Invoke-CheckState
    if ($null -eq $chk) {
      $script:RpcFailStreak++
      Write-Log ("cek saldo gagal di fase belanja (RPC?) - streak " + $script:RpcFailStreak)
      if ($script:RpcFailStreak -ge 3) {
        Write-Log "RPC tidak terjangkau 3x berturut-turut - ronde diakhiri diam-diam"
        $script:AbortRound = $true
      }
      return
    }
    $script:RpcFailStreak = 0
    Update-BalanceFromCheck $chk

    $free = [double]$chk.freeFlop
    if (-not ($free -gt ($ESCROW_MAX_FLOP + $RESERVE_FLOP))) {
      Write-Log ("saldo bebas " + (Fmt-Flop $free) + " FLOP tidak cukup untuk sesi baru (syarat: > escrow maks " + (Fmt-Flop $ESCROW_MAX_FLOP) + " + cadangan " + (Fmt-Flop $RESERVE_FLOP) + ")")
      return
    }

    # Pilih miner SEGAR dari direktori untuk sesi ini. Pick yang kena
    # blacklist/cooldown/min-escrow di atas cap/miner sibuk
    # (in_progress di atas MAX_IN_PROGRESS) dihitung "dilewati";
    # miner SAMA yang dilewati 2x berturut-turut mengakhiri fase
    # belanja ronde ini (direktori cenderung mengembalikan miner yang
    # sama berulang - terlihat di log run pertama: m2 5x).
    $miner = $null
    $effEscrow = $ESCROW_FLOP
    $skipAddr = $null
    $skipCount = 0
    $minEscrowSeen = $null
    $minEscrowSkipLogged = $false
    for ($t = 1; $t -le 5; $t++) {
      $cand = Get-PickMiner
      if ($null -eq $cand) { break }
      if ($t -eq 1) { Write-Log ("pick mentah (verifikasi format): " + (Truncate $cand.RawJson 400)) }

      $skipReason = $null
      if (Test-Blacklisted $cand) { $skipReason = "blacklist" }
      elseif (Test-MinerCooling $cand.Address) { $skipReason = "cooldown" }
      elseif ($null -ne $cand.MinEscrowFlop -and $cand.MinEscrowFlop -gt $ESCROW_MAX_FLOP) {
        $skipReason = "min-escrow"
        if ($null -eq $minEscrowSeen -or $cand.MinEscrowFlop -lt $minEscrowSeen) { $minEscrowSeen = $cand.MinEscrowFlop }
      }
      elseif ($null -ne $cand.InProgress -and $cand.InProgress -gt $MAX_IN_PROGRESS) { $skipReason = "sibuk" }

      if ($skipReason) {
        if ($skipReason -eq "blacklist") {
          Write-Log ("pick kena blacklist: " + $cand.Name + " (" + (Short-Addr $cand.Address) + ") - ambil pick lagi")
        } elseif ($skipReason -eq "cooldown") {
          Write-Log ("pick sedang cooldown: " + $cand.Name + " (" + (Short-Addr $cand.Address) + ") - ambil pick lagi")
        } elseif ($skipReason -eq "sibuk") {
          Write-Log ("miner " + $cand.Name + " sibuk (in_progress " + [int]$cand.InProgress + " > maks " + $MAX_IN_PROGRESS + ") - dilewati, ambil pick lagi")
        } elseif (-not $minEscrowSkipLogged) {
          Write-Log ("direktori: escrow minimum miner ini " + (Fmt-Flop $cand.MinEscrowFlop) + " FLOP di atas cap kita " + (Fmt-Flop $ESCROW_MAX_FLOP) + " FLOP - dilewati")
          $minEscrowSkipLogged = $true
        }
        if ($skipAddr -eq $cand.Address) { $skipCount++ } else { $skipAddr = $cand.Address; $skipCount = 1 }
        if ($skipCount -ge 2) {
          Write-Log ("miner yang sama dilewati 2x berturut-turut (" + $skipReason + ") - berhenti ambil pick ronde ini")
          break
        }
        Start-Sleep -Seconds 3
        continue
      }

      # Escrow efektif: hormati minimum miner bila di atas keinginan
      # kita, selama masih di bawah plafon keras ESCROW_MAX_FLOP.
      if ($null -ne $cand.MinEscrowFlop -and $cand.MinEscrowFlop -gt $effEscrow) {
        $effEscrow = [double]$cand.MinEscrowFlop
        Write-Log ("escrow efektif dinaikkan ke minimum miner: " + (Fmt-Flop $effEscrow) + " FLOP")
      }
      $miner = $cand
      break
    }
    if ($null -eq $miner) {
      if ($null -ne $minEscrowSeen) {
        Write-Log ("tidak ada miner yang bisa dipakai - escrow minimum direktori saat ini " + (Fmt-Flop $minEscrowSeen) + " FLOP, di atas cap kita " + (Fmt-Flop $ESCROW_MAX_FLOP) + " FLOP; fase belanja selesai ronde ini")
      } else {
        Write-Log "tidak ada miner yang bisa dipakai dari direktori pick - fase belanja selesai ronde ini"
      }
      return
    }
    if (-not ($free -gt ($effEscrow + $RESERVE_FLOP))) {
      Write-Log ("saldo bebas " + (Fmt-Flop $free) + " FLOP tidak cukup untuk escrow efektif " + (Fmt-Flop $effEscrow) + " + cadangan " + (Fmt-Flop $RESERVE_FLOP) + " - fase belanja selesai ronde ini")
      return
    }

    $run = Invoke-SessionRun $miner $effEscrow

    if ($run.TimedOut) {
      Set-MinerFailure $miner.Address "timeout sesi (CLI menggantung)"
      $script:State.totals.sessionsFailed = [int]$script:State.totals.sessionsFailed + 1
      Save-State
      if ($run.ChannelId) {
        Write-Log ("sesi TIMEOUT; channel " + $run.ChannelId + " sudah tercatat di state dan akan dicek/reclaim ronde berikut")
      } else {
        Write-Log "sesi TIMEOUT tanpa id channel yang terbaca - pantau saldo; jangan buka sesi baru sebelum jelas"
      }
      Write-Log "fase belanja BERHENTI ronde ini setelah timeout (pelajaran 9 Des: jangan rantai percobaan buta)"
      if ($TEST_SINGLE_SESSION -eq 1) {
        $script:StopAfterRound = $true
        Write-Log "TEST_SINGLE_SESSION aktif: satu sesi (timeout) selesai - bot berhenti sendiri setelah ronde ini"
      }
      return
    }

    $parsed = Parse-Settle $run.Text
    if ($parsed.Verified) {
      $script:State.settledSpendSinceGrant = [double]$script:State.settledSpendSinceGrant + $effEscrow
      $script:State.totals.sessionsSettled = [int]$script:State.totals.sessionsSettled + 1
      $script:State.totals.totalSettledSpend = [double]$script:State.totals.totalSettledSpend + $effEscrow
      if ($parsed.Channel) { Set-ChannelStatus $parsed.Channel "settled" $parsed.SettleTx }
      Clear-MinerCooldown $miner.Address
      Save-State
      $settledThisPhase++
      Write-Log ("SESI SETTLE: miner " + $miner.Name + " channel " + $parsed.Channel + " settle_tx " + $parsed.SettleTx + " | belanja settle sejak grant: " + (Fmt-Flop $script:State.settledSpendSinceGrant) + " FLOP")
      if ($TEST_SINGLE_SESSION -eq 1) {
        $script:StopAfterRound = $true
        Write-Log "TEST_SINGLE_SESSION aktif: satu sesi (settle) selesai - bot berhenti sendiri setelah ronde ini"
        return
      }
      Start-Sleep -Seconds 5
      continue
    }

    # Settle tidak terverifikasi: catat kegagalan, dinginkan miner,
    # berhenti ronde ini (tidak ada rantai percobaan buta).
    Set-MinerFailure $miner.Address "settle tidak terverifikasi"
    $script:State.totals.sessionsFailed = [int]$script:State.totals.sessionsFailed + 1
    Save-State
    if ($run.Text -match "rpc|unreachable") {
      $script:RpcFailStreak++
      if ($script:RpcFailStreak -ge 3) {
        Write-Log "RPC tidak terjangkau 3x berturut-turut - ronde diakhiri"
        $script:AbortRound = $true
        return
      }
    }
    Write-Log "sesi TIDAK settle terverifikasi - fase belanja berhenti ronde ini"
    Write-Log ("cuplikan keluaran sesi: " + (Truncate (($run.Text -replace "\s+", " ")) 300))
    if ($TEST_SINGLE_SESSION -eq 1) {
      $script:StopAfterRound = $true
      Write-Log "TEST_SINGLE_SESSION aktif: satu sesi (tidak terverifikasi) selesai - bot berhenti sendiri setelah ronde ini"
    }
    return
  }
}

# ==================== RONDE ====================
function Invoke-Round {
  $script:AbortRound = $false
  Write-Log "=== ronde mulai ==="

  $chk = Invoke-CheckState
  if ($null -eq $chk) {
    $script:RpcFailStreak++
    Write-Log ("cek state gagal (RPC tidak terjangkau?) - streak " + $script:RpcFailStreak)
    if ($script:RpcFailStreak -ge 3) {
      Write-Log "RPC tidak terjangkau 3x berturut-turut - ronde dilewati"
      $script:RpcFailStreak = 0
    }
    Write-Log "=== ronde selesai (tanpa aksi) ==="
    return
  }
  $script:RpcFailStreak = 0
  Update-BalanceFromCheck $chk
  Write-Log ("saldo bebas " + (Fmt-Flop $chk.freeFlop) + " FLOP | reserved " + (Fmt-Flop $chk.reservedFlop) + " | voucher " + (Fmt-Voucher $chk.vouchers) + " | blok " + $chk.block)

  $claimResult = Invoke-ClaimPhase
  if ($claimResult -eq "granted") {
    $chk2 = Invoke-CheckState
    if ($chk2) {
      Update-BalanceFromCheck $chk2
      Write-Log ("saldo setelah grant: " + (Fmt-Flop $chk2.freeFlop) + " FLOP - lanjut belanja di ronde yang sama")
    }
  }

  if (-not $script:AbortRound) { Invoke-SpendPhase }

  Write-Log ("=== ronde selesai | belanja settle sejak grant: " + (Fmt-Flop $script:State.settledSpendSinceGrant) + " FLOP | total sesi settle: " + $script:State.totals.sessionsSettled + " | total grant: " + $script:State.totals.grants + " ===")
}

# ==================== BADAN UTAMA ====================
# --- Kunci satu instans ---
if (Test-Path $LockFile) {
  $lockInfo = $null
  try { $lockInfo = (Get-Content $LockFile -Raw) | ConvertFrom-Json } catch { }
  if ($lockInfo -and $lockInfo.pid) {
    $other = Get-Process -Id ([int]$lockInfo.pid) -ErrorAction SilentlyContinue
    if ($other) {
      Write-Host "Bot lain sudah jalan (PID $($lockInfo.pid), mulai $($lockInfo.startedUtc)). Keluar."
      exit 1
    }
  }
  Write-Log "lock lama ditemukan (prosesnya sudah mati) - diambil alih"
}
[PSCustomObject]@{ pid = $PID; startedUtc = To-IsoUtc ([DateTime]::UtcNow) } | ConvertTo-Json | Set-Content -Path $LockFile -Encoding ASCII

try {
  # --- Pemeriksaan awal ---
  if (-not (Test-Path $Keystore)) { Write-Log "BERHENTI: keystore tidak ditemukan: $Keystore"; exit 1 }
  if (-not (Get-Command node -ErrorAction SilentlyContinue)) { Write-Log "BERHENTI: node tidak ditemukan di PATH"; exit 1 }
  if (-not (Test-Path $CheckStateJs)) { Write-Log "BERHENTI: check-state.mjs tidak ada di folder bot"; exit 1 }
  if (-not (Test-Path $ReclaimJs)) { Write-Log "BERHENTI: reclaim-once.mjs tidak ada di folder bot"; exit 1 }
  if (-not (Test-Path (Join-Path $ScriptRoot "node_modules"))) {
    Write-Log "BERHENTI: folder node_modules belum ada - jalankan sekali: npm install (di folder bot ini)"
    exit 1
  }

  # --- Password: persis cara loop lama (DPAPI atau tanya sekali) ---
  if (Test-Path $PwFile) {
    $secure = Get-Content $PwFile | ConvertTo-SecureString
    $env:FLOP_PW = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
    Write-Log "password keystore dimuat dari flop-pw.txt terenkripsi (DPAPI)"
  } else {
    if ($NoPrompt) {
      Write-Log "BERHENTI: flop-pw.txt belum ada dan mode -NoPrompt aktif. Jalankan bot sekali secara manual dari PowerShell (tanpa -NoPrompt) untuk menyimpan password terenkripsi."
      exit 1
    }
    $secure = Read-Host "Password keystore FLOP (tidak ditampilkan)" -AsSecureString
    $env:FLOP_PW = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
    $save = Read-Host "Simpan terenkripsi untuk run terjadwal? (y/n)"
    if ($save -eq "y") {
      $secure | ConvertFrom-SecureString | Set-Content $PwFile
      Write-Log "password tersimpan terenkripsi di flop-pw.txt (DPAPI, hanya bisa dibuka akun Windows ini)"
    }
  }

  # --- Sanitasi prompt (kutip ganda / persen merusak baris perintah) ---
  if ($PROMPT_TEXT.Contains('"') -or $PROMPT_TEXT.Contains("%")) {
    $PROMPT_TEXT = $PROMPT_TEXT -replace '"', "'" -replace "%", ""
    Write-Log "PERINGATAN: PROMPT_TEXT mengandung tanda kutip ganda atau persen - sudah dibersihkan otomatis"
  }

  $script:State = Load-State
  Save-State
  Write-Log ("bot mulai | alamat " + $Address + " | escrow " + (Fmt-Flop $ESCROW_FLOP) + " (maks " + (Fmt-Flop $ESCROW_MAX_FLOP) + ") | target belanja " + (Fmt-Flop $SPEND_TARGET_FLOP) + " | ronde tiap " + $ROUND_MINUTES + " menit | berhenti: buat file stop.txt")

  while ($true) {
    if (Test-Path $StopFile) { Write-Log "stop.txt ditemukan - bot berhenti dengan rapi"; break }
    Invoke-Round
    if ($script:StopAfterRound) { Write-Log "berhenti internal (mode uji satu sesi) - bot berhenti dengan rapi"; break }
    $slept = 0
    $target = $ROUND_MINUTES * 60
    while ($slept -lt $target) {
      if (Test-Path $StopFile) { break }
      Start-Sleep -Seconds 30
      $slept += 30
    }
    if (Test-Path $StopFile) { Write-Log "stop.txt ditemukan - bot berhenti dengan rapi"; break }
  }
} finally {
  $env:FLOP_PW = $null
  $env:FLOP_KEYSTORE = $null
  Remove-Item $LockFile -Force -ErrorAction SilentlyContinue
  if (Test-Path $StopFile) {
    Remove-Item $StopFile -Force -ErrorAction SilentlyContinue
    Write-Log "stop.txt dihapus (supaya start berikutnya tidak langsung berhenti)"
  }
  Write-Log "bot berhenti"
}
