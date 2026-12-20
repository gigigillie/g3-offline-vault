# Checks every file on the drive against SHA256SUMS.txt (made by prepare-drive-mac.sh).
# Right-click > Run with PowerShell. Reads the whole drive, so it takes a while.

$Root = Split-Path -Parent $PSScriptRoot
$sums = Join-Path $Root 'SHA256SUMS.txt'
if (-not (Test-Path $sums)) { Write-Host 'SHA256SUMS.txt not found.' -ForegroundColor Red; Read-Host 'Press Enter'; exit 1 }

$bad = 0; $missing = 0; $n = 0
foreach ($line in Get-Content $sums) {
    if ($line -notmatch '^([0-9a-f]{64})\s+\*?(.+)$') { continue }
    $expected = $Matches[1]; $rel = $Matches[2] -replace '^\./', ''
    $path = Join-Path $Root ($rel -replace '/', '\')
    $n++
    Write-Progress -Activity 'Checking files' -Status $rel
    if (-not (Test-Path -LiteralPath $path)) { Write-Host "MISSING  $rel" -ForegroundColor Yellow; $missing++; continue }
    $actual = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLower()
    if ($actual -ne $expected) { Write-Host "CHANGED  $rel" -ForegroundColor Red; $bad++ }
}
Write-Host ''
if ($bad -eq 0 -and $missing -eq 0) { Write-Host "All $n files OK." -ForegroundColor Green }
else { Write-Host "$n checked: $bad changed, $missing missing." -ForegroundColor Red }
Read-Host 'Press Enter to close'
