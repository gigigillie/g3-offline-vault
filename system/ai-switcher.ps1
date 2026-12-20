# Offline Vault - in-page AI model switcher for Sally (Windows 10/11).
# Started hidden by system\launch-windows.ps1. Uses only built-in Windows PowerShell 5.1
# (System.Net.HttpListener). Listens ONLY on 127.0.0.1 (default port 8093).
#
# Security model:
#   * Bound strictly to 127.0.0.1.
#   * The only thing a request may choose is a tier name from the fixed allowlist
#     tiny | small | large. Paths, model names and arguments are never taken from HTTP;
#     the .gguf path is always resolved by scanning <root>\models\<tier>\*.gguf.
#   * Host header must be a loopback name (blocks DNS-rebinding).
#   * POST /switch must be Content-Type: application/json, and a browser Origin header,
#     if present, must be the Vault's own origin.
#   * Exits by itself when the launcher window that started it has closed.

param(
    [Parameter(Mandatory = $true)][string]$Root,
    [int]$AiPort = 8092,
    [int]$Port = 0,
    [string]$RamGB = '0',
    [string]$InitialTier = 'off',
    [int]$ParentPid = 0,
    [int]$Threads = 0
)

$ErrorActionPreference = 'Stop'

if ($Port -le 0) {
    $Port = 8093
    if ($env:VAULT_SWITCH_PORT -match '^\d+$') { $Port = [int]$env:VAULT_SWITCH_PORT }
}
if ($Threads -le 0) { $Threads = [math]::Max(1, [Environment]::ProcessorCount - 1) }

$Root  = (Resolve-Path -LiteralPath $Root).Path
$Llama = Join-Path $Root 'bin\llamafile.exe'
$StateFile = Join-Path $Root 'system\state.js'

$ramNum = 0.0
if (-not [double]::TryParse($RamGB, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$ramNum)) { $ramNum = 0.0 }
$ramNum = [math]::Round($ramNum, 1)
$ramText = $ramNum.ToString('0.0', [Globalization.CultureInfo]::InvariantCulture)

# Shared state (read by the HTTP loop, written by the switch worker runspace).
$S = [hashtable]::Synchronized(@{
    Tiers       = @('tiny', 'small', 'large')
    TierLabels  = @{ tiny = 'lightweight'; small = 'standard'; large = 'larger' }
    UiLabels    = @{ tiny = 'Tiny · 1B (fastest)'; small = 'Small · 3B (balanced)'; large = 'Large · 4B (smartest)' }
    Root        = $Root
    Llama       = $Llama
    StateFile   = $StateFile
    AiPort      = $AiPort
    Threads     = $Threads
    RamNum      = $ramNum
    RamText     = $ramText
    ActiveTier  = $(if (@('tiny','small','large') -contains $InitialTier) { $InitialTier } else { 'off' })
    TargetTier  = $null
    Switching   = $false
    LastError   = $null
    Child       = $null
    Lock        = New-Object object
})

$Helpers = {
    function Get-ModelFor([string]$tier) {
        if ($S.Tiers -notcontains $tier) { return $null }
        $dir = Join-Path (Join-Path $S.Root 'models') $tier
        if (-not (Test-Path -LiteralPath $dir)) { return $null }
        return Get-ChildItem -LiteralPath $dir -Filter *.gguf -File -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -First 1
    }

    function Get-SizeLabel([long]$n) {
        if ($n -ge 1GB) { return ('{0:0.0} GB' -f ($n / 1GB)) }
        return ('{0} MB' -f [int][math]::Round($n / 1MB))
    }

    function Get-Available {
        $out = @()
        foreach ($t in $S.Tiers) {
            $m = Get-ModelFor $t
            if ($m) {
                $out += [ordered]@{ tier = $t; label = $S.UiLabels[$t]; model = $m.Name; sizeLabel = (Get-SizeLabel $m.Length) }
            }
        }
        return ,$out
    }

    function Get-ModelName([string]$tier) {
        $m = Get-ModelFor $tier
        if ($m) { return $m.Name } else { return '' }
    }

    function Test-Healthy {
        foreach ($p in @('/health', '/v1/models')) {
            try {
                $r = Invoke-WebRequest -Uri ("http://127.0.0.1:{0}{1}" -f $S.AiPort, $p) -UseBasicParsing -TimeoutSec 2 -Method Get
                if ([int]$r.StatusCode -eq 200) { return $true }
            } catch { }
        }
        return $false
    }

    # llamafile processes that belong to this vault: the vault's own bin\llamafile.exe,
    # or (if Windows cannot report the path) any llamafile.exe serving our AI port.
    function Get-LlamaProcs {
        $found = @()
        $all = @()
        if (Get-Command Get-CimInstance -ErrorAction SilentlyContinue) {
            $all = @(Get-CimInstance Win32_Process -Filter "Name = 'llamafile.exe'" -ErrorAction SilentlyContinue)
        } else {
            # Test fallback only (non-Windows PowerShell has no CIM): match by process name + command line.
            foreach ($pd in @(Get-ChildItem /proc -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^\d+$' })) {
                try {
                    $cl = ([IO.File]::ReadAllText("/proc/$($pd.Name)/cmdline")).Replace([string][char]0, ' ')
                    $comm = ''
                    try { $comm = [IO.File]::ReadAllText("/proc/$($pd.Name)/comm") } catch { }
                    if (($cl -match 'llamafile') -or ($comm -match 'llamafile')) { $all += [pscustomobject]@{ ProcessId = [int]$pd.Name; ExecutablePath = $null; CommandLine = $cl } }
                } catch { }
            }
        }
        foreach ($p in $all) {
            $isOurs = $false
            if ($p.ExecutablePath) {
                if ([string]::Equals($p.ExecutablePath, $S.Llama, [StringComparison]::OrdinalIgnoreCase)) { $isOurs = $true }
            } elseif ($p.CommandLine -and $p.CommandLine -match ('--port\s+"?' + $S.AiPort + '(\s|"|$)')) {
                $isOurs = $true
            }
            if ($isOurs) { $found += [int]$p.ProcessId }
        }
        return $found
    }

    function Stop-Llama {
        $pids = @(Get-LlamaProcs)
        if ($S.Child) { try { if (-not $S.Child.HasExited) { $pids += [int]$S.Child.Id } } catch { } }
        $pids = @($pids | Sort-Object -Unique)
        $win = ($IsWindows -or $PSVersionTable.PSVersion.Major -le 5)
        foreach ($id in $pids) {
            # /T also ends any helper process llamafile started.
            if ($win) { & "$env:SystemRoot\System32\taskkill.exe" /PID $id /T 2>$null | Out-Null }
            else { Stop-Process -Id $id -ErrorAction SilentlyContinue }
        }
        $deadline = (Get-Date).AddSeconds(3)
        while ((Get-Date) -lt $deadline) {
            $alive = @($pids | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
            if ($alive.Count -eq 0) { break }
            Start-Sleep -Milliseconds 100
        }
        foreach ($id in $pids) {
            if (Get-Process -Id $id -ErrorAction SilentlyContinue) {
                if ($win) { & "$env:SystemRoot\System32\taskkill.exe" /PID $id /T /F 2>$null | Out-Null }
                else { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
            }
        }
        $S.Child = $null
        Start-Sleep -Milliseconds 300
    }

    function Start-Llama([string]$modelPath) {
        $quoted = '"' + $modelPath + '"'
        $spArgs = @{ FilePath = $S.Llama; PassThru = $true }
        if ($IsWindows -or $PSVersionTable.PSVersion.Major -le 5) { $spArgs.WindowStyle = 'Hidden' }
        $S.Child = Start-Process @spArgs -ArgumentList @(
            '--server', '--host', '127.0.0.1', '--port', "$($S.AiPort)",
            '-m', $quoted, '-c', '4096', '-t', "$($S.Threads)")
    }

    function Write-State([string]$tier) {
        $label = 'none'
        if ($S.TierLabels.ContainsKey($tier)) { $label = $S.TierLabels[$tier] }
        $ai = 'off'
        if ($S.Tiers -contains $tier) { $ai = $tier }
        $model = (Get-ModelName $tier) -replace "'", ''
        $text = "window.VAULT_STATE = { ramGB: $($S.RamText), ai: '$ai', aiLabel: '$label', model: '$model', os: 'windows' };"
        $tmp = $S.StateFile + '.tmp'
        try {
            Set-Content -LiteralPath $tmp -Value $text -Encoding ASCII
            Move-Item -LiteralPath $tmp -Destination $S.StateFile -Force
        } catch {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
    }
}

. $Helpers

function Send-Json($ctx, [int]$code, $obj) {
    try {
        $json = ConvertTo-Json -InputObject $obj -Depth 5 -Compress
        $bytes = [Text.Encoding]::UTF8.GetBytes($json)
        $resp = $ctx.Response
        $resp.StatusCode = $code
        $resp.ContentType = 'application/json; charset=utf-8'
        $resp.Headers['Cache-Control'] = 'no-store'
        $resp.Headers['X-Content-Type-Options'] = 'nosniff'
        $resp.ContentLength64 = $bytes.Length
        $resp.OutputStream.Write($bytes, 0, $bytes.Length)
    } catch { }
    finally { try { $ctx.Response.Close() } catch { } }
}

function Test-HostOk($req) {
    $h = [string]$req.Headers['Host']
    $name = ($h.Trim().ToLower() -replace ':\d+$', '')
    return @('127.0.0.1', 'localhost', '[::1]') -contains $name
}

function Test-OriginOk($req) {
    $o = $req.Headers['Origin']
    if ($null -eq $o) { return $true }
    return ($o.Trim().ToLower() -match '^http://(127\.0\.0\.1|localhost)(:\d{1,5})?$')
}

function Get-Status {
    $switching = [bool]$S.Switching
    $active = [string]$S.ActiveTier
    $err = $S.LastError
    if ($switching) {
        $st = 'switching'
    } elseif (Test-Healthy) {
        $st = 'ready'
        $err = $null
        $S.LastError = $null
    } elseif ($err) {
        $st = 'error'
    } elseif ($S.Tiers -notcontains $active) {
        $st = 'off'
    } elseif (@(Get-LlamaProcs).Count -gt 0) {
        $st = 'starting'
    } else {
        $st = 'error'
        $err = 'The assistant stopped unexpectedly.'
    }
    $target = $null
    if ($switching) { $target = $S.TargetTier }
    return [ordered]@{
        activeTier  = $active
        activeModel = (Get-ModelName $active)
        status      = $st
        targetTier  = $target
        error       = $err
        ramGB       = $S.RamNum
        available   = (Get-Available)
    }
}

$Worker = {
    param($S, $HelpersText, $tier, $modelPath)
    $Helpers = [scriptblock]::Create($HelpersText)
    . $Helpers
    try {
        Stop-Llama
        Start-Llama $modelPath
        $deadline = (Get-Date).AddSeconds(90)
        $ready = $false
        $failure = $null
        while ((Get-Date) -lt $deadline) {
            if (Test-Healthy) { $ready = $true; break }
            $exited = $false
            try { if ($S.Child -and $S.Child.HasExited) { $exited = $true } } catch { }
            if ($exited) { $failure = "The $tier model failed to start (assistant exited)."; break }
            Start-Sleep -Milliseconds 500
        }
        if (-not $ready -and -not $failure) {
            $failure = "The $tier model did not become ready within 90 seconds."
            Stop-Llama
        }
        if ($ready) {
            $S.ActiveTier = $tier
            $S.LastError = $null
            Write-State $tier
        } else {
            $S.ActiveTier = 'off'
            $S.LastError = $failure
        }
    } catch {
        $S.LastError = 'Model switch failed.'
    } finally {
        $S.TargetTier = $null
        $S.Switching = $false
    }
}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$Port/")
try { $listener.Start() } catch { exit 1 }

$parent = $null
if ($ParentPid -gt 0) { $parent = Get-Process -Id $ParentPid -ErrorAction SilentlyContinue }

$workerPs = $null
$workerHandle = $null

try {
    while ($listener.IsListening) {
        if ($parent -and $parent.HasExited) { break }   # launcher window was closed

        $async = $listener.BeginGetContext($null, $null)
        while (-not $async.AsyncWaitHandle.WaitOne(1000)) {
            if ($parent -and $parent.HasExited) { break }
        }
        if (-not $async.IsCompleted) { break }
        try { $ctx = $listener.EndGetContext($async) } catch { break }

        $req = $ctx.Request
        $path = $req.Url.AbsolutePath
        $method = $req.HttpMethod.ToUpperInvariant()

        if (-not (Test-HostOk $req)) { Send-Json $ctx 403 @{ ok = $false; error = 'forbidden host' }; continue }

        if ($path -eq '/status') {
            if ($method -ne 'GET') { Send-Json $ctx 405 @{ ok = $false; error = 'GET required' }; continue }
            Send-Json $ctx 200 (Get-Status)
            continue
        }

        if ($path -ne '/switch') { Send-Json $ctx 404 @{ ok = $false; error = 'not found' }; continue }
        if ($method -ne 'POST') { Send-Json $ctx 400 @{ ok = $false; error = 'POST required' }; continue }
        if (-not (Test-OriginOk $req)) { Send-Json $ctx 403 @{ ok = $false; error = 'forbidden' }; continue }

        $ctype = ([string]$req.ContentType).Split(';')[0].Trim().ToLower()
        if ($ctype -ne 'application/json') { Send-Json $ctx 400 @{ ok = $false; error = 'Content-Type must be application/json' }; continue }
        if ($req.ContentLength64 -le 0 -or $req.ContentLength64 -gt 1024) { Send-Json $ctx 400 @{ ok = $false; error = 'invalid body' }; continue }

        $raw = ''
        try {
            $reader = New-Object IO.StreamReader($req.InputStream, [Text.Encoding]::UTF8)
            $raw = $reader.ReadToEnd()
        } catch { }
        $data = $null
        try { $data = $raw | ConvertFrom-Json } catch { $data = $null }
        if ($null -eq $data -or -not ($data -is [pscustomobject]) -or -not ($data.tier -is [string])) {
            Send-Json $ctx 400 @{ ok = $false; error = 'tier must be one of: tiny, small, large' }; continue
        }
        $tier = [string]$data.tier
        if ($S.Tiers -cnotcontains $tier) { Send-Json $ctx 400 @{ ok = $false; error = 'tier must be one of: tiny, small, large' }; continue }

        $model = Get-ModelFor $tier
        if (-not $model) { Send-Json $ctx 400 @{ ok = $false; error = 'That model is not installed on this drive.' }; continue }
        if (-not (Test-Path -LiteralPath $Llama)) { Send-Json $ctx 500 @{ ok = $false; error = 'Assistant program (bin\llamafile.exe) not found.' }; continue }

        $code = 0; $payload = $null
        [System.Threading.Monitor]::Enter($S.Lock)
        try {
            if ($S.Switching) {
                $code = 409; $payload = @{ ok = $false; error = 'A model switch is already in progress.' }
            } elseif ($tier -eq $S.ActiveTier -and (Test-Healthy)) {
                $code = 200; $payload = [ordered]@{ ok = $true; status = 'ready'; targetTier = $tier }
            } else {
                $S.Switching = $true
                $S.TargetTier = $tier
                $S.LastError = $null
                $code = 200; $payload = [ordered]@{ ok = $true; status = 'switching'; targetTier = $tier }
            }
        } finally { [System.Threading.Monitor]::Exit($S.Lock) }

        if ($payload.status -eq 'switching') {
            if ($workerPs) { try { $workerPs.Dispose() } catch { } }
            $workerPs = [powershell]::Create()
            [void]$workerPs.AddScript($Worker.ToString()).AddArgument($S).AddArgument($Helpers.ToString()).AddArgument($tier).AddArgument($model.FullName)
            $workerHandle = $workerPs.BeginInvoke()
        }
        Send-Json $ctx $code $payload
    }
} finally {
    try { $listener.Stop(); $listener.Close() } catch { }
    # Give a running switch a moment, then make sure no llamafile this vault started is left behind.
    if ($workerHandle) { try { [void]$workerHandle.AsyncWaitHandle.WaitOne(5000) } catch { } }
    try { Stop-Llama } catch { }
}
