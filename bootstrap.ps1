# Restore Claude Code settings, skills, agents, commands and plugins from this repo
# on Windows. Safe to run again: it pulls the repo, keeps existing links and
# installs only the plugins that are missing.
# Folders are linked with junctions. Files are symlinked when Windows allows it
# (Developer Mode or admin) and copied otherwise; claude-sync copies them back.
$ErrorActionPreference = 'Stop'

$RepoUrl     = if ($env:CLAUDE_DOTFILES_REPO) { $env:CLAUDE_DOTFILES_REPO } else { 'https://github.com/WANMUSTAQIM02/claude-dotfiles.git' }
$DotfilesDir = if ($env:DOTFILES_DIR) { $env:DOTFILES_DIR } else { Join-Path $HOME 'claude-dotfiles' }
$ClaudeDir   = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
$Src      = Join-Path $DotfilesDir 'claude'
$Files    = @('settings.json', 'CLAUDE.md')
$Dirs     = @('skills', 'agents', 'commands', 'hud')
$Stamp    = Get-Date -Format 'yyyyMMdd-HHmmss'
$LocalBin = Join-Path $HOME '.local\bin'
$script:Failed = $false

function Write-Step([string]$Message) { Write-Host "==> $Message" -ForegroundColor Cyan }
function Write-Caution([string]$Message) { Write-Host "warning: $Message" -ForegroundColor Yellow }
function Test-Command([string]$Name) { [bool](Get-Command $Name -ErrorAction SilentlyContinue) }

function Update-SessionPath {
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user = [Environment]::GetEnvironmentVariable('Path', 'User')
    $env:Path = "$LocalBin;$machine;$user;$env:Path"
}

function Install-WingetPackage([string]$Id, [string]$Command) {
    if (Test-Command $Command) { return }
    if (-not (Test-Command 'winget')) { throw "$Command is missing and winget is not available. Install $Id yourself, then run this again." }
    Write-Step "Installing $Id"
    winget install --id $Id -e --source winget --accept-package-agreements --accept-source-agreements
    Update-SessionPath
    if (-not (Test-Command $Command)) { throw "$Id was installed but '$Command' is not on PATH yet. Open a new terminal and run this again." }
}

function Get-ExistingItem([string]$Path) {
    Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
}

function Test-LinkedTo([string]$Path, [string]$Target) {
    $item = Get-ExistingItem $Path
    if (-not $item -or -not $item.LinkType) { return $false }
    $current = [string](@($item.Target)[0]) -replace '^\\\\\?\\', ''
    return ([IO.Path]::GetFullPath($current).TrimEnd('\') -ieq [IO.Path]::GetFullPath($Target).TrimEnd('\'))
}

function Backup-Existing([string]$Path) {
    if (-not (Get-ExistingItem $Path)) { return }
    $backup = "$Path.backup-$Stamp"
    Move-Item -LiteralPath $Path -Destination $backup
    Write-Step "Backed up $Path to $backup"
}

function Invoke-Claude {
    & claude @args | Out-Host
    return ($LASTEXITCODE -eq 0)
}

function ConvertFrom-ClaudeJson([string[]]$Arguments) {
    try {
        $text = (& claude @Arguments) | Out-String
        if ($text.Trim()) { return @($text | ConvertFrom-Json) }
    } catch { }
    return @()
}

# 1. Git, Claude Code and Node.js
Update-SessionPath
Install-WingetPackage 'Git.Git' 'git'

if (Test-Command 'claude') {
    Write-Step "Claude Code already installed ($(& claude --version))"
} else {
    Write-Step 'Installing Claude Code'
    Invoke-RestMethod 'https://claude.ai/install.ps1' | Invoke-Expression
    Update-SessionPath
    if (-not (Test-Command 'claude')) { throw "Claude Code was installed but 'claude' is not on PATH." }
}

$userPath = [string][Environment]::GetEnvironmentVariable('Path', 'User')
if (-not (($userPath -split ';') -contains $LocalBin)) {
    [Environment]::SetEnvironmentVariable('Path', ($userPath.TrimEnd(';') + ";$LocalBin"), 'User')
    Write-Step "Added $LocalBin to your PATH"
}

try { Install-WingetPackage 'OpenJS.NodeJS.LTS' 'node' }
catch { Write-Caution "Node.js is not installed ($($_.Exception.Message)). Some plugins need it: https://nodejs.org" }

# 2. This repo
if (Test-Path -LiteralPath (Join-Path $DotfilesDir '.git')) {
    Write-Step "Updating $DotfilesDir"
    git -C $DotfilesDir pull --ff-only
    if ($LASTEXITCODE -ne 0) { Write-Caution 'git pull failed; using the copy already on disk.' }
} else {
    Write-Step "Cloning $RepoUrl into $DotfilesDir"
    git clone $RepoUrl $DotfilesDir
    if ($LASTEXITCODE -ne 0) { throw 'git clone failed.' }
}

# 3. Link repo files into ~/.claude (existing ones are moved to *.backup-<time>)
New-Item -ItemType Directory -Force -Path $ClaudeDir | Out-Null

foreach ($name in $Files) {
    $source = Join-Path $Src $name
    $dest = Join-Path $ClaudeDir $name
    if (-not (Test-Path -LiteralPath $source)) { continue }
    if (Test-LinkedTo $dest $source) { continue }
    $existing = Get-ExistingItem $dest
    if ($existing -and -not $existing.LinkType -and -not $existing.PSIsContainer -and
        (Get-FileHash -LiteralPath $dest).Hash -eq (Get-FileHash -LiteralPath $source).Hash) {
        Remove-Item -LiteralPath $dest -Force    # same content as the repo: nothing to back up
    } else {
        Backup-Existing $dest
    }
    try {
        New-Item -ItemType SymbolicLink -Path $dest -Target $source | Out-Null
        Write-Step "Linked $dest -> $source"
    } catch {
        Copy-Item -LiteralPath $source -Destination $dest
        Write-Step "Copied $source to $dest (Windows did not allow a symlink)"
    }
}

foreach ($name in $Dirs) {
    $source = Join-Path $Src $name
    $dest = Join-Path $ClaudeDir $name
    if (-not (Test-Path -LiteralPath $source)) { continue }
    if (Test-LinkedTo $dest $source) { continue }
    Backup-Existing $dest
    try {
        New-Item -ItemType Junction -Path $dest -Target $source | Out-Null
        Write-Step "Linked $dest -> $source"
    } catch {
        try {
            New-Item -ItemType SymbolicLink -Path $dest -Target $source | Out-Null
            Write-Step "Linked $dest -> $source"
        } catch {
            Copy-Item -LiteralPath $source -Destination $dest -Recurse
            Write-Step "Copied $source to $dest (Windows did not allow a link)"
        }
    }
}

# 4. Marketplaces and plugins listed in settings.json
$settings = Get-Content -Raw -LiteralPath (Join-Path $Src 'settings.json') | ConvertFrom-Json
$knownMarketplaces = @(ConvertFrom-ClaudeJson @('plugin', 'marketplace', 'list', '--json') | ForEach-Object { $_.name })

if ($settings.extraKnownMarketplaces) {
    foreach ($entry in $settings.extraKnownMarketplaces.PSObject.Properties) {
        $name = $entry.Name
        $source = $entry.Value.source
        $location = if ($source.repo) { $source.repo } elseif ($source.url) { $source.url } else { $source.path }
        if ($source.source -in @('directory', 'file')) { Write-Caution "Marketplace '$name' points to a folder on another PC ($location); skipping it."; continue }
        if ($source.source -notin @('github', 'git', 'url')) { Write-Caution "Marketplace '$name' has a source type this script does not know ($($source.source)); skipping it."; continue }
        if ($knownMarketplaces -contains $name) { continue }
        Write-Step "Adding marketplace $name ($location)"
        if (-not (Invoke-Claude plugin marketplace add $location)) { Write-Caution "Could not add marketplace $name." }
    }
}

Write-Step 'Updating marketplaces'
if (-not (Invoke-Claude plugin marketplace update)) { Write-Caution 'Marketplace update failed.' }

$installedPlugins = @(ConvertFrom-ClaudeJson @('plugin', 'list', '--json') | ForEach-Object { $_.id })
if ($settings.enabledPlugins) {
    foreach ($entry in $settings.enabledPlugins.PSObject.Properties) {
        if ($entry.Value -ne $true) { continue }
        $id = $entry.Name
        if ($installedPlugins -contains $id) { Write-Step "Plugin $id is already installed"; continue }
        Write-Step "Installing plugin $id"
        if (-not (Invoke-Claude plugin install $id --scope user)) { Write-Caution "Could not install $id."; $script:Failed = $true }
    }
}

# 5. claude-sync command for PowerShell, cmd and Git Bash
$syncScript = Join-Path $DotfilesDir 'sync.sh'
$gitExe = (Get-Command git).Source
$bashExe = Join-Path (Split-Path (Split-Path $gitExe)) 'bin\bash.exe'
if (Test-Path -LiteralPath $bashExe) {
    New-Item -ItemType Directory -Force -Path $LocalBin | Out-Null
    [IO.File]::WriteAllText((Join-Path $LocalBin 'claude-sync.cmd'), "@`"$bashExe`" `"$syncScript`" %*`r`n")
    [IO.File]::WriteAllText((Join-Path $LocalBin 'claude-sync'), "#!/usr/bin/env bash`nexec bash `"`$(cygpath -u '$syncScript')`" `"`$@`"`n")
    Write-Step "Added the claude-sync command to $LocalBin"
} else {
    Write-Caution "Git Bash was not found next to $gitExe, so claude-sync was not set up. Run sync.sh from Git Bash instead."
}

Write-Host ''
Write-Step "Done. Open a new terminal, then run 'claude' (sign in if this PC is new)."
Write-Step 'After you install a new plugin or skill, run: claude-sync'
if ($script:Failed) { Write-Caution 'Some plugins failed to install; run this script again to retry.'; exit 1 }
