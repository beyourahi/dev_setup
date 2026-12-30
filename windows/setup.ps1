#Requires -Version 5.1
# Thin backward-compatible wrapper forwarding to the unified bootstrap.ps1.
$RepoRoot = Split-Path -Parent $PSScriptRoot
$global:LASTEXITCODE = 0
& (Join-Path $RepoRoot "bootstrap.ps1") @args
exit $LASTEXITCODE
