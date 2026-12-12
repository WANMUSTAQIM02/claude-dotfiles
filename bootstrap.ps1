# Restore Claude Code settings, skills, agents, commands and plugins from this repo
# on Windows. Safe to run again: it merges config changes made on this PC with the
# repo, keeps existing links and installs only the plugins that are missing.
# Folders are linked with junctions (no admin rights needed). settings.json and
# CLAUDE.md are symlinked when Windows allows it (Developer Mode or admin) and
# copied otherwise; claude-sync keeps the copies in step with the repo.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Off

$RepoUrl     = if ($env:CLAUDE_DOTFILES_REPO) { $env:CLAUDE_DOTFILES_REPO } else { 'https://github.com/WANMUSTAQIM02/claude-dotfiles.git' }
$DotfilesDir = if ($env:DOTFILES_DIR) { $env:DOTFILES_DIR } else { Join-Path $HOME 'claude-dotfiles' }
$ClaudeDir   = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
$DotfilesDir = [IO.Path]::GetFullPath($DotfilesDir)
$ClaudeDir   = [IO.Path]::GetFullPath($ClaudeDir)
$Src      = Join-Path $DotfilesDir 'claude'
$BaseDir  = Join-Path $ClaudeDir '.claude-sync-base'   # what claude-sync last synced (see sync.sh)
$Files    = @('settings.json', 'CLAUDE.md')
$Dirs     = @('skills', 'agents', 'commands', 'hud')
$Stamp    = Get-Date -Format 'yyyyMMdd-HHmmss'
$LocalBin = Join-Path $HOME '.local\bin'
$script:Failed = $false

function Write-Step([string]$Message) { Write-Host "==> $Message" -ForegroundColor Cyan }
function Write-Caution([string]$Message) { Write-Host "warning: $Message" -ForegroundColor Yellow }
function Test-Command([string]$Name) { [bool](Get-Command $Name -ErrorAction SilentlyContinue) }

# Runs a program and returns its exit code. Messages it writes to stderr are
# shown, never turned into PowerShell errors.
function Invoke-Native([string]$Exe, [string[]]$Arguments) {
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & $Exe @Arguments | Out-Host } finally { $ErrorActionPreference = $saved }
    return $LASTEXITCODE
}

function Update-SessionPath {
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user = [Environment]::GetEnvironmentVariable('Path', 'User')
    $env:Path = "$LocalBin;$machine;$user;$env:Path"
}

# Adds a folder to the user PATH. Reads and writes the raw registry value so
# entries such as %USERPROFILE%\... keep working.
function Add-UserPath([string]$Folder) {
    $key = Get-Item -LiteralPath 'HKCU:\Environment'
    $raw = [string]$key.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
    $entries = @($raw -split ';' | Where-Object { $_ })
    $expanded = @($entries | ForEach-Object { [Environment]::ExpandEnvironmentVariables($_).TrimEnd('\') })
    if ($expanded -contains $Folder.TrimEnd('\')) { return }
    $kind = if ($raw -and $key.GetValueKind('Path') -eq 'String') { 'String' } else { 'ExpandString' }
    New-ItemProperty -Path 'HKCU:\Environment' -Name 'Path' -PropertyType $kind -Value ((@($entries) + $Folder) -join ';') -Force | Out-Null
    # Tell running programs that the environment changed.
    [Environment]::SetEnvironmentVariable('CLAUDE_DOTFILES_REFRESH', '1', 'User')
    [Environment]::SetEnvironmentVariable('CLAUDE_DOTFILES_REFRESH', $null, 'User')
    Write-Step "Added $Folder to your PATH"
}

function Install-WingetPackage([string]$Id, [string]$Command) {
    if (Test-Command $Command) { return }
    if (-not (Test-Command 'winget')) { throw "$Command is missing and winget is not available. Install $Id yourself, then run this again." }
    Write-Step "Installing $Id"
    Invoke-Native 'winget' @('install', '--id', $Id, '-e', '--source', 'winget', '--accept-package-agreements', '--accept-source-agreements') | Out-Null
    Update-SessionPath
    if (-not (Test-Command $Command)) { throw "$Id was installed but '$Command' is not on PATH yet. Open a new terminal and run this again." }
}

function Get-ExistingItem([string]$Path) {
    Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
}

# Reads a property that may be absent.
function Get-Prop($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($property) { return $property.Value }
    return $null
}

function Test-LinkedTo([string]$Path, [string]$Target) {
    $item = Get-ExistingItem $Path
    if (-not $item -or -not $item.LinkType) { return $false }
    $current = [string](@($item.Target)[0]) -replace '^\\\\\?\\', ''
    return ([IO.Path]::GetFullPath($current).TrimEnd('\') -ieq [IO.Path]::GetFullPath($Target).TrimEnd('\'))
}

function Test-SameFile([string]$A, [string]$B) {
    $itemA = Get-ExistingItem $A
    $itemB = Get-ExistingItem $B
    if (-not $itemA -or -not $itemB -or $itemA.PSIsContainer -or $itemB.PSIsContainer) { return $false }
    return ((Get-FileHash -LiteralPath $A).Hash -eq (Get-FileHash -LiteralPath $B).Hash)
}

# Moves an existing file or folder to <path>.backup-<time> and returns the new path.
function Backup-Existing([string]$Path) {
    if (-not (Get-ExistingItem $Path)) { return $null }
    $backup = "$Path.backup-$Stamp"
    Move-Item -LiteralPath $Path -Destination $backup
    Write-Step "Backed up $Path to $backup"
    return $backup
}

function Test-CanSymlink {
    $probe = Join-Path ([IO.Path]::GetTempPath()) ('claude-dotfiles-' + [Guid]::NewGuid().ToString('N'))
    try {
        [IO.File]::WriteAllText("$probe.txt", '')
        New-Item -ItemType SymbolicLink -Path $probe -Target "$probe.txt" | Out-Null
        return $true
    } catch {
        return $false
    } finally {
        Remove-Item -LiteralPath $probe, "$probe.txt" -Force -ErrorAction SilentlyContinue
    }
}

# Git Bash runs sync.sh. Never pick C:\Windows\System32\bash.exe, which is WSL.
function Find-GitBash {
    $roots = @()
    $gitCmd = Get-Command git -ErrorAction SilentlyContinue
    if ($gitCmd) { $roots += Split-Path $gitCmd.Source }
    try {
        $saved = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        $execPath = (& git --exec-path) 2>$null
    } catch { $execPath = $null } finally { $ErrorActionPreference = $saved }
    if ($execPath) { $roots += [IO.Path]::GetFullPath(($execPath -replace '/', '\')) }
    foreach ($root in $roots) {
        $dir = $root
        while ($dir) {
            $candidate = Join-Path $dir 'bin\bash.exe'
            if (Test-Path -LiteralPath $candidate) { return $candidate }
            $dir = Split-Path $dir
        }
    }
    foreach ($base in @($env:ProgramFiles, ${env:ProgramFiles(x86)}, (Join-Path $env:LOCALAPPDATA 'Programs'))) {
        if (-not $base) { continue }
        $candidate = Join-Path $base 'Git\bin\bash.exe'
        if (Test-Path -LiteralPath $candidate) { return $candidate }
    }
    return $null
}

function Invoke-Claude {
    return ((Invoke-Native 'claude' $args) -eq 0)
}

# Runs a claude command that prints JSON and outputs the parsed items one by one.
function Get-ClaudeJson {
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $text = (& claude @args) | Out-String } catch { $text = '' } finally { $ErrorActionPreference = $saved }
    if (-not $text -or -not $text.Trim()) { return }
    try { $parsed = $text | ConvertFrom-Json } catch { return }
    foreach ($item in $parsed) { $item }
}

# 1. Git, Claude Code and Node.js
Update-SessionPath
Install-WingetPackage 'Git.Git' 'git'

if (Test-Command 'claude') {
    Write-Step "Claude Code already installed ($(& claude --version))"
} else {
    Write-Step 'Installing Claude Code'
    # A separate process, so settings the installer makes (such as strict mode)
    # do not leak into this script.
    $powershellExe = (Get-Process -Id $PID).Path
    $code = Invoke-Native $powershellExe @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', 'irm https://claude.ai/install.ps1 | iex')
    Update-SessionPath
    if (-not (Test-Command 'claude')) { throw "Installing Claude Code failed (exit code $code), or 'claude' is not on PATH yet. Open a new terminal and run this again." }
}

Add-UserPath $LocalBin

try { Install-WingetPackage 'OpenJS.NodeJS.LTS' 'node' }
catch { Write-Caution "Node.js is not installed ($($_.Exception.Message)). Some plugins need it: https://nodejs.org" }

# 2. This repo (an existing clone is updated by claude-sync in step 4)
$freshClone = $false
if (-not (Test-Path -LiteralPath (Join-Path $DotfilesDir '.git'))) {
    Write-Step "Cloning $RepoUrl into $DotfilesDir"
    if ((Invoke-Native 'git' @('clone', $RepoUrl, $DotfilesDir)) -ne 0) { throw 'git clone failed.' }
    $freshClone = $true
}

# 3. Link repo files into ~/.claude (anything else already there is moved to *.backup-<time>)
New-Item -ItemType Directory -Force -Path $ClaudeDir, $BaseDir | Out-Null
$canSymlink = Test-CanSymlink

foreach ($name in $Files) {
    $source = Join-Path $Src $name
    $dest = Join-Path $ClaudeDir $name
    $base = Join-Path $BaseDir $name
    if (-not (Test-Path -LiteralPath $source)) { continue }
    if (Test-LinkedTo $dest $source) { continue }
    $existing = Get-ExistingItem $dest
    if ($existing -and -not $existing.LinkType -and -not $existing.PSIsContainer) {
        if (Test-SameFile $dest $source) {
            if (-not $canSymlink) {
                Copy-Item -LiteralPath $source -Destination $base -Force   # a good copy: keep it
                continue
            }
            Remove-Item -LiteralPath $dest -Force
        } elseif (Test-Path -LiteralPath $base) {
            continue   # a copy claude-sync manages; step 4 merges it with the repo
        } else {
            Backup-Existing $dest | Out-Null
        }
    } elseif ($existing) {
        Backup-Existing $dest | Out-Null
    }
    $linked = $false
    if ($canSymlink) {
        try { New-Item -ItemType SymbolicLink -Path $dest -Target $source | Out-Null; $linked = $true } catch { }
    }
    if ($linked) {
        Write-Step "Linked $dest -> $source"
    } else {
        Copy-Item -LiteralPath $source -Destination $dest
        Copy-Item -LiteralPath $source -Destination $base -Force
        Write-Step "Copied $source to $dest (Windows does not allow symlinks here; claude-sync keeps it updated)"
    }
}

foreach ($name in $Dirs) {
    $source = Join-Path $Src $name
    $dest = Join-Path $ClaudeDir $name
    if (-not (Test-Path -LiteralPath $source)) { continue }
    if (Test-LinkedTo $dest $source) { continue }
    $backup = $null
    $existing = Get-ExistingItem $dest
    if ($existing) {
        if ($existing.PSIsContainer -and -not $existing.LinkType) {
            # Keep what only this PC has: copy entries the repo lacks into the repo.
            foreach ($child in @(Get-ChildItem -LiteralPath $dest -Force)) {
                $target = Join-Path $source $child.Name
                if (Test-Path -LiteralPath $target) { continue }
                Copy-Item -LiteralPath $child.FullName -Destination $target -Recurse
                # A skill installed with git clone: keep its files, not its own repo
                # (the original stays in the backup).
                $nestedGit = Join-Path $target '.git'
                if (Test-Path -LiteralPath $nestedGit) { Remove-Item -LiteralPath $nestedGit -Recurse -Force }
                Write-Step "Copied $($child.FullName) into the repo"
            }
        }
        try { $backup = Backup-Existing $dest }
        catch { Write-Caution "Could not move $dest aside ($($_.Exception.Message)). Close Claude Code and run this again."; $script:Failed = $true; continue }
    }
    try {
        New-Item -ItemType Junction -Path $dest -Target $source | Out-Null
    } catch {
        try { New-Item -ItemType SymbolicLink -Path $dest -Target $source | Out-Null }
        catch {
            if ($backup) { Move-Item -LiteralPath $backup -Destination $dest }
            Write-Caution "Could not link $dest to $source ($($_.Exception.Message)). It is left as it was and claude-sync will not sync it."
            $script:Failed = $true
            continue
        }
    }
    Write-Step "Linked $dest -> $source"
}

# 4. Merge config changes made on this PC with the repo (commits locally, does not push)
$bashExe = Find-GitBash
$syncScript = Join-Path $DotfilesDir 'sync.sh'
if ($bashExe) {
    Write-Step 'Merging this PC''s config with the repo'
    $savedConfigDir = $env:CLAUDE_CONFIG_DIR
    $env:CLAUDE_CONFIG_DIR = $ClaudeDir   # the folder linked above, whatever HOME says
    try { $code = Invoke-Native $bashExe @($syncScript, '--no-push') } finally { $env:CLAUDE_CONFIG_DIR = $savedConfigDir }
    if ($code -ne 0) {
        Write-Caution 'claude-sync stopped (see the message above). Plugins are installed from the repo as it is on this PC.'
        $script:Failed = $true
    }
} elseif (-not $freshClone) {
    Write-Caution 'Git Bash was not found, so config changes made on this PC are not merged. Pulling the repo instead.'
    if ((Invoke-Native 'git' @('-C', $DotfilesDir, 'pull', '--ff-only')) -ne 0) { Write-Caution 'git pull failed; using the copy already on disk.' }
}

# 5. Marketplaces and plugins listed in settings.json
$settings = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $Src 'settings.json') | ConvertFrom-Json
$knownMarketplaces = @(Get-ClaudeJson plugin marketplace list --json | ForEach-Object { Get-Prop $_ 'name' })

$marketplaces = Get-Prop $settings 'extraKnownMarketplaces'
if ($marketplaces) {
    foreach ($entry in $marketplaces.PSObject.Properties) {
        $name = $entry.Name
        $source = Get-Prop $entry.Value 'source'
        $type = Get-Prop $source 'source'
        $location = @((Get-Prop $source 'repo'), (Get-Prop $source 'url'), (Get-Prop $source 'path')) | Where-Object { $_ } | Select-Object -First 1
        if ($type -in @('directory', 'file')) { Write-Caution "Marketplace '$name' points to a folder on another PC ($location); skipping it."; continue }
        if ($type -notin @('github', 'git', 'url') -or -not $location) { Write-Caution "Marketplace '$name' has a source this script does not know ($type); skipping it."; continue }
        if ($knownMarketplaces -contains $name) { continue }
        Write-Step "Adding marketplace $name ($location)"
        if (-not (Invoke-Claude plugin marketplace add $location)) { Write-Caution "Could not add marketplace $name." }
    }
}

Write-Step 'Updating marketplaces'
if (-not (Invoke-Claude plugin marketplace update)) { Write-Caution 'Marketplace update failed.' }

$installedPlugins = @(Get-ClaudeJson plugin list --json | Where-Object { (Get-Prop $_ 'scope') -eq 'user' } | ForEach-Object { Get-Prop $_ 'id' })
$enabledPlugins = Get-Prop $settings 'enabledPlugins'
if ($enabledPlugins) {
    foreach ($entry in $enabledPlugins.PSObject.Properties) {
        if ($entry.Value -ne $true) { continue }
        $id = $entry.Name
        if ($installedPlugins -contains $id) { Write-Step "Plugin $id is already installed"; continue }
        Write-Step "Installing plugin $id"
        if (-not (Invoke-Claude plugin install $id --scope user)) { Write-Caution "Could not install $id."; $script:Failed = $true }
    }
}

# 6. claude-sync command for PowerShell, cmd and Git Bash
if ($bashExe) {
    New-Item -ItemType Directory -Force -Path $LocalBin | Out-Null
    [IO.File]::WriteAllText((Join-Path $LocalBin 'claude-sync.cmd'), "@`"$bashExe`" `"$syncScript`" %*`r`n")
    [IO.File]::WriteAllText((Join-Path $LocalBin 'claude-sync'), "#!/usr/bin/env bash`nexec bash `"`$(cygpath -u '$syncScript')`" `"`$@`"`n")
    Write-Step "Added the claude-sync command to $LocalBin"
} else {
    Write-Caution 'Git Bash was not found, so claude-sync was not set up. Run sync.sh from Git Bash instead.'
}

Write-Host ''
Write-Step "Done. Open a new terminal, then run 'claude' (sign in if this PC is new)."
Write-Step 'After you install a new plugin or skill, run: claude-sync'
if ($script:Failed) { Write-Caution 'Some steps did not finish (see the warnings above); run this script again to retry.'; exit 1 }
