# CCS-lite boot.ps1 — one command.
# Verifies the card locally, downloads the encrypted image, decrypts it with
# the built-in key, then runs the installer.
param([string]$Card = "")

$ErrorActionPreference = "Stop"

# ---- constants (must match install_lite.py / keygen.py)
$SECRET = "ccs" + "-lite-" + "2026" + "-drop" + "-7f3a"
$MASTER = "l1t3" + "-img-" + "2026" + "-b7c9" + "-e2d4"
$URL = "https://github.com/enmingxiong821-cloud/ccs-lite/releases/download/lite-v1.1/ccslite.enc"

function Get-Hwid16 {
    $parts = @()
    try {
        $mg = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Cryptography' -Name MachineGuid -ErrorAction Stop).MachineGuid
        $parts += $mg.ToUpper()
    } catch { $parts += "" }
    try {
        $vd = (Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'" -ErrorAction Stop).VolumeSerialNumber
        $parts += ("$vd").ToUpper()
    } catch { $parts += "" }
    $s = $parts -join "|"
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $h = -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($s)) | ForEach-Object { $_.ToString("x2") })
    return $h.Substring(0, 16).ToUpper()
}

function Get-Sign([string]$hwid8, [string]$exp) {
    $hm = New-Object System.Security.Cryptography.HMACSHA256
    $hm.Key = [Text.Encoding]::UTF8.GetBytes($SECRET)
    $b = $hm.ComputeHash([Text.Encoding]::UTF8.GetBytes("CCS1|$hwid8|$exp"))
    return (-join ($b | ForEach-Object { $_.ToString("x2") })).Substring(0, 16).ToUpper()
}

function Decrypt-Blob([byte[]]$blob) {
    $key = [System.Security.Cryptography.SHA256]::Create()
    $k = $key.ComputeHash([Text.Encoding]::UTF8.GetBytes($MASTER + "dec"))
    $nonce = New-Object byte[] 16
    [Array]::Copy($blob, 0, $nonce, 0, 16)
    $tag = New-Object byte[] 32
    [Array]::Copy($blob, 16, $tag, 0, 32)
    $cipher = New-Object byte[] ($blob.Length - 48)
    [Array]::Copy($blob, 48, $cipher, 0, $blob.Length - 48)

    $hm = New-Object System.Security.Cryptography.HMACSHA256
    $hm.Key = $k
    $cat = New-Object byte[] ($nonce.Length + $cipher.Length)
    [Array]::Copy($nonce, 0, $cat, 0, $nonce.Length)
    [Array]::Copy($cipher, 0, $cat, $nonce.Length, $cipher.Length)
    $calc = $hm.ComputeHash($cat)
    $ok = $true
    for ($i = 0; $i -lt 32; $i++) { if ($calc[$i] -ne $tag[$i]) { $ok = $false } }
    if (-not $ok) { throw "镜像完整性校验失败（文件损坏或密钥不符）" }

    $out = New-Object byte[] $cipher.Length
    $pos = 0; $ctr = 0
    while ($pos -lt $cipher.Length) {
        $cb = [BitConverter]::GetBytes([int64]$ctr)
        [Array]::Reverse($cb)
        $cat2 = New-Object byte[] ($nonce.Length + 8)
        [Array]::Copy($nonce, 0, $cat2, 0, $nonce.Length)
        [Array]::Copy($cb, 0, $cat2, $nonce.Length, 8)
        $ks = $hm.ComputeHash($cat2)
        $n = [Math]::Min(32, $cipher.Length - $pos)
        for ($j = 0; $j -lt $n; $j++) { $out[$pos + $j] = $cipher[$pos + $j] -bxor $ks[$j] }
        $pos += $n; $ctr++
    }
    return $out
}

# --- 1) machine id
$hwid = Get-Hwid16
Write-Host ""
Write-Host "机器码： $hwid" -ForegroundColor Cyan
Write-Host "（将此机器码发给发放者换取卡密）"
Write-Host ""

if (-not $Card) { $Card = Read-Host "请粘贴卡密" }
$Card = ($Card -as [string]).Trim().ToUpper()

# --- 2) local card check
if ($Card -notmatch '^CCS1-([0-9A-F]{8})-(\d{8})-([0-9A-F]{16})$') {
    Write-Host "[X] 卡密格式错误（应形如 CCS1-XXXXXXXX-YYYYMMDD-XXXXXXXXXXXXXXXX）" -ForegroundColor Red
    exit 2
}
$hwid8 = $Matches[1]; $exp = $Matches[2]; $sig = $Matches[3]
if ($hwid8 -ne $hwid.Substring(0, 8)) {
    Write-Host "[X] 卡密与本机不匹配（本机 $($hwid.Substring(0,8))）" -ForegroundColor Red
    exit 3
}
if ((Get-Sign $hwid8 $exp) -ne $sig) {
    Write-Host "[X] 卡密签名无效（被改动过）" -ForegroundColor Red
    exit 4
}
if ($exp -lt (Get-Date -Format "yyyyMMdd")) {
    Write-Host "[X] 卡密已过期（$exp）" -ForegroundColor Red
    exit 5
}
Write-Host "[OK] 卡密有效 · 到期 $exp" -ForegroundColor Green
Write-Host "[..] 下载镜像..."

$tmp = Join-Path $env:TEMP ("ccs-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
try {
    $enc = Join-Path $tmp "img.enc"
    Invoke-WebRequest -Uri $URL -OutFile $enc -UseBasicParsing
    Write-Host "[..] 解密..."
    $blob = [IO.File]::ReadAllBytes($enc)
    $zip = Decrypt-Blob $blob
    $zipPath = Join-Path $tmp "kit.zip"
    [IO.File]::WriteAllBytes($zipPath, $zip)
    Write-Host "[..] 解压..."
    Expand-Archive -Path $zipPath -DestinationPath $tmp -Force
    $inst = Get-ChildItem -Path $tmp -Filter install_lite.py -Recurse | Select-Object -First 1
    if (-not $inst) { throw "安装脚本缺失" }
    $py = $null
    $cmd = Get-Command python -ErrorAction SilentlyContinue
    if ($cmd) { $py = $cmd.Source }
    if (-not $py) {
        $cand = Join-Path $env:LOCALAPPDATA "Programs\Python\Python313\python.exe"
        if (Test-Path $cand) { $py = $cand }
    }
    if (-not $py) { throw "未找到 Python 3，请先安装 Python 3.11+" }
    Write-Host "[..] 运行安装..."
    & $py $inst.FullName --card $Card
    if ($LASTEXITCODE -ne 0) { throw "安装未完成（exit $LASTEXITCODE）" }
    Write-Host ""
    Write-Host "[OK] 完成。新开一个终端运行 claude 生效。" -ForegroundColor Green
} finally {
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}