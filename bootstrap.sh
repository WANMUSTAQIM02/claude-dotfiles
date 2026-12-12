#!/usr/bin/env bash
# Restore Claude Code settings, skills, agents, commands and plugins from this repo
# on Linux or macOS. Safe to run again: it merges config changes made on this PC
# with the repo, keeps existing links and installs only the plugins that are missing.
set -euo pipefail

REPO_URL="${CLAUDE_DOTFILES_REPO:-https://github.com/WANMUSTAQIM02/claude-dotfiles.git}"
DOTFILES_DIR="${DOTFILES_DIR:-$HOME/claude-dotfiles}"
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
ITEMS=(settings.json CLAUDE.md skills agents commands hud)
STAMP="$(date +%Y%m%d-%H%M%S)"

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) die "On Windows, run bootstrap.ps1 in PowerShell instead." ;;
esac
# On macOS /usr/bin/git exists even without the developer tools, so run it.
git --version >/dev/null 2>&1 || die "git is required (macOS: xcode-select --install, Debian/Ubuntu: sudo apt install git)."

# 1. Claude Code
export PATH="$HOME/.local/bin:$PATH"
if command -v claude >/dev/null 2>&1; then
  log "Claude Code already installed ($(claude --version 2>/dev/null </dev/null | head -n 1))"
else
  command -v curl >/dev/null 2>&1 || die "curl is required to install Claude Code (Debian/Ubuntu: sudo apt install curl)."
  log "Installing Claude Code"
  curl -fsSL https://claude.ai/install.sh | bash
  hash -r
  command -v claude >/dev/null 2>&1 || die "Claude Code was installed but 'claude' is not on PATH."
fi

# 2. This repo (an existing clone is updated by claude-sync in step 4)
if [ ! -d "$DOTFILES_DIR/.git" ]; then
  log "Cloning $REPO_URL into $DOTFILES_DIR"
  git clone "$REPO_URL" "$DOTFILES_DIR"
fi
DOTFILES_DIR="$(cd "$DOTFILES_DIR" && pwd)"   # links need an absolute path
SRC="$DOTFILES_DIR/claude"
mkdir -p "$CLAUDE_DIR"
CLAUDE_DIR="$(cd "$CLAUDE_DIR" && pwd)"
BASE_DIR="$CLAUDE_DIR/.claude-sync-base"      # what claude-sync last synced (see sync.sh)

# 3. Link repo files into ~/.claude (anything else already there is moved to *.backup-<time>)
backup() {
  mv "$1" "$1.backup-$STAMP"
  log "Backed up $1 to $1.backup-$STAMP"
}

mkdir -p "$CLAUDE_DIR"
for item in "${ITEMS[@]}"; do
  src="$SRC/$item"
  dst="$CLAUDE_DIR/$item"
  [ -e "$src" ] || continue
  [ "$dst" -ef "$src" ] && continue   # already linked
  if [ -f "$src" ] && [ -f "$dst" ] && [ ! -L "$dst" ]; then
    if cmp -s "$dst" "$src"; then
      rm -f "$dst"    # same content as the repo: nothing to back up
    elif [ -e "$BASE_DIR/$item" ]; then
      continue        # a program replaced the link with a copy; claude-sync merges it in step 4
    else
      backup "$dst"
    fi
  elif [ -d "$src" ] && [ -d "$dst" ] && [ ! -L "$dst" ]; then
    # Keep what only this PC has: copy entries the repo lacks into the repo.
    for child in "$dst"/* "$dst"/.[!.]* "$dst"/..?*; do
      [ -e "$child" ] || [ -L "$child" ] || continue
      name="${child##*/}"
      if [ ! -e "$src/$name" ] && [ ! -L "$src/$name" ]; then
        cp -R "$child" "$src/$name"
        # A skill installed with git clone: keep its files, not its own repo
        # (the original stays in the backup).
        rm -rf "$src/$name/.git"
        log "Copied $child into the repo"
      fi
    done
    backup "$dst"
  elif [ -e "$dst" ] || [ -L "$dst" ]; then
    backup "$dst"
  fi
  ln -s "$src" "$dst"
  log "Linked $dst -> $src"
done

# 4. Merge config changes made on this PC with the repo (commits locally, does not push)
failed=0
log "Merging this PC's config with the repo"
CLAUDE_CONFIG_DIR="$CLAUDE_DIR" bash "$DOTFILES_DIR/sync.sh" --no-push ||
  { warn "claude-sync stopped (see the message above). Plugins are installed from the repo as it is on this PC."; failed=1; }

# 5. Node.js (oh-my-claudecode and chrome-devtools-mcp need it)
if ! command -v node >/dev/null 2>&1; then
  if command -v brew >/dev/null 2>&1; then
    log "Installing Node.js"
    brew install node || warn "Could not install Node.js. Some plugins need it: https://nodejs.org"
  else
    warn "Node.js is not installed. Some plugins need it: https://nodejs.org"
  fi
fi

# 6. Marketplaces and plugins listed in settings.json
if command -v jq >/dev/null 2>&1; then
  JSON_TOOL=jq
elif command -v node >/dev/null 2>&1; then
  JSON_TOOL=node
elif python3 -c 'import json' >/dev/null 2>&1; then
  JSON_TOOL=python3
else
  die "Need jq, node or python3 to read settings.json."
fi

# json_query MODE FILE (FILE "-" reads stdin). Modes:
#   plugins                enabled plugin ids in settings.json
#   marketplaces           "name<US>type<US>location" per marketplace in settings.json
#   installed-marketplaces names from `claude plugin marketplace list --json`
#   installed-plugins      user-scope ids from `claude plugin list --json`
# <US> is the 0x1f unit separator, so an empty field is not merged away like a tab.
json_query() {
  case "$JSON_TOOL" in
    jq)
      local filter
      case "$1" in
        plugins)                filter='(.enabledPlugins // {}) | to_entries[] | select(.value == true) | .key' ;;
        marketplaces)           filter='(.extraKnownMarketplaces // {}) | to_entries[]
                                  | [.key, (.value.source.source // ""), (.value.source.repo // .value.source.url // .value.source.path // "")]
                                  | join("\u001f")' ;;
        installed-marketplaces) filter='.[]? | .name // empty' ;;
        installed-plugins)      filter='.[]? | select(.scope == "user") | .id // empty' ;;
      esac
      if [ "$2" = - ]; then jq -r "$filter"; else jq -r "$filter" "$2"; fi ;;
    node)
      node -e '
        const [mode, file] = process.argv.slice(1);
        const s = JSON.parse(require("fs").readFileSync(file === "-" ? 0 : file, "utf8"));
        const out = [];
        if (mode === "plugins") {
          for (const [k, v] of Object.entries(s.enabledPlugins || {})) if (v === true) out.push(k);
        } else if (mode === "marketplaces") {
          for (const [k, v] of Object.entries(s.extraKnownMarketplaces || {})) {
            const x = (v && v.source) || {};
            out.push([k, x.source || "", x.repo || x.url || x.path || ""].join("\x1f"));
          }
        } else if (mode === "installed-marketplaces") {
          for (const m of Array.isArray(s) ? s : []) if (m && m.name) out.push(m.name);
        } else if (mode === "installed-plugins") {
          for (const p of Array.isArray(s) ? s : []) if (p && p.scope === "user" && p.id) out.push(p.id);
        }
        if (out.length) console.log(out.join("\n"));' "$1" "$2" ;;
    python3)
      # The script is passed with -c because stdin may carry the JSON.
      python3 -c "$PY_JSON_QUERY" "$1" "$2" ;;
  esac | tr -d '\r'
}

PY_JSON_QUERY='
import json, sys
mode, path = sys.argv[1], sys.argv[2]
if path == "-":
    s = json.load(sys.stdin)
else:
    with open(path, encoding="utf-8") as f:
        s = json.load(f)
items = s if isinstance(s, list) else []
if mode == "plugins":
    for k, v in (s.get("enabledPlugins") or {}).items():
        if v is True:
            print(k)
elif mode == "marketplaces":
    for k, v in (s.get("extraKnownMarketplaces") or {}).items():
        x = (v or {}).get("source") or {}
        print("\x1f".join([k, x.get("source") or "", x.get("repo") or x.get("url") or x.get("path") or ""]))
elif mode == "installed-marketplaces":
    for m in items:
        if isinstance(m, dict) and m.get("name"):
            print(m["name"])
elif mode == "installed-plugins":
    for p in items:
        if isinstance(p, dict) and p.get("scope") == "user" and p.get("id"):
            print(p["id"])
'

SETTINGS="$SRC/settings.json"
known_marketplaces="$(claude plugin marketplace list --json 2>/dev/null </dev/null | json_query installed-marketplaces - 2>/dev/null || true)"
while IFS=$'\x1f' read -r name type location; do
  [ -n "$name" ] || continue
  case "$type" in
    github|git|url) [ -n "$location" ] || { warn "Marketplace '$name' has no repo or url; skipping it."; continue; } ;;
    directory|file) warn "Marketplace '$name' points to a folder on another PC ($location); skipping it."; continue ;;
    *) warn "Marketplace '$name' has a source type this script does not know (${type:-none}); skipping it."; continue ;;
  esac
  grep -qxF -- "$name" <<<"$known_marketplaces" && continue
  log "Adding marketplace $name ($location)"
  claude plugin marketplace add "$location" </dev/null || warn "Could not add marketplace $name."
done < <(json_query marketplaces "$SETTINGS")

log "Updating marketplaces"
claude plugin marketplace update </dev/null || warn "Marketplace update failed."

installed_plugins="$(claude plugin list --json 2>/dev/null </dev/null | json_query installed-plugins - 2>/dev/null || true)"
while IFS= read -r id; do
  [ -n "$id" ] || continue
  if grep -qxF -- "$id" <<<"$installed_plugins"; then
    log "Plugin $id is already installed"
    continue
  fi
  log "Installing plugin $id"
  claude plugin install "$id" --scope user </dev/null || { warn "Could not install $id."; failed=1; }
done < <(json_query plugins "$SETTINGS")

# 7. claude-sync alias (commits and pushes config changes)
alias_line="alias claude-sync='bash \"$DOTFILES_DIR/sync.sh\"'"
add_alias() {
  grep -qF 'alias claude-sync=' "$1" 2>/dev/null && return 0
  if printf '\n# claude-dotfiles: commit and push Claude Code config changes\n%s\n' "$alias_line" >> "$1" 2>/dev/null; then
    log "Added the claude-sync alias to $1"
  else
    warn "Could not write to $1. Add this line to it yourself: $alias_line"
  fi
}
shell_name="$(basename "${SHELL:-}")"
if [ -f "$HOME/.bashrc" ] || [ "$shell_name" = bash ]; then add_alias "$HOME/.bashrc"; fi
if [ -f "$HOME/.zshrc" ] || [ "$shell_name" = zsh ]; then add_alias "$HOME/.zshrc"; fi
# macOS Terminal starts bash as a login shell, which reads only the first of
# ~/.bash_profile, ~/.bash_login and ~/.profile that exists, and not ~/.bashrc.
if [ "$(uname -s)" = Darwin ] && [ "$shell_name" = bash ]; then
  login_rc=""
  for f in .bash_profile .bash_login .profile; do
    if [ -f "$HOME/$f" ]; then login_rc="$HOME/$f"; break; fi
  done
  if [ -z "$login_rc" ]; then
    login_rc="$HOME/.bash_profile"
    printf '[ -f ~/.bashrc ] && . ~/.bashrc\n' > "$login_rc" 2>/dev/null || warn "Could not create $login_rc."
  fi
  add_alias "$login_rc"
fi

echo
log "Done. Open a new terminal, then run 'claude' (sign in if this PC is new)."
log "After you install a new plugin or skill, run: claude-sync"
if [ "$failed" -ne 0 ]; then
  warn "Some steps did not finish (see the warnings above); run this script again to retry."
  exit 1
fi
