# Ensure user CLI bin directories are always on PATH (highest precedence last when prepending).
$extraPaths = @(
  "$env:APPDATA\npm",
  "$env:LOCALAPPDATA\Microsoft\WinGet\Links",
  "$env:USERPROFILE\.cargo\bin",
  "$env:USERPROFILE\.bun\bin",
  "$env:USERPROFILE\.agents\bin",
  "$env:USERPROFILE\.local\bin"
)

foreach ($p in $extraPaths) {
  if ((Test-Path $p) -and -not (($env:PATH -split ';') -contains $p)) {
    $env:PATH = "$p;$env:PATH"
  }
}

# Short dev aliases matching macOS workflow.
Set-Alias -Name g -Value git
Set-Alias -Name b -Value bun
Set-Alias -Name bx -Value bunx
Set-Alias -Name oc -Value opencode
Set-Alias -Name cc -Value claude

Remove-Item Alias:gl -Force -ErrorAction SilentlyContinue
function gs { git status @args }
function gl { git log --oneline @args }
function bi { bun install @args }
function bd { bun run dev @args }
function bb { bun run build @args }

# Machine-local overrides (gitignored, never commit).
$localProfile = Join-Path $env:USERPROFILE "profile.local.ps1"
if (Test-Path $localProfile) {
  . $localProfile
}
