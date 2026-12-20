# Usage: powershell -File tools\release.ps1 -Version 1.0.1
# Takes payload\patch.js + payload\patch.css, writes signed files to dist\.
# Then upload everything from dist\ to a GitHub Release (tag v<Version>).
param([Parameter(Mandatory)][string]$Version)
$ErrorActionPreference = 'Stop'
$pkg = Split-Path $PSScriptRoot -Parent
$priv = Join-Path $PSScriptRoot 'private.xml'
if (-not (Test-Path $priv)) { throw "tools\private.xml missing. Run tools\new-keys.ps1 first." }
[void][version]$Version
$dist = Join-Path $pkg 'dist'
New-Item -ItemType Directory -Force -Path $dist | Out-Null

$files = @()
foreach ($n in 'patch.js', 'patch.css') {
    Copy-Item (Join-Path $pkg "payload\$n") (Join-Path $dist $n) -Force
    $h = (Get-FileHash (Join-Path $dist $n) -Algorithm SHA256).Hash.ToLower()
    $files += [ordered]@{ name = $n; sha256 = $h }
}
$manifest = [ordered]@{ version = $Version; files = $files } | ConvertTo-Json -Depth 5
$mPath = Join-Path $dist 'manifest.json'
[IO.File]::WriteAllText($mPath, $manifest, (New-Object Text.UTF8Encoding($false)))

$rsa = [Security.Cryptography.RSA]::Create()
$rsa.FromXmlString([IO.File]::ReadAllText($priv))
$sig = $rsa.SignData([IO.File]::ReadAllBytes($mPath), [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
[IO.File]::WriteAllText((Join-Path $dist 'manifest.sig'), [Convert]::ToBase64String($sig))
[IO.File]::WriteAllText((Join-Path $pkg 'payload\version.txt'), $Version)

Write-Host "Signed release $Version in $dist"
Write-Host "Upload with GitHub CLI:"
Write-Host "  gh release create v$Version dist/manifest.json dist/manifest.sig dist/patch.js dist/patch.css --title v$Version"
