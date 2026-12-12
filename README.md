# claude-dotfiles

My Claude Code setup: `settings.json` (plugins and marketplaces included), `CLAUDE.md`, skills, agents, commands and the oh-my-claudecode HUD. The files live in `claude/` and are linked into `~/.claude`.

## Set up a new PC

Linux / macOS:

```bash
{ [ -d ~/claude-dotfiles/.git ] || git clone https://github.com/WANMUSTAQIM02/claude-dotfiles.git ~/claude-dotfiles; } && bash ~/claude-dotfiles/bootstrap.sh
```

Windows (PowerShell):

```powershell
if (!(Get-Command git -ea 0)) { winget install -e --id Git.Git --source winget; $env:Path += ";$env:ProgramFiles\Git\cmd" }; if (!(Test-Path "$HOME\claude-dotfiles\.git")) { git clone https://github.com/WANMUSTAQIM02/claude-dotfiles.git "$HOME\claude-dotfiles" }; powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\claude-dotfiles\bootstrap.ps1"
```

The repo is private, so git asks you to sign in to GitHub the first time. The command can be run again at any time: it merges config changes made on that PC with the repo, pulls the latest config and installs plugins that are missing. Anything it replaces in `~/.claude` is kept as `<name>.backup-<time>`.

## Save changes

After installing a plugin, adding a skill or changing settings, run:

```
claude-sync
```

It commits the changes, merges changes pushed from other PCs, and pushes. It stops without committing if a change looks like a token or API key (`--allow-secret` overrides) or would delete most of the files (`--allow-delete`).

Folders (`skills`, `agents`, `commands`, `hud`) are links to this repo. On Windows, `settings.json` and `CLAUDE.md` are copies unless Windows allows symlinks (Developer Mode or admin). `claude-sync` keeps the copies in step with the repo. If a file changed both on this PC and on another PC, it stops and asks you to pick: `claude-sync --keep-local` or `claude-sync --keep-repo`. The version you drop is kept as a `.backup` file.

Not stored here: `.credentials.json`, history, sessions, caches, the `plugins/` folder (rebuilt from `enabledPlugins`), and skills that claude.ai syncs itself (`skills/synced`).
