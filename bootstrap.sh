#!/usr/bin/env bash
# Restore Claude Code settings, skills, agents, commands and plugins from this repo
# on Linux or macOS. Safe to run again: it pulls the repo, keeps existing links
# and installs only the plugins that are missing.
set -euo pipefail

REPO_URL="${CLAUDE_DOTFILES_REPO:-https://github.com/WANMUSTAQIM02/claude-dotfiles.git}"
DOTFILES_DIR="${DOTFILES_DIR:-$HOME/claude-dotfiles}"
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
SRC="$DOTFILES_DIR/claude"
ITEMS=(settings.json CLAUDE.md skills agents commands hud)
STAMP="$(date +%Y%m%d-%H%M%S)"

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) die "On Windows, run bootstrap.ps1 in PowerShell instead." ;;
esac
command -v git >/dev/null 2>&1 || die "git is required (macOS: xcode-select --install, Debian/Ubuntu: sudo apt install git)."

# 1. Claude Code
export PATH="$HOME/.local/bin:$PATH"
if command -v claude >/dev/null 2>&1; then
  log "Claude Code already installed ($(claude --version 2>/dev/null </dev/null | head -n 1))"
else
  log "Installing Claude Code"
  curl -fsSL https://claude.ai/install.sh | bash
  hash -r
  command -v claude >/dev/null 2>&1 || die "Claude Code was installed but 'claude' is not on PATH."
fi

# 2. This repo
if [ -d "$DOTFILES_DIR/.git" ]; then
  log "Updating $DOTFILES_DIR"
  git -C "$DOTFILES_DIR" pull --ff-only || warn "git pull failed; using the copy already on disk."
else
  log "Cloning $REPO_URL into $DOTFILES_DIR"
  git clone "$REPO_URL" "$DOTFILES_DIR"
fi

# 3. Link repo files into ~/.claude (existing files are moved to *.backup-<time>)
mkdir -p "$CLAUDE_DIR"
for item in "${ITEMS[@]}"; do
  src="$SRC/$item"
  dst="$CLAUDE_DIR/$item"
  [ -e "$src" ] || continue
  if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
    continue
  fi
  if [ -f "$dst" ] && [ ! -L "$dst" ] && cmp -s "$dst" "$src"; then
    rm -f "$dst"    # same content as the repo: nothing to back up
  elif [ -e "$dst" ] || [ -L "$dst" ]; then
    mv "$dst" "$dst.backup-$STAMP"
    log "Backed up $dst to $dst.backup-$STAMP"
  fi
  ln -s "$src" "$dst"
  log "Linked $dst -> $src"
done

# 4. Node.js (oh-my-claudecode and chrome-devtools-mcp need it)
if ! command -v node >/dev/null 2>&1; then
  if command -v brew >/dev/null 2>&1; then
    log "Installing Node.js"
    brew install node
  else
    warn "Node.js is not installed. Some plugins need it: https://nodejs.org"
  fi
fi

# 5. Marketplaces and plugins listed in settings.json
SETTINGS="$SRC/settings.json"
if command -v jq >/dev/null 2>&1; then
  JSON_TOOL=jq
elif command -v node >/dev/null 2>&1; then
  JSON_TOOL=node
elif python3 -c 'import json' >/dev/null 2>&1; then
  JSON_TOOL=python3
else
  die "Need jq, node or python3 to read settings.json."
fi

# Prints enabled plugin ids (mode "plugins"), or "name<TAB>type<TAB>location"
# for each marketplace (mode "marketplaces").
read_settings() {
  case "$JSON_TOOL" in
    jq)
      if [ "$1" = plugins ]; then
        jq -r '(.enabledPlugins // {}) | to_entries[] | select(.value == true) | .key' "$SETTINGS"
      else
        jq -r '(.extraKnownMarketplaces // {}) | to_entries[]
          | [.key, (.value.source.source // ""), (.value.source.repo // .value.source.url // .value.source.path // "")]
          | @tsv' "$SETTINGS"
      fi ;;
    node)
      node -e '
        const s = JSON.parse(require("fs").readFileSync(process.argv[2], "utf8"));
        if (process.argv[1] === "plugins") {
          for (const [k, v] of Object.entries(s.enabledPlugins || {})) if (v === true) console.log(k);
        } else {
          for (const [k, v] of Object.entries(s.extraKnownMarketplaces || {})) {
            const x = (v && v.source) || {};
            console.log([k, x.source || "", x.repo || x.url || x.path || ""].join("\t"));
          }
        }' "$1" "$SETTINGS" ;;
    python3)
      python3 - "$1" "$SETTINGS" <<'PY'
import json, sys
mode, path = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as f:
    s = json.load(f)
if mode == "plugins":
    for k, v in (s.get("enabledPlugins") or {}).items():
        if v is True:
            print(k)
else:
    for k, v in (s.get("extraKnownMarketplaces") or {}).items():
        x = (v or {}).get("source") or {}
        print("\t".join([k, x.get("source", ""), x.get("repo") or x.get("url") or x.get("path") or ""]))
PY
      ;;
  esac | tr -d '\r'
}

known_marketplaces="$(claude plugin marketplace list --json 2>/dev/null </dev/null || true)"
while IFS=$'\t' read -r name type location; do
  [ -n "$name" ] || continue
  case "$type" in
    github|git|url) ;;
    directory|file) warn "Marketplace '$name' points to a folder on another PC ($location); skipping it."; continue ;;
    *) warn "Marketplace '$name' has a source type this script does not know ($type); skipping it."; continue ;;
  esac
  if printf '%s' "$known_marketplaces" | grep -qF "\"name\": \"$name\""; then
    continue
  fi
  log "Adding marketplace $name ($location)"
  claude plugin marketplace add "$location" </dev/null || warn "Could not add marketplace $name."
done < <(read_settings marketplaces)

log "Updating marketplaces"
claude plugin marketplace update </dev/null || warn "Marketplace update failed."

failed=0
installed_plugins="$(claude plugin list --json 2>/dev/null </dev/null || true)"
while IFS= read -r id; do
  [ -n "$id" ] || continue
  if printf '%s' "$installed_plugins" | grep -qF "\"id\": \"$id\""; then
    log "Plugin $id is already installed"
    continue
  fi
  log "Installing plugin $id"
  claude plugin install "$id" --scope user </dev/null || { warn "Could not install $id."; failed=1; }
done < <(read_settings plugins)

# 6. claude-sync alias (commits and pushes config changes)
alias_line="alias claude-sync='bash \"$DOTFILES_DIR/sync.sh\"'"
shell_name="$(basename "${SHELL:-}")"
for rc in "$HOME/.bashrc" "$HOME/.zshrc"; do
  rc_shell="${rc##*/.}"; rc_shell="${rc_shell%rc}"
  [ -f "$rc" ] || [ "$shell_name" = "$rc_shell" ] || continue
  grep -qF 'alias claude-sync=' "$rc" 2>/dev/null && continue
  printf '\n# claude-dotfiles: commit and push Claude Code config changes\n%s\n' "$alias_line" >> "$rc"
  log "Added the claude-sync alias to $rc"
done

echo
log "Done. Open a new terminal, then run 'claude' (sign in if this PC is new)."
log "After you install a new plugin or skill, run: claude-sync"
if [ "$failed" -ne 0 ]; then
  warn "Some plugins failed to install; run this script again to retry."
  exit 1
fi
