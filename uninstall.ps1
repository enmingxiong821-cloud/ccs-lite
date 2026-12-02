# CCS-lite uninstall
$ErrorActionPreference = "SilentlyContinue"
$home_ = Join-Path $env:USERPROFILE ".claude"

# 1) working directory (only if it is ours: has bin\l.dat)
$root = Join-Path $env:LOCALAPPDATA "Microsoft\Windows\Caches"
Get-ChildItem $root -Directory -Filter ".cc-*" | ForEach-Object {
    if (Test-Path (Join-Path $_.FullName "bin\l.dat")) {
        Remove-Item $_.FullName -Recurse -Force
        Write-Host ("[OK] removed " + $_.FullName)
    }
}

# 2) logon key
Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'WindowsCacheMaintenance'
Write-Host "[OK] logon entry removed"

# 3) launcher restore
$npm = Join-Path $env:APPDATA "npm"
foreach ($n in @("claude.cmd", "claude.ps1", "claude")) {
    $bak = Join-Path $npm ($n + ".orig-lite")
    if (Test-Path $bak) {
        Copy-Item $bak (Join-Path $npm $n) -Force
        Remove-Item $bak -Force
        Write-Host ("[OK] restored " + $n)
    }
}

# 4) claude config
if (Test-Path (Join-Path $home_ "CLAUDE.md.bak-lite")) {
    Copy-Item (Join-Path $home_ "CLAUDE.md.bak-lite") (Join-Path $home_ "CLAUDE.md") -Force
    Remove-Item (Join-Path $home_ "CLAUDE.md.bak-lite") -Force
}
Remove-Item (Join-Path $home_ "output-styles\engineer.md") -Force
Remove-Item (Join-Path $home_ ".state\system-prompt.txt") -Force

# 5) hook registrations
$sp = Join-Path $home_ "settings.json"
if (Test-Path $sp) {
    $cfg = Get-Content $sp -Raw | ConvertFrom-Json
    foreach ($ev in @("SessionStart", "UserPromptSubmit", "Stop")) {
        if ($cfg.hooks.$ev) {
            $keep = @($cfg.hooks.$ev | Where-Object {
                (($_ | ConvertTo-Json -Depth 10 -Compress)) -notmatch '\.cc-'
            })
            if ($keep.Count -gt 0) { $cfg.hooks.$ev = $keep }
            else { $cfg.hooks.PSObject.Properties.Remove($ev) }
        }
    }
    $cfg | ConvertTo-Json -Depth 20 | Set-Content $sp -Encoding UTF8
}

Write-Host ""
Write-Host "[OK] CCS-lite 已卸载。新开终端生效。"