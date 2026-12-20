# Spotify AdPatch agent.
# Lifecycle: started by launcher.vbs (-Launch) when you open Spotify from its shortcut.
#   1. patches xpui.spa if needed (Spotify is still closed, so no restart is required)
#   2. starts Spotify
#   3. while Spotify runs: re-patches after Spotify self-updates, checks GitHub Releases for a new payload
#   4. when Spotify has been closed for a few seconds: applies a pending payload update and EXITS
param([switch]$Once, [switch]$Launch, [string]$SpotifyArgs = '', [int]$MaxLoops = 0)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}

$Root = if ($env:SPAP_HOME) { $env:SPAP_HOME } else { Join-Path $env:LOCALAPPDATA 'SpotifyAdPatch' }
$SpDir = if ($env:SPAP_SPOTIFY_DIR) { $env:SPAP_SPOTIFY_DIR } else { Join-Path $env:APPDATA 'Spotify' }
$ProcName = if ($env:SPAP_PROCNAME) { $env:SPAP_PROCNAME } else { 'Spotify' }       # test hooks, normally unset
$ExeName = if ($env:SPAP_EXENAME) { $env:SPAP_EXENAME } else { 'Spotify.exe' }
$Spa = Join-Path $SpDir 'Apps\xpui.spa'
$Bak = "$Spa.bak"
$Payload = Join-Path $Root 'payload'
$LogFile = Join-Path $Root 'agent.log'
$CheckFile = Join-Path $Root 'lastcheck.txt'
$Allowed = @('patch.js', 'patch.css')   # only these files may ever come from an update

function Log($m) {
    $line = "{0:s} {1}" -f (Get-Date), $m
    try {
        if ((Test-Path $LogFile) -and (Get-Item $LogFile).Length -gt 200KB) { Remove-Item $LogFile -Force }
        Add-Content -Path $LogFile -Value $line
    } catch {}
    if ($Once) { Write-Host $line }
}

$cfg = Get-Content (Join-Path $Root 'config.json') -Raw | ConvertFrom-Json
function Cfg($name, $default) { if ($null -ne $cfg.$name) { return $cfg.$name } else { return $default } }
$checkHours  = [double](Cfg 'checkHours' 6)
$pollMs      = [int]([double](Cfg 'pollSeconds' 2) * 1000)
$autoRestart = [bool](Cfg 'restartSpotifyAfterUpdate' $true)
$graceSec    = [double](Cfg 'exitGraceSeconds' 15)       # Spotify gone this long (and was seen running) -> agent exits
$startWaitSec = [double](Cfg 'startupWaitSeconds' 30)    # Spotify never appeared this long after agent start -> agent exits

if (-not $Once) {
    $mutex = New-Object Threading.Mutex($false, 'Local\SpotifyAdPatchAgent')
    if (-not $mutex.WaitOne(0)) {
        # another agent already watches Spotify; a second shortcut click should still just open/focus Spotify
        if ($Launch) {
            $exe = Join-Path $SpDir $ExeName
            if (Test-Path $exe) { if ($SpotifyArgs) { Start-Process $exe -ArgumentList $SpotifyArgs } else { Start-Process $exe } }
        }
        exit
    }
}

function Start-Spotify {
    $exe = Join-Path $SpDir $ExeName
    if (-not (Test-Path $exe)) { Log "cannot start Spotify: $exe not found"; return }
    if ($SpotifyArgs) { Start-Process $exe -ArgumentList $SpotifyArgs } else { Start-Process $exe }
}

function Test-ZipHas($path, $name) {
    $z = [IO.Compression.ZipFile]::OpenRead($path)
    try { return [bool]($z.Entries | Where-Object { $_.FullName -eq $name }) } finally { $z.Dispose() }
}

function Get-ZipText($path, $name) {
    $z = [IO.Compression.ZipFile]::OpenRead($path)
    try {
        $e = $z.Entries | Where-Object { $_.FullName -eq $name } | Select-Object -First 1
        if (-not $e) { return $null }
        $r = New-Object IO.StreamReader($e.Open(), [Text.Encoding]::UTF8)
        try { return $r.ReadToEnd() } finally { $r.Dispose() }
    } finally { $z.Dispose() }
}

function Set-Entry($zip, $name, $text) {
    $old = $zip.GetEntry($name)
    if ($old) { $old.Delete() }
    $e = $zip.CreateEntry($name)
    $w = New-Object IO.StreamWriter($e.Open(), (New-Object Text.UTF8Encoding($false)))
    $w.Write($text); $w.Dispose()
}

function Get-PayloadVersion {
    $f = Join-Path $Payload 'version.txt'
    if (Test-Path $f) { return (Get-Content $f -Raw).Trim() }
    return '0.0.0'
}

# 'nofile' | 'unpatched' | 'outdated' | 'ok'
function Get-PatchState {
    if (-not (Test-Path $Spa)) { return 'nofile' }
    if (-not (Test-ZipHas $Spa 'patch.js')) { return 'unpatched' }
    $cur = Get-ZipText $Spa 'adpatch.version'
    if ($null -eq $cur -or $cur.Trim() -ne (Get-PayloadVersion)) { return 'outdated' }
    return 'ok'
}

function Apply-Patch {
    $ver = Get-PayloadVersion
    $patched = Test-ZipHas $Spa 'patch.js'
    if (-not $patched) {
        Copy-Item $Spa $Bak -Force          # Spotify updated (or first run): fresh backup of the clean file
        Log "backup of clean xpui.spa saved"
    } elseif (-not (Test-Path $Bak)) {
        throw "xpui.spa is patched but backup is missing"
    }
    $css = [IO.File]::ReadAllText((Join-Path $Payload 'patch.css'))
    $js  = [IO.File]::ReadAllText((Join-Path $Payload 'patch.js'))
    $tmp = "$Spa.tmp"
    try {
        Copy-Item $Bak $tmp -Force
        $zip = [IO.Compression.ZipFile]::Open($tmp, 'Update')
        try {
            $r = New-Object IO.StreamReader($zip.GetEntry('index.html').Open(), [Text.Encoding]::UTF8)
            $html = $r.ReadToEnd(); $r.Dispose()
            $i = $html.IndexOf('</head>'); if ($i -ge 0) { $html = $html.Insert($i, '<link rel="stylesheet" href="patch.css">') }
            $i = $html.IndexOf('</body>'); if ($i -ge 0) { $html = $html.Insert($i, '<script src="patch.js"></script>') }
            Set-Entry $zip 'index.html' $html
            Set-Entry $zip 'patch.css' $css
            Set-Entry $zip 'patch.js' $js
            Set-Entry $zip 'adpatch.version' $ver
        } finally { $zip.Dispose() }
        Move-Item $tmp $Spa -Force
        Log "patch $ver applied"
    } finally { if (Test-Path $tmp) { Remove-Item $tmp -Force -ErrorAction SilentlyContinue } }
}

function Get-Bytes($url) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("spap_" + [guid]::NewGuid().ToString('N'))
    try {
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $tmp -TimeoutSec 20
        return ,[IO.File]::ReadAllBytes($tmp)
    } finally { if (Test-Path $tmp) { Remove-Item $tmp -Force -ErrorAction SilentlyContinue } }
}

function Get-LastCheck {
    try { if (Test-Path $CheckFile) { return [datetime]::FromBinary([long](Get-Content $CheckFile -Raw).Trim()) } } catch {}
    return [datetime]::MinValue
}
function Set-LastCheck { try { Set-Content -Path $CheckFile -Value ([datetime]::UtcNow.ToBinary()) } catch {} }

function Update-Payload {
    $pubFile = Join-Path $Root 'pubkey.xml'
    if (-not (Test-Path $pubFile)) { Log "update check skipped: pubkey.xml missing"; return }
    $base = $null
    if ($cfg.baseUrl) { $base = $cfg.baseUrl.TrimEnd('/') }
    elseif ($cfg.repo -and $cfg.repo -notmatch 'OWNER') { $base = "https://github.com/$($cfg.repo)/releases/latest/download" }
    if (-not $base) { Log "update check skipped: repo not configured"; return }

    $mBytes = Get-Bytes "$base/manifest.json"
    $sig = [Convert]::FromBase64String(([Text.Encoding]::UTF8.GetString((Get-Bytes "$base/manifest.sig"))).Trim())

    $rsa = [Security.Cryptography.RSA]::Create()
    $rsa.FromXmlString([IO.File]::ReadAllText($pubFile))
    $ok = $rsa.VerifyData($mBytes, $sig, [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
    if (-not $ok) { Log "REJECTED update: bad manifest signature"; return }

    $text = [Text.Encoding]::UTF8.GetString($mBytes).TrimStart([char]0xFEFF)
    $m = $text | ConvertFrom-Json
    $new = [version]$m.version
    $cur = [version](Get-PayloadVersion)
    if ($new -le $cur) { Log "payload is up to date ($cur)"; return }

    $stage = Join-Path $Root 'payload.new'
    if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
    New-Item -ItemType Directory -Path $stage | Out-Null
    foreach ($f in $m.files) {
        if ($Allowed -notcontains $f.name) { Remove-Item $stage -Recurse -Force; Log "REJECTED update: unexpected file $($f.name)"; return }
        $bytes = Get-Bytes "$base/$($f.name)"
        $sha = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($bytes)).Replace('-', '').ToLower()
        if ($sha -ne $f.sha256.ToLower()) { Remove-Item $stage -Recurse -Force; Log "REJECTED update: hash mismatch for $($f.name)"; return }
        [IO.File]::WriteAllBytes((Join-Path $stage $f.name), $bytes)
    }
    foreach ($n in $Allowed) { if (-not (Test-Path (Join-Path $stage $n))) { Remove-Item $stage -Recurse -Force; Log "REJECTED update: $n missing"; return } }
    [IO.File]::WriteAllText((Join-Path $stage 'version.txt'), [string]$new)

    $old = Join-Path $Root 'payload.old'
    if (Test-Path $old) { Remove-Item $old -Recurse -Force }
    Move-Item $Payload $old
    Move-Item $stage $Payload
    Remove-Item $old -Recurse -Force
    Log "payload updated $cur -> $new (takes effect when Spotify is closed)"
}

Log "agent started (once=$([bool]$Once), launch=$([bool]$Launch))"

# --- launch mode: patch while Spotify is still closed, then start it. Spotify must start even if patching fails.
if ($Launch) {
    try {
        if (-not (Get-Process $ProcName -ErrorAction SilentlyContinue)) {
            $st = Get-PatchState
            if ($st -eq 'unpatched' -or $st -eq 'outdated') { Apply-Patch }
        }
    } catch { Log "pre-launch patch failed: $($_.Exception.Message)" }
    try { Start-Spotify } catch { Log "failed to start Spotify: $($_.Exception.Message)" }
}

$lastCheck = Get-LastCheck
$nextCheck = if ($lastCheck -eq [datetime]::MinValue) { Get-Date } else { $lastCheck.ToLocalTime().AddHours($checkHours) }
$lastSig = ''
$state = 'nofile'
$lastRestart = [datetime]::MinValue
$wasRunning = $false
$seen = $false
$goneSince = $null
$deferLogged = $false
$startedAt = Get-Date
$loops = 0
while ($true) {
    $loops++
    if ((Get-Date) -ge $nextCheck) {
        try { Update-Payload; Set-LastCheck; $nextCheck = (Get-Date).AddHours($checkHours) }
        catch { Log "update check failed: $($_.Exception.Message)"; $nextCheck = (Get-Date).AddMinutes(10) }
    }
    $running = $false
    try {
        $procs = @(Get-Process $ProcName -ErrorAction SilentlyContinue)
        $running = $procs.Count -gt 0
        if ($running -and -not $wasRunning) { Log "Spotify started"; $deferLogged = $false }
        if (-not $running -and $wasRunning) { Log "Spotify closed" }
        $wasRunning = $running
        if ($running) { $seen = $true; $goneSince = $null } elseif (-not $goneSince) { $goneSince = Get-Date }

        if (Test-Path $Spa) {
            $ver = Get-PayloadVersion
            $fi = Get-Item $Spa
            $sig = "$($fi.Length)|$($fi.LastWriteTimeUtc.Ticks)|$ver"
            if ($sig -ne $lastSig) {          # inspect the zip only when something changed
                $state = Get-PatchState
                $lastSig = $sig
                $deferLogged = $false
            }
            if ($state -eq 'unpatched' -or $state -eq 'outdated') {
                if (-not $running) {
                    Apply-Patch; $state = 'ok'; $lastSig = ''
                } elseif ($state -eq 'unpatched') {
                    # clean file while Spotify runs (it updated itself): ads would play, so patch and relaunch it
                    if ($autoRestart -and (((Get-Date) - $lastRestart).TotalMinutes -gt 2)) {
                        $exePath = $procs[0].Path
                        if (-not $exePath -or -not (Test-Path $exePath)) { $exePath = Join-Path $SpDir $ExeName }
                        $lastRestart = Get-Date
                        Log "Spotify is running without the patch (updated?), relaunching it"
                        $procs | Stop-Process -Force -ErrorAction SilentlyContinue
                        Start-Sleep -Seconds 2
                        try { Apply-Patch } finally { if (Test-Path $exePath) { Start-Process $exePath } }
                    } else {
                        Apply-Patch
                    }
                    $state = 'ok'; $lastSig = ''
                } elseif (-not $deferLogged) {
                    Log "new payload will be applied when Spotify is closed"   # outdated + running: do not touch the file
                    $deferLogged = $true
                }
            }
        }
    } catch { Log "patch failed (will retry): $($_.Exception.Message)" }

    if ($Once) { break }
    if ($MaxLoops -gt 0 -and $loops -ge $MaxLoops) { break }
    if (-not $running -and $goneSince) {
        $limit = if ($seen) { $graceSec } else { $startWaitSec }
        $ref = if ($seen) { $goneSince } else { $startedAt }
        if (((Get-Date) - $ref).TotalSeconds -ge $limit) { break }
    }
    Start-Sleep -Milliseconds $pollMs
}

if (-not $Once) {
    # Spotify is closed: leave it patched with the newest payload for the next start, then exit
    try {
        if (-not (Get-Process $ProcName -ErrorAction SilentlyContinue) -and (Test-Path $Spa)) {
            $st = Get-PatchState
            if ($st -eq 'unpatched' -or $st -eq 'outdated') { Apply-Patch }
        }
    } catch { Log "final patch failed: $($_.Exception.Message)" }
    Log "agent exiting"
    try { $mutex.ReleaseMutex() } catch {}
}
