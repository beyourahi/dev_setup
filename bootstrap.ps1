#Requires -Version 5.1
[CmdletBinding()]
param(
  [string[]]$Profile = @(),
  [switch]$DryRun,
  [switch]$NoGui,
  [switch]$Check,
  [switch]$LinksOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$PackagesPath = Join-Path $RepoRoot "manifest\packages.json"
$LinksPath = Join-Path $RepoRoot "manifest\links.json"
$ValidProfiles = @("core", "dev", "ai", "cloud", "desktop")
$script:DryRunPathLogged = $false

function Write-Info([string]$Message) {
  Write-Output "[info] $Message"
}

function Write-Step([string]$Message) {
  Write-Output ""
  Write-Output "==> $Message"
}

function Write-Warn([string]$Message) {
  Write-Warning $Message
}

function Get-AppDataRoot {
  if ($env:APPDATA) { return $env:APPDATA }
  return (Join-Path $env:USERPROFILE "AppData\Roaming")
}

function Get-LocalAppDataRoot {
  if ($env:LOCALAPPDATA) { return $env:LOCALAPPDATA }
  return (Join-Path $env:USERPROFILE "AppData\Local")
}

function Get-DocumentsRoot {
  $realUserProfile = [Environment]::GetFolderPath("UserProfile")
  if ($realUserProfile -and ($env:USERPROFILE -ieq $realUserProfile)) {
    $docs = [Environment]::GetFolderPath("MyDocuments")
    if ($docs) { return $docs }
  }
  return (Join-Path $env:USERPROFILE "Documents")
}

function Resolve-Profiles([string[]]$RawList, [bool]$SkipGui) {
  $Raw = ($RawList -join ",")
  if ([string]::IsNullOrWhiteSpace($Raw)) {
    if ($SkipGui) {
      $Raw = "core,dev,ai,cloud"
    } else {
      $Raw = "core,dev,ai,cloud,desktop"
    }
  }

  $selected = New-Object System.Collections.Generic.List[string]
  foreach ($part in ($Raw -split ",")) {
    $name = $part.Trim()
    if (-not $name) { continue }
    if ($ValidProfiles -notcontains $name) {
      throw "Unknown profile: $name (valid: $($ValidProfiles -join ','))"
    }
    if ($SkipGui -and $name -eq "desktop") { continue }
    if (-not $selected.Contains($name)) {
      $selected.Add($name)
    }
  }
  if ($selected.Count -eq 0) {
    throw "No active profiles selected."
  }
  return ,$selected.ToArray()
}

function Get-OptionalProperty($Obj, [string]$Name, $Default = $null) {
  if ($null -eq $Obj) { return $Default }
  $prop = $Obj.PSObject.Properties[$Name]
  if ($null -eq $prop) { return $Default }
  return $prop.Value
}

function Test-PackageMatches($Pkg, [string[]]$ActiveProfiles) {
  $oses = Get-OptionalProperty $Pkg "os" @("macos", "linux", "windows")
  if ($oses -notcontains "windows") { return $false }
  foreach ($p in $Pkg.profiles) {
    if ($ActiveProfiles -contains $p) { return $true }
  }
  return $false
}

function Get-CheckCommand($Pkg) {
  $winCmd = Get-OptionalProperty $Pkg "check_cmd_windows" $null
  if ($winCmd) { return [string]$winCmd }
  $cmd = Get-OptionalProperty $Pkg "check_cmd" $null
  if ($cmd) { return [string]$cmd }
  return $null
}

function Test-CommandPresent([string]$Cmd) {
  if (-not $Cmd) { return $false }
  return ($null -ne (Get-Command $Cmd -ErrorAction SilentlyContinue))
}

function Test-WindowsAppInstalled([string]$ExeName) {
  if (-not $ExeName) { return $false }
  if (Test-CommandPresent $ExeName) { return $true }

  $regPaths = @(
    "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\$ExeName",
    "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\$ExeName"
  )
  foreach ($rp in $regPaths) {
    if (Test-Path -LiteralPath $rp) {
      try {
        $exePath = (Get-ItemProperty -LiteralPath $rp -ErrorAction Stop).'(default)'
        if ($exePath) {
          $exePath = $exePath.Trim('"')
          if (Test-Path -LiteralPath $exePath) { return $true }
        }
      } catch {
        # Ignore unreadable registry key and continue fallback checks.
      }
    }
  }

  if ($ExeName -ieq "chrome.exe") {
    $candidates = @()
    if ($env:ProgramFiles) {
      $candidates += (Join-Path $env:ProgramFiles "Google\Chrome\Application\chrome.exe")
    }
    if (${env:ProgramFiles(x86)}) {
      $candidates += (Join-Path ${env:ProgramFiles(x86)} "Google\Chrome\Application\chrome.exe")
    }
    $candidates += (Join-Path (Get-LocalAppDataRoot) "Google\Chrome\Application\chrome.exe")
    foreach ($c in $candidates) {
      if (Test-Path -LiteralPath $c) { return $true }
    }
  }

  return $false
}

function Test-PackageInstalled($Pkg) {
  $cmd = Get-CheckCommand $Pkg
  if ($cmd -and (Test-CommandPresent $cmd)) { return $true }
  $appExe = Get-OptionalProperty $Pkg "check_app_exe_windows" $null
  if ($appExe -and (Test-WindowsAppInstalled ([string]$appExe))) { return $true }
  return $false
}

function Test-EntryExists([string]$Path) {
  return ($null -ne (Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue))
}

function Expand-LinkDest([string]$RawDest) {
  $expanded = $RawDest
  if ($expanded.StartsWith("~/Documents/")) {
    $expanded = Join-Path (Get-DocumentsRoot) ($expanded.Substring(12) -replace "/", "\")
  } elseif ($expanded.StartsWith("~/")) {
    $expanded = Join-Path $env:USERPROFILE ($expanded.Substring(2) -replace "/", "\")
  } elseif ($expanded.StartsWith('$APPDATA/')) {
    $expanded = Join-Path (Get-AppDataRoot) ($expanded.Substring(9) -replace "/", "\")
  } else {
    $expanded = $expanded -replace "/", "\"
  }
  return $expanded
}

function Get-NextBackupPath([string]$Dest) {
  $ts = Get-Date -Format "yyyyMMddHHmmss"
  $candidate = "$Dest.bak.$ts"
  $n = 1
  while (Test-EntryExists $candidate) {
    $candidate = "$Dest.bak.$ts.$n"
    $n++
  }
  return $candidate
}

function Test-FileContentEqual([string]$PathA, [string]$PathB) {
  if (-not (Test-Path -LiteralPath $PathA -PathType Leaf) -or -not (Test-Path -LiteralPath $PathB -PathType Leaf)) {
    return $false
  }
  $hashA = (Get-FileHash -LiteralPath $PathA -Algorithm SHA256).Hash
  $hashB = (Get-FileHash -LiteralPath $PathB -Algorithm SHA256).Hash
  return ($hashA -eq $hashB)
}

function Test-SymlinkMatches([string]$Dest, [string]$ExpectedTarget) {
  $item = Get-Item -LiteralPath $Dest -Force -ErrorAction SilentlyContinue
  if ($null -eq $item) { return $false }
  if ($item.LinkType -ne "SymbolicLink") { return $false }
  $targets = @($item.Target)
  if ($targets.Count -eq 0) { return $false }
  $resolvedExpected = (Resolve-Path -LiteralPath $ExpectedTarget).Path
  foreach ($t in $targets) {
    if ($t -eq $ExpectedTarget -or $t -eq $resolvedExpected) {
      return $true
    }
  }
  return $false
}

function Ensure-UserPathEntries([bool]$IsDryRun) {
  $appData = Get-AppDataRoot
  $localAppData = Get-LocalAppDataRoot

  # Lowest precedence first so prepending puts .local\bin and .agents\bin at the front.
  $userBinsPrependOrder = @(
    (Join-Path $appData "npm"),
    (Join-Path $localAppData "Microsoft\WinGet\Links"),
    (Join-Path $env:USERPROFILE ".cargo\bin"),
    (Join-Path $env:USERPROFILE ".bun\bin"),
    (Join-Path $env:USERPROFILE ".agents\bin"),
    (Join-Path $env:USERPROFILE ".local\bin")
  )

  # Highest precedence first for persistent User PATH.
  $userBinsPersistOrder = @(
    (Join-Path $env:USERPROFILE ".local\bin"),
    (Join-Path $env:USERPROFILE ".agents\bin"),
    (Join-Path $env:USERPROFILE ".bun\bin"),
    (Join-Path $env:USERPROFILE ".cargo\bin"),
    (Join-Path $localAppData "Microsoft\WinGet\Links"),
    (Join-Path $appData "npm")
  )

  foreach ($dir in @((Join-Path $env:USERPROFILE ".local\bin"), (Join-Path $env:USERPROFILE ".agents\bin"))) {
    if (-not (Test-Path -LiteralPath $dir)) {
      if ($IsDryRun) {
        if (-not $script:DryRunPathLogged) {
          Write-Output "[dry-run] mkdir $dir"
        }
      } else {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
      }
    }
  }

  foreach ($bin in $userBinsPrependOrder) {
    if ((Test-Path -LiteralPath $bin) -and -not (($env:PATH -split ";") -contains $bin)) {
      $env:PATH = "$bin;$env:PATH"
    }
  }

  if ($IsDryRun) {
    if (-not $script:DryRunPathLogged) {
      Write-Output "[dry-run] ensure User PATH contains .local\bin, .agents\bin, .bun\bin, .cargo\bin, WinGet\Links, npm"
      $script:DryRunPathLogged = $true
    }
    return
  }

  if ($LinksOnly -or $env:DEV_SETUP_SKIP_USER_PATH -eq "1") {
    return
  }

  $currentUserPath = [Environment]::GetEnvironmentVariable("Path", "User")
  $existing = New-Object System.Collections.Generic.List[string]
  if ($currentUserPath) {
    foreach ($p in ($currentUserPath -split ";")) {
      if ($p -and -not $existing.Contains($p)) { $existing.Add($p) }
    }
  }

  $toPrepend = New-Object System.Collections.Generic.List[string]
  foreach ($bin in $userBinsPersistOrder) {
    $mustEnsure = ($bin -like "*\.local\bin") -or ($bin -like "*\.agents\bin") -or (Test-Path -LiteralPath $bin)
    if ($mustEnsure -and -not $existing.Contains($bin) -and -not $toPrepend.Contains($bin)) {
      $toPrepend.Add($bin)
    }
  }

  if ($toPrepend.Count -gt 0) {
    $merged = New-Object System.Collections.Generic.List[string]
    foreach ($p in $toPrepend) { $merged.Add($p) }
    foreach ($p in $existing) { $merged.Add($p) }
    [Environment]::SetEnvironmentVariable("Path", ($merged -join ";"), "User")
    Write-Info "Updated User PATH with standard CLI bin directories."
  }
}

function Invoke-DeclarativeLinks($LinksManifest, [bool]$IsDryRun, [bool]$SkipGui) {
  $created = 0
  $backedUp = 0
  $unchanged = 0
  $skipped = 0
  $planned = 0

  foreach ($entry in $LinksManifest.links) {
    if ($entry.os -notcontains "windows") { continue }
    $isGui = [bool](Get-OptionalProperty $entry "gui" $false)
    if ($isGui -and $SkipGui) {
      Write-Info "link[$($entry.id)]: skipped (-NoGui)"
      $skipped++
      continue
    }

    $srcAbs = Join-Path $RepoRoot ($entry.src -replace "/", "\")
    if (-not (Test-Path -LiteralPath $srcAbs)) {
      throw "link[$($entry.id)]: missing source $srcAbs"
    }
    $dest = Expand-LinkDest $entry.dest
    $destDir = Split-Path -Parent $dest

    if ($entry.mode -eq "template-if-missing") {
      if (Test-EntryExists $dest) {
        Write-Info "link[$($entry.id)]: preserved existing $dest"
        $unchanged++
        continue
      }
      if ($IsDryRun) {
        Write-Output "[dry-run] copy template $srcAbs -> $dest"
        $planned++
        continue
      }
      if (-not (Test-Path -LiteralPath $destDir)) {
        New-Item -ItemType Directory -Path $destDir -Force | Out-Null
      }
      Copy-Item -LiteralPath $srcAbs -Destination $dest
      Write-Info "link[$($entry.id)]: created from template $dest"
      $created++
      continue
    }

    if ($entry.mode -eq "symlink") {
      if (Test-SymlinkMatches $dest $srcAbs) {
        Write-Info "link[$($entry.id)]: unchanged symlink ($dest)"
        $unchanged++
        continue
      }
      if ((Test-Path -LiteralPath $dest -PathType Leaf) -and (Test-FileContentEqual $dest $srcAbs)) {
        Write-Info "link[$($entry.id)]: unchanged copy ($dest)"
        $unchanged++
        continue
      }

      if (Test-EntryExists $dest) {
        $backupPath = Get-NextBackupPath $dest
        if ($IsDryRun) {
          Write-Output "[dry-run] backup $dest -> $backupPath"
          Write-Output "[dry-run] link $dest -> $srcAbs (fallback copy if Developer Mode is off)"
          $planned++
          continue
        }
        Move-Item -LiteralPath $dest -Destination $backupPath -Force
        Write-Info "link[$($entry.id)]: backed up existing entry to $backupPath"
        $backedUp++
      } elseif ($IsDryRun) {
        Write-Output "[dry-run] link $dest -> $srcAbs (fallback copy if Developer Mode is off)"
        $planned++
        continue
      }

      if (-not (Test-Path -LiteralPath $destDir)) {
        New-Item -ItemType Directory -Path $destDir -Force | Out-Null
      }

      try {
        New-Item -ItemType SymbolicLink -Path $dest -Target $srcAbs -ErrorAction Stop | Out-Null
        Write-Info "link[$($entry.id)]: linked $dest -> $srcAbs"
      } catch {
        Write-Warn "link[$($entry.id)]: symlink failed (enable Windows Developer Mode for symlinks); falling back to copy."
        Copy-Item -LiteralPath $srcAbs -Destination $dest -Force
        Write-Info "link[$($entry.id)]: copied $srcAbs -> $dest"
      }
      $created++
      continue
    }

    throw "link[$($entry.id)]: unsupported mode '$($entry.mode)'"
  }

  Write-Info "links summary: created=$created backed_up=$backedUp unchanged=$unchanged skipped=$skipped dry_run_planned=$planned"
}

function Invoke-Doctor($PackagesManifest, $LinksManifest, [string[]]$ActiveProfiles, [bool]$SkipGui) {
  $reqOk = 0
  $reqMissing = 0
  $optOk = 0
  $optMissing = 0
  $linksOk = 0
  $linksBroken = 0

  Write-Output "dev_setup doctor (os=windows profiles=$($ActiveProfiles -join ','))"
  Write-Output ""
  Write-Output "Tools:"
  foreach ($pkg in $PackagesManifest.packages) {
    if (-not (Test-PackageMatches $pkg $ActiveProfiles)) { continue }
    $cmd = Get-CheckCommand $pkg
    $appExe = Get-OptionalProperty $pkg "check_app_exe_windows" $null
    $probeLabel = if ($cmd) { $cmd } elseif ($appExe) { [string]$appExe } else { $null }
    if (-not $probeLabel) { continue }
    $isOpt = [bool](Get-OptionalProperty $pkg "optional" $false)
    if (Test-PackageInstalled $pkg) {
      if ($isOpt) { $optOk++ } else { $reqOk++ }
      Write-Output ("  {0,-22} {1,-18} ok" -f $pkg.id, $probeLabel)
    } else {
      if ($isOpt) {
        $optMissing++
        Write-Output ("  {0,-22} {1,-18} optional_missing" -f $pkg.id, $probeLabel)
      } else {
        $reqMissing++
        Write-Output ("  {0,-22} {1,-18} missing" -f $pkg.id, $probeLabel)
      }
    }
  }

  Write-Output ""
  Write-Output "Links:"
  foreach ($entry in $LinksManifest.links) {
    if ($entry.os -notcontains "windows") { continue }
    $isGui = [bool](Get-OptionalProperty $entry "gui" $false)
    if ($isGui -and $SkipGui) { continue }
    $srcAbs = Join-Path $RepoRoot ($entry.src -replace "/", "\")
    $dest = Expand-LinkDest $entry.dest
    $status = "missing"
    if ($entry.mode -eq "template-if-missing") {
      if (Test-EntryExists $dest) { $status = "ok"; $linksOk++ } else { $linksBroken++ }
    } else {
      if ((Test-SymlinkMatches $dest $srcAbs) -or ((Test-Path -LiteralPath $dest -PathType Leaf) -and (Test-FileContentEqual $dest $srcAbs))) {
        $status = "ok"
        $linksOk++
      } elseif (Test-EntryExists $dest) {
        $status = "drift"
        $linksBroken++
      } else {
        $linksBroken++
      }
    }
    Write-Output ("  {0,-28} {1,-19} {2}" -f $entry.id, $entry.mode, $status)
  }

  Write-Output ""
  Write-Output "Summary: required_ok=$reqOk required_missing=$reqMissing optional_ok=$optOk optional_missing=$optMissing links_ok=$linksOk links_broken=$linksBroken"
  if ($reqMissing -gt 0 -or $linksBroken -gt 0) {
    exit 1
  }
  exit 0
}

function Invoke-OfficialInstaller([string]$InstallerId, [bool]$IsDryRun) {
  switch ($InstallerId) {
    "bun" {
      if ($IsDryRun) {
        Write-Output "[dry-run] irm https://bun.sh/install.ps1 | iex"
      } else {
        Write-Info "Installing Bun via official PowerShell installer..."
        Invoke-Expression (Invoke-RestMethod "https://bun.sh/install.ps1")
      }
    }
    "uv" {
      if ($IsDryRun) {
        Write-Output "[dry-run] irm https://astral.sh/uv/install.ps1 | iex"
      } else {
        Write-Info "Installing uv via official PowerShell installer..."
        Invoke-Expression (Invoke-RestMethod "https://astral.sh/uv/install.ps1")
      }
    }
    "claude" {
      if ($IsDryRun) {
        Write-Output "[dry-run] irm https://claude.ai/install.ps1 | iex"
      } else {
        Write-Info "Installing Claude Code via official PowerShell installer..."
        Invoke-Expression (Invoke-RestMethod "https://claude.ai/install.ps1")
      }
    }
    "rustup" {
      if ($IsDryRun) {
        Write-Output "[dry-run] winget install --id Rustlang.Rustup --exact --silent"
      } else {
        Write-Warn "Install Rustup via winget (Rustlang.Rustup) or https://rustup.rs."
      }
    }
    "opencode" {
      if ($IsDryRun) {
        Write-Output "[dry-run] install opencode via bun/npm global (opencode-ai)"
      } else {
        Write-Info "OpenCode will install via bun/npm global package."
      }
    }
    default {
      Write-Info "No Windows script installer for '$InstallerId'; relying on winget or npm/bun."
    }
  }
}

$PackagesManifest = Get-Content -LiteralPath $PackagesPath -Raw | ConvertFrom-Json
$LinksManifest = Get-Content -LiteralPath $LinksPath -Raw | ConvertFrom-Json
$ActiveProfiles = Resolve-Profiles $Profile ([bool]$NoGui)

if ($Check) {
  Invoke-Doctor $PackagesManifest $LinksManifest $ActiveProfiles ([bool]$NoGui)
}

Write-Step "dev_setup bootstrap (os=windows profiles=$($ActiveProfiles -join ',') dry_run=$([bool]$DryRun) no_gui=$([bool]$NoGui) links_only=$([bool]$LinksOnly))"

Ensure-UserPathEntries ([bool]$DryRun)

if (-not $LinksOnly) {
  $hasWinget = Test-CommandPresent "winget"
  $wingetQueue = New-Object System.Collections.Generic.List[string]
  $fallbackCandidates = New-Object System.Collections.Generic.List[object]
  $bunGlobals = New-Object System.Collections.Generic.List[string]
  $npmGlobals = New-Object System.Collections.Generic.List[string]

  foreach ($pkg in $PackagesManifest.packages) {
    if (-not (Test-PackageMatches $pkg $ActiveProfiles)) { continue }
    if (Test-PackageInstalled $pkg) { continue }
    $cmd = Get-CheckCommand $pkg

    $wg = Get-OptionalProperty $pkg "winget" $null
    $inst = Get-OptionalProperty $pkg "installer" $null
    $bg = Get-OptionalProperty $pkg "bun_global" $null
    $ng = Get-OptionalProperty $pkg "npm_global" $null

    if ($wg) {
      if (-not $wingetQueue.Contains($wg)) { $wingetQueue.Add($wg) }
    }
    if ($inst) {
      $fallbackCandidates.Add([PSCustomObject]@{ Id = $pkg.id; Cmd = $cmd; Installer = $inst; HasWinget = [bool]$wg })
    }

    if ($bg -and -not $wg) {
      if (-not $bunGlobals.Contains($bg)) { $bunGlobals.Add($bg) }
    } elseif ($ng -and -not $wg) {
      if (-not $npmGlobals.Contains($ng)) { $npmGlobals.Add($ng) }
    }
  }

  if ($wingetQueue.Count -gt 0) {
    Write-Step "Installing Windows packages via winget"
    if (-not $hasWinget -and -not $DryRun) {
      Write-Warn "winget is not available; falling back to official installers where available."
    } else {
      foreach ($wgId in $wingetQueue) {
        if ($DryRun) {
          Write-Output "[dry-run] winget install --id $wgId --exact --silent --accept-package-agreements --accept-source-agreements"
        } else {
          $global:LASTEXITCODE = 0
          & winget install --id $wgId --exact --silent --accept-package-agreements --accept-source-agreements
          if ($LASTEXITCODE -ne 0) {
            Write-Warn "winget install '$wgId' exited with code $LASTEXITCODE (may already be installed or unavailable)."
          }
        }
      }
    }
  }

  Ensure-UserPathEntries ([bool]$DryRun)

  $installerQueue = New-Object System.Collections.Generic.List[string]
  foreach ($cand in $fallbackCandidates) {
    if ($cand.Cmd -and (Test-CommandPresent $cand.Cmd)) { continue }
    if ($DryRun -and $cand.HasWinget -and $hasWinget) { continue }
    if (-not $installerQueue.Contains($cand.Installer)) {
      $installerQueue.Add($cand.Installer)
    }
  }

  if ($installerQueue.Count -gt 0) {
    Write-Step "Running official user-space installers"
    foreach ($inst in $installerQueue) {
      Invoke-OfficialInstaller $inst ([bool]$DryRun)
    }
  }

  Ensure-UserPathEntries ([bool]$DryRun)

  if ($bunGlobals.Count -gt 0) {
    Write-Step "Installing global JS CLIs via bun"
    if ($DryRun) {
      Write-Output "[dry-run] bun add -g $($bunGlobals -join ' ')"
    } elseif (Test-CommandPresent "bun") {
      & bun add -g @($bunGlobals)
    } elseif (Test-CommandPresent "npm") {
      & npm install -g @($bunGlobals)
    } else {
      Write-Warn "Neither bun nor npm is available; skipping global JS CLIs ($($bunGlobals -join ', '))."
    }
  }

  if ($npmGlobals.Count -gt 0) {
    Write-Step "Installing global JS CLIs via npm"
    if ($DryRun) {
      Write-Output "[dry-run] npm install -g $($npmGlobals -join ' ')"
    } elseif (Test-CommandPresent "npm") {
      & npm install -g @($npmGlobals)
    } else {
      Write-Warn "npm not installed; skipping ($($npmGlobals -join ', '))."
    }
  }
}

Write-Step "Applying declarative config links"
Invoke-DeclarativeLinks $LinksManifest ([bool]$DryRun) ([bool]$NoGui)

if (-not $LinksOnly -and -not $NoGui -and ($ActiveProfiles -contains "desktop") -and (Test-CommandPresent "code")) {
  $extPath = Join-Path $RepoRoot "shared\vscode\extensions.txt"
  if (Test-Path -LiteralPath $extPath) {
    Write-Step "Installing VS Code extensions"
    foreach ($line in (Get-Content -LiteralPath $extPath)) {
      $ext = ($line -split "#")[0].Trim()
      if (-not $ext) { continue }
      if ($DryRun) {
        Write-Output "[dry-run] code --install-extension $ext --force"
      } else {
        & code --install-extension $ext --force | Out-Null
      }
    }
  }
}

Write-Step "Bootstrap complete"
if ($DryRun) {
  Write-Info "Dry-run finished with zero system changes."
} else {
  Write-Info "Run '.\bootstrap.ps1 -Check -Profile $($ActiveProfiles -join ',')' to verify your setup."
}
exit 0
