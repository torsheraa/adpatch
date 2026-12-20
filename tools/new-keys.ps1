# Run ONCE on the maintainer machine. Creates the signing key pair.
# private.xml = SECRET (never upload, never commit). pubkey.xml goes into the installer package.
$ErrorActionPreference = 'Stop'
$pkg = Split-Path $PSScriptRoot -Parent
$priv = Join-Path $PSScriptRoot 'private.xml'
if (Test-Path $priv) { throw "private.xml already exists. Refusing to overwrite your signing key." }
$rsa = [Security.Cryptography.RSA]::Create(3072)
[IO.File]::WriteAllText($priv, $rsa.ToXmlString($true))
[IO.File]::WriteAllText((Join-Path $pkg 'pubkey.xml'), $rsa.ToXmlString($false))
Write-Host "Created tools\private.xml (SECRET, back it up offline) and pubkey.xml (ships with installer)."
