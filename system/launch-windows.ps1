# Offline Vault launcher for Windows 10/11.
# Started by START-Windows.bat. Runs everything from the drive, listens only on this computer (127.0.0.1),
# and installs nothing.

$ErrorActionPreference = 'Stop'
$Host.UI.RawUI.WindowTitle = 'Offline Vault - keep this window open'

$Root   = Split-Path -Parent $PSScriptRoot
$BinAll = Join-Path $Root 'bin'
$Bin    = Join-Path $BinAll 'windows'
$Models = Join-Path $Root 'models'
$Wiki   = Join-Path $Root 'wiki'
$State  = Join-Path $Root 'system\state.js'

$PortHome = 8090
$PortWiki = 8091
$PortAI   = 8092

function Say($text, $color = 'Gray') { Write-Host $text -ForegroundColor $color }

function Test-Url($url) {
    try { Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 2 -Method Head | Out-Null; return $true }
    catch {
        # Any HTTP response (even an error code) means something is listening.
        if ($_.Exception.Response) { return $true }
        return $false
    }
}

# A trailing backslash would escape the closing quote (E:\ -> "E:\"), so turn it into E:\.
function Quote($s) { if ($s.EndsWith('\')) { $s = $s + '.' }; return '"' + $s + '"' }

Say ''
Say '  OFFLINE VAULT' 'Green'
Say '  -------------'
Say "  Running from $Root"
Say ''

# --- Stop anything left over from a previous run (e.g. the window was closed with the X) ---
Get-Process -ErrorAction SilentlyContinue | Where-Object {
    $_.Path -and ($_.Path.StartsWith($BinAll, [StringComparison]::OrdinalIgnoreCase))
} | ForEach-Object {
    Say "  Stopping leftover $($_.ProcessName) from last time..."
    Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
}

# --- Pick an assistant model based on this computer's memory ---
$ramGB = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)

function First-Model($tier) {
    $dir = Join-Path $Models $tier
    if (-not (Test-Path $dir)) { return $null }
    return Get-ChildItem -Path $dir -Filter *.gguf -File -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -First 1
}

if     ($ramGB -ge 15.5) { $wanted = @('large', 'small', 'tiny') }
elseif ($ramGB -ge 7.5)  { $wanted = @('small', 'tiny') }
elseif ($ramGB -ge 3.5)  { $wanted = @('tiny') }
else                     { $wanted = @() }

$model = $null; $tier = 'off'
foreach ($t in $wanted) {
    $m = First-Model $t
    if ($m) { $model = $m; $tier = $t; break }
}
$labels = @{ large = 'larger'; small = 'standard'; tiny = 'lightweight'; off = 'none' }

$stateJs = "window.VAULT_STATE = { ramGB: $ramGB, ai: '$tier', aiLabel: '$($labels[$tier])', model: '$(if ($model) { $model.Name } else { '' })', os: 'windows' };"
try { Set-Content -Path $State -Value $stateJs -Encoding ASCII } catch { Say '  (Could not write state file; the drive may be read-only. Continuing.)' 'Yellow' }

Say "  Memory: $ramGB GB"
if ($model) { Say "  Assistant: $($labels[$tier]) ($($model.Name))" } else { Say '  Assistant: off on this computer' 'Yellow' }
Say ''

# --- Start the services ---
$procs = @()

$caddy = Join-Path $Bin 'caddy.exe'
if (-not (Test-Path $caddy)) { Say "  ERROR: $caddy is missing. The vault can't start." 'Red'; Read-Host '  Press Enter to close'; exit 1 }
Say '  Starting home page and maps...'
$env:VAULT_PORT = "$PortHome"
$env:VAULT_ROOT = $Root
$env:VAULT_BROWSE_TEMPLATE = (Join-Path $Root 'system\browse.html')
$procs += Start-Process -FilePath $caddy -WindowStyle Hidden -PassThru -ArgumentList @(
    'run', '--config', (Quote (Join-Path $Root 'system\Caddyfile')), '--adapter', 'caddyfile')

$kiwix = Join-Path $Bin 'kiwix-serve.exe'
$zims = @(Get-ChildItem -Path $Wiki -Filter *.zim -File -ErrorAction SilentlyContinue)
if ((Test-Path $kiwix) -and $zims.Count -gt 0) {
    Say "  Starting encyclopedia ($($zims.Count) libraries)..."
    $kArgs = @('--address', '127.0.0.1', '--port', "$PortWiki") + ($zims | ForEach-Object { Quote $_.FullName })
    $procs += Start-Process -FilePath $kiwix -WindowStyle Hidden -PassThru -ArgumentList $kArgs
} else {
    Say '  Encyclopedia not found on this drive; skipping.' 'Yellow'
}

$llama = Join-Path $BinAll 'llamafile.exe'   # same file works on Mac and Windows
if ($model -and (Test-Path $llama)) {
    Say '  Starting assistant (it can take a minute to wake up)...'
    $threads = [math]::Max(1, [Environment]::ProcessorCount - 1)
    $procs += Start-Process -FilePath $llama -WindowStyle Hidden -PassThru -ArgumentList @(
        '--server', '--host', '127.0.0.1', '--port', "$PortAI",
        '-m', (Quote $model.FullName), '-c', '4096', '-t', "$threads")
} elseif ($model) {
    Say '  Assistant program (llamafile.exe) not found; skipping.' 'Yellow'
}

# Model switcher for Sally's in-page model menu (listens only on 127.0.0.1:8093).
$switcher = Join-Path $Root 'system\ai-switcher.ps1'
$powershellExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
if ((Test-Path $switcher) -and (Test-Path $powershellExe)) {
    $procs += Start-Process -FilePath $powershellExe -WindowStyle Hidden -PassThru -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Quote $switcher),
        '-Root', (Quote $Root), '-AiPort', "$PortAI", '-Port', '8093',
        '-RamGB', "$ramGB", '-InitialTier', $tier, '-ParentPid', "$PID")
}

# --- Wait for the home page, then open it ---
$homeUrl = "http://127.0.0.1:$PortHome/"
$ready = $false
for ($i = 0; $i -lt 30; $i++) {
    if (Test-Url $homeUrl) { $ready = $true; break }
    Start-Sleep -Milliseconds 500
}
if ($ready) {
    Start-Process $homeUrl
    Say ''
    Say "  The vault is open in your browser: $homeUrl" 'Green'
} else {
    Say '  The home page did not start. Another program may be using port 8090.' 'Red'
}

Say ''
Say '  Keep this window open while you use the vault.' 'White'
Read-Host '  Press Enter here to shut the vault down'

Say '  Shutting down...'
foreach ($p in $procs) { if ($p -and -not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
# Also stop any assistant llamafile.exe that the model switcher started after launch.
Get-Process -Name llamafile -ErrorAction SilentlyContinue | Where-Object {
    try { $_.Path -and [string]::Equals($_.Path, $llama, [StringComparison]::OrdinalIgnoreCase) } catch { $false }
} | ForEach-Object { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue }
Say '  Done. You can safely eject the drive.' 'Green'
Start-Sleep -Seconds 2

