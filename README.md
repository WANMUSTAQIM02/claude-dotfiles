# claude-dotfiles

My Claude Code setup: `settings.json` (plugins and marketplaces included), `CLAUDE.md`, skills, agents, commands and the oh-my-claudecode HUD. The files live in `claude/` and are linked into `~/.claude`.

## Set up a new PC

Linux / macOS:

```bash
{ git -C ~/claude-dotfiles pull --ff-only 2>/dev/null || git clone https://github.com/WANMUSTAQIM02/claude-dotfiles.git ~/claude-dotfiles; } && bash ~/claude-dotfiles/bootstrap.sh
```

Windows (PowerShell):

```powershell
if (!(Get-Command git -ea 0)) { winget install -e --id Git.Git --source winget; $env:Path += ";$env:ProgramFiles\Git\cmd" }; if (Test-Path "$HOME\claude-dotfiles\.git") { git -C "$HOME\claude-dotfiles" pull --ff-only } else { git clone https://github.com/WANMUSTAQIM02/claude-dotfiles.git "$HOME\claude-dotfiles" }; powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\claude-dotfiles\bootstrap.ps1"
```

The repo is private, so git asks you to sign in to GitHub the first time. The command can be run again at any time: it pulls the latest config and installs plugins that are missing.

## Save changes

After installing a plugin, adding a skill or changing settings, run:

```
claude-sync
```

It commits and pushes the changes, and stops if anything looks like a token or API key. On Windows, `settings.json` and `CLAUDE.md` are copies unless symlinks are allowed (Developer Mode), so always use `claude-sync` rather than committing by hand.

Not stored here: `.credentials.json`, history, sessions, caches, the `plugins/` folder (rebuilt from `enabledPlugins`), and skills that claude.ai syncs itself (`skills/synced`).
