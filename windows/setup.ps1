#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path -Parent $PSScriptRoot

Write-Host "Importing winget packages..."
winget import -i (Join-Path $PSScriptRoot "winget-packages.json") --accept-package-agreements --accept-source-agreements --ignore-unavailable

if (-not (Get-Command bun -ErrorAction SilentlyContinue)) {
  Write-Host "Installing Bun..."
  Invoke-Expression (Invoke-RestMethod "https://bun.sh/install.ps1")
}

# Refresh PATH for current session.
$userBins = @(
  "$env:USERPROFILE\.bun\bin",
  "$env:USERPROFILE\.cargo\bin",
  "$env:USERPROFILE\.local\bin",
  "$env:LOCALAPPDATA\Microsoft\WinGet\Links",
  "$env:APPDATA\npm"
)
foreach ($bin in $userBins) {
  if ((Test-Path $bin) -and -not (($env:PATH -split ';') -contains $bin)) {
    $env:PATH = "$bin;$env:PATH"
  }
}

# Persist user PATH entries cleanly.
$currentUserPath = [Environment]::GetEnvironmentVariable("Path", "User")
$pathParts = @()
if ($currentUserPath) { $pathParts = $currentUserPath -split ';' | Where-Object { $_ } }
$updated = $false
foreach ($bin in $userBins) {
  if ((Test-Path $bin) -and -not ($pathParts -contains $bin)) {
    $pathParts += $bin
    $updated = $true
  }
}
if ($updated) {
  [Environment]::SetEnvironmentVariable("Path", ($pathParts -join ';'), "User")
}

Write-Host "Installing global JS/AI CLIs..."
bun add -g pnpm lighthouse tasks-axi quota-axi @playwright/cli @trailhq/trail-code
npm install -g cf@latest

Write-Host "Installing PowerShell profile..."
$profileDir = Split-Path -Parent $PROFILE
if (-not (Test-Path $profileDir)) {
  New-Item -ItemType Directory -Path $profileDir -Force | Out-Null
}
Copy-Item (Join-Path $PSScriptRoot "profile.ps1") $PROFILE -Force

Write-Host "Installing global gitignore and VS Code settings..."
Copy-Item (Join-Path $RepoRoot "shared\git\gitignore_global") (Join-Path $env:USERPROFILE ".gitignore_global") -Force

$gitConfig = Join-Path $env:USERPROFILE ".gitconfig"
if (-not (Test-Path $gitConfig)) {
  Copy-Item (Join-Path $RepoRoot "shared\git\gitconfig.example") $gitConfig
  Write-Host "Created ~/.gitconfig from template — fill in your name and email."
}

$vscodeUser = Join-Path $env:APPDATA "Code\User"
if (-not (Test-Path $vscodeUser)) {
  New-Item -ItemType Directory -Path $vscodeUser -Force | Out-Null
}
Copy-Item (Join-Path $RepoRoot "shared\vscode\settings.json") (Join-Path $vscodeUser "settings.json") -Force

if (Get-Command code -ErrorAction SilentlyContinue) {
  Get-Content (Join-Path $RepoRoot "shared\vscode\extensions.txt") | Where-Object { $_ -and -not $_.StartsWith("#") } | ForEach-Object {
    code --install-extension $_ --force | Out-Null
  }
}

Write-Host "Windows setup complete. Open a new terminal and run: gh auth login"
