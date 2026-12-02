# CCS-lite boot.ps1 — one command.
# Shows the machine id, takes the passphrase (3 tries), decrypts the image
# and installs. A wrong passphrase fails image authentication, so nothing
# installs.
param([string]$Pass = "")

$ErrorActionPreference = "Stop"

$SALT = "ccs-lite-img-v1"
$URL = "https://github.com/enmingxiong821-cloud/ccs-lite/releases/download/lite-v1.2/ccslite.enc"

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

function Get-Key([string]$pass) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    return $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($pass + "|" + $SALT))
}

function Decrypt-Blob([byte[]]$blob, [byte[]]$key) {
    $nonce = New-Object byte[] 16
    [Array]::Copy($blob, 0, $nonce, 0, 16)
    $tag = New-Object byte[] 32
    [Array]::Copy($blob, 16, $tag, 0, 32)
    $cipher = New-Object byte[] ($blob.Length - 48)
    [Array]::Copy($blob, 48, $cipher, 0, $blob.Length - 48)

    $hm = New-Object System.Security.Cryptography.HMACSHA256
    $hm.Key = $key
    $cat = New-Object byte[] ($nonce.Length + $cipher.Length)
    [Array]::Copy($nonce, 0, $cat, 0, $nonce.Length)
    [Array]::Copy($cipher, 0, $cat, $nonce.Length, $cipher.Length)
    $calc = $hm.ComputeHash($cat)
    $ok = $true
    for ($i = 0; $i -lt 32; $i++) { if ($calc[$i] -ne $tag[$i]) { $ok = $false } }
    if (-not $ok) { throw "passphrase" }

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
Write-Host "验证码（机器码）： $hwid" -ForegroundColor Cyan
Write-Host "（把这串发给发放者换取密钥口令）"
Write-Host ""

# --- 2) download once
Write-Host "[..] 下载镜像..."
$tmp = Join-Path $env:TEMP ("ccs-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
try {
    $enc = Join-Path $tmp "img.enc"
    Invoke-WebRequest -Uri $URL -OutFile $enc -UseBasicParsing
    $blob = [IO.File]::ReadAllBytes($enc)

    # --- 3) passphrase (up to 3 tries)
    $zip = $null
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        if (-not $Pass) { $Pass = Read-Host "请输入密钥口令" }
        $Pass = ($Pass -as [string]).Trim()
        if (-not $Pass) {
            Write-Host "[X] 口令不能为空" -ForegroundColor Red
            exit 2
        }
        try {
            $key = Get-Key $Pass
            $zip = Decrypt-Blob $blob $key
            break
        } catch {
            Write-Host "[X] 口令错误（第 $attempt/3 次），请向发放者确认。" -ForegroundColor Red
            $Pass = ""
            if ($attempt -eq 3) { exit 3 }
        }
    }

    # --- 4) unpack + install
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
    & $py $inst.FullName --machine $hwid
    if ($LASTEXITCODE -ne 0) { throw "安装未完成（exit $LASTEXITCODE）" }
    Write-Host ""
    Write-Host "[OK] 完成。新开一个终端运行 claude 生效。" -ForegroundColor Green
} finally {
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}