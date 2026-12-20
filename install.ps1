$ErrorActionPreference = 'Stop'
$src  = $PSScriptRoot
$Root = if ($env:SPAP_HOME) { $env:SPAP_HOME } else { Join-Path $env:LOCALAPPDATA 'SpotifyAdPatch' }
$SpDir = if ($env:SPAP_SPOTIFY_DIR) { $env:SPAP_SPOTIFY_DIR } else { Join-Path $env:APPDATA 'Spotify' }
$spa = Join-Path $SpDir 'Apps\xpui.spa'
$exe = Join-Path $SpDir 'Spotify.exe'
$RunKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$wscript = Join-Path $env:WINDIR 'System32\wscript.exe'

function Stop-Agent {
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*SpotifyAdPatch*agent.ps1*' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

# Make the Spotify shortcuts and Spotify's own autostart entry open Spotify through launcher.vbs.
# Original values are saved to shortcuts.json so Uninstall.bat can put them back.
function Install-Hooks($launcher) {
    $stateFile = Join-Path $Root 'shortcuts.json'
    $state = @{ shortcuts = @(); run = $null }
    if (Test-Path $stateFile) {
        try {
            $old = Get-Content $stateFile -Raw | ConvertFrom-Json
            if ($old.shortcuts) { $state.shortcuts = @($old.shortcuts) }
            if ($old.run) { $state.run = [string]$old.run }
        } catch {}
    }
    $ws = New-Object -ComObject WScript.Shell
    $paths = @(
        (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Spotify.lnk'),
        (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Spotify.lnk')
    )
    foreach ($p in $paths) {
        if (-not (Test-Path $p)) { continue }
        try {
            $l = $ws.CreateShortcut($p)
            if ($l.TargetPath -notlike '*\Spotify.exe') { continue }     # already hooked or not ours
            $orig = [ordered]@{ path = $p; target = $l.TargetPath; args = $l.Arguments; workdir = $l.WorkingDirectory; icon = $l.IconLocation }
            $state.shortcuts = @($state.shortcuts | Where-Object { $_.path -ne $p }) + [pscustomobject]$orig
            $l.TargetPath = $wscript
            $l.Arguments = ("`"$launcher`" " + $orig.args).Trim()
            $l.WorkingDirectory = $SpDir
            $l.IconLocation = "$($orig.target),0"
            $l.Save()
            Write-Host "Shortcut hooked: $p"
        } catch { Write-Host "Could not change shortcut $p : $($_.Exception.Message)" }
    }
    # Spotify's "open at login" entry
    try {
        $v = (Get-ItemProperty -Path $RunKey -Name 'Spotify' -ErrorAction SilentlyContinue).Spotify
        if ($v -and $v -match 'Spotify\.exe' -and $v -notmatch 'wscript') {
            if ($v -match '^\s*"([^"]+)"\s*(.*)$' -or $v -match '^\s*(\S+Spotify\.exe)\s*(.*)$') { $rest = $Matches[2] } else { $rest = '' }
            $state.run = $v
            Set-ItemProperty -Path $RunKey -Name 'Spotify' -Value ("`"$wscript`" `"$launcher`" " + $rest).Trim()
            Write-Host "Spotify autostart hooked"
        }
    } catch { Write-Host "Could not change Spotify autostart: $($_.Exception.Message)" }
    [IO.File]::WriteAllText($stateFile, ($state | ConvertTo-Json -Depth 5))
}

try {
    Stop-Agent
    Get-Process Spotify -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Seconds 2

    # install Spotify if missing
    if (-not (Test-Path $spa)) {
        $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        if ($admin) { throw "Spotify cannot be installed from an Administrator window. Run Install.bat normally." }
        Write-Host "Spotify not found. Downloading official installer..."
        $setup = Join-Path $env:TEMP 'SpotifyFullSetup.exe'
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -UseBasicParsing -Uri 'https://download.scdn.co/SpotifyFullSetup.exe' -OutFile $setup
        Start-Process $setup
        $t = 0
        while (-not (Test-Path $spa) -and $t -lt 180) { Start-Sleep -Seconds 2; $t += 2 }
        if (-not (Test-Path $spa)) { throw "Spotify installation did not finish. Install it from spotify.com and run again." }
        Start-Sleep -Seconds 5
        Get-Process Spotify -ErrorAction SilentlyContinue | Stop-Process -Force
        Start-Sleep -Seconds 2
    }

    # copy files (keep a newer already-downloaded payload)
    New-Item -ItemType Directory -Force -Path $Root | Out-Null
    foreach ($f in 'agent.ps1', 'launcher.vbs', 'pubkey.xml') {
        $p = Join-Path $src $f
        if (Test-Path $p) { Copy-Item $p (Join-Path $Root $f) -Force }
    }
    # config.json: new package settings, but keep the repo the user/maintainer already set
    $newCfgPath = Join-Path $src 'config.json'
    $curCfgPath = Join-Path $Root 'config.json'
    if ((Test-Path $curCfgPath) -and (Test-Path $newCfgPath)) {
        $new = Get-Content $newCfgPath -Raw | ConvertFrom-Json
        $cur = Get-Content $curCfgPath -Raw | ConvertFrom-Json
        if ($new.repo -match 'OWNER' -and $cur.repo) { $new.repo = $cur.repo }
        $new | ConvertTo-Json | Set-Content $curCfgPath
    } elseif (Test-Path $newCfgPath) { Copy-Item $newCfgPath $curCfgPath -Force }

    $pl = Join-Path $Root 'payload'
    $newVer = [version]((Get-Content (Join-Path $src 'payload\version.txt') -Raw).Trim())
    $curVer = [version]'0.0.0'
    if (Test-Path (Join-Path $pl 'version.txt')) { $curVer = [version]((Get-Content (Join-Path $pl 'version.txt') -Raw).Trim()) }
    if ($newVer -gt $curVer) {
        New-Item -ItemType Directory -Force -Path $pl | Out-Null
        Copy-Item (Join-Path $src 'payload\*') $pl -Force
    }

    # the old version registered a login autostart for the agent: remove it (the agent now lives only while Spotify runs)
    Remove-ItemProperty -Path $RunKey -Name 'SpotifyAdPatch' -ErrorAction SilentlyContinue

    # patch right now, then hook the shortcuts and open Spotify through the launcher
    & (Join-Path $Root 'agent.ps1') -Once
    Install-Hooks (Join-Path $Root 'launcher.vbs')
    Start-Process $wscript -ArgumentList "`"$(Join-Path $Root 'launcher.vbs')`""
    Write-Host ""
    Write-Host "Done. Open Spotify from its usual shortcut: the agent starts with it and quits when Spotify is closed."
}
catch {
    Write-Host ""
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
}
