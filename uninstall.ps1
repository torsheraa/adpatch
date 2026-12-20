$ErrorActionPreference = 'Continue'
$Root = if ($env:SPAP_HOME) { $env:SPAP_HOME } else { Join-Path $env:LOCALAPPDATA 'SpotifyAdPatch' }
$SpDir = if ($env:SPAP_SPOTIFY_DIR) { $env:SPAP_SPOTIFY_DIR } else { Join-Path $env:APPDATA 'Spotify' }
$spa = Join-Path $SpDir 'Apps\xpui.spa'
$RunKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'

Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like '*SpotifyAdPatch*agent.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Remove-ItemProperty -Path $RunKey -Name 'SpotifyAdPatch' -ErrorAction SilentlyContinue
Get-Process Spotify -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Seconds 2

# put the original shortcuts and Spotify autostart back
$stateFile = Join-Path $Root 'shortcuts.json'
if (Test-Path $stateFile) {
    try {
        $state = Get-Content $stateFile -Raw | ConvertFrom-Json
        $ws = New-Object -ComObject WScript.Shell
        foreach ($s in @($state.shortcuts)) {
            try {
                if (-not (Test-Path $s.path)) { continue }
                $l = $ws.CreateShortcut($s.path)
                $l.TargetPath = $s.target; $l.Arguments = [string]$s.args
                $l.WorkingDirectory = [string]$s.workdir; $l.IconLocation = [string]$s.icon
                $l.Save()
            } catch { Write-Host "Could not restore $($s.path): $($_.Exception.Message)" }
        }
        if ($state.run) { Set-ItemProperty -Path $RunKey -Name 'Spotify' -Value ([string]$state.run) }
        Write-Host "Shortcuts and autostart restored."
    } catch { Write-Host "Could not read shortcuts.json: $($_.Exception.Message)" }
}
if (Test-Path "$spa.bak") { Copy-Item "$spa.bak" $spa -Force; Remove-Item "$spa.bak" -Force; Write-Host "Original Spotify UI restored." }
if (Test-Path $Root) { Remove-Item $Root -Recurse -Force }
$exe = Join-Path $SpDir 'Spotify.exe'
if (Test-Path $exe) { Start-Process $exe }
Write-Host "Uninstalled."
