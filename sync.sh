#!/usr/bin/env bash
# Commit and push Claude Code config changes (settings, CLAUDE.md, skills,
# agents, commands, hud) to the claude-dotfiles repo. Run it as: claude-sync
set -euo pipefail

DOTFILES_DIR="${DOTFILES_DIR:-$HOME/claude-dotfiles}"
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
SRC="$DOTFILES_DIR/claude"
FILES=(settings.json CLAUDE.md)
DIRS=(skills agents commands hud)

# Values that look like tokens, keys or passwords. A match stops the sync.
SECRET_RE='(sk-ant-[A-Za-z0-9_-]{10,}|sk-[A-Za-z0-9]{20,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[abprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{30,}|-----BEGIN [A-Z ]*PRIVATE KEY-----|"[A-Za-z0-9_]*(TOKEN|SECRET|PASSWORD|PASSWD|API_?KEY|ACCESS_KEY|PRIVATE_KEY)[A-Za-z0-9_]*"[[:space:]]*:[[:space:]]*"[^"$]{8,}")'

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

[ -d "$DOTFILES_DIR/.git" ] || die "$DOTFILES_DIR is not a git repo. Run the bootstrap command first."
cd "$DOTFILES_DIR"

if ! git config user.email >/dev/null; then
  export GIT_AUTHOR_NAME=WANMUSTAQIM02 GIT_COMMITTER_NAME=WANMUSTAQIM02
  export GIT_AUTHOR_EMAIL=96516056+WANMUSTAQIM02@users.noreply.github.com
  export GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
fi

# True when $2 is a link (symlink or junction) to the repo folder $1.
is_linked_dir() {
  [ -L "$2" ] && return 0
  local probe=".link-probe-$$" result=1
  : > "$1/$probe"
  [ -e "$2/$probe" ] && result=0
  rm -f "$1/$probe"
  return $result
}

# 1. Bring in changes made on this PC. Linked items are already the repo files;
#    copied items (Windows without symlink rights) are copied back here.
for f in "${FILES[@]}"; do
  [ -f "$CLAUDE_DIR/$f" ] || continue
  cmp -s "$CLAUDE_DIR/$f" "$SRC/$f" 2>/dev/null || cp "$CLAUDE_DIR/$f" "$SRC/$f"
done

for d in "${DIRS[@]}"; do
  [ -d "$CLAUDE_DIR/$d" ] || continue
  mkdir -p "$SRC/$d"
  is_linked_dir "$SRC/$d" "$CLAUDE_DIR/$d" && continue
  # Files removed on this PC are removed from the repo too.
  git ls-files -z -- "claude/$d" | while IFS= read -r -d '' tracked; do
    rel="${tracked#claude/$d/}"
    [ "$rel" = .gitkeep ] || [ -e "$CLAUDE_DIR/$d/$rel" ] || git rm -q -- "$tracked"
  done
  mkdir -p "$SRC/$d"
  tar -C "$CLAUDE_DIR/$d" --exclude=./synced --exclude=./.trash -cf - . | tar -C "$SRC/$d" -xf -
done

# 2. Refuse to commit anything that looks like a secret.
git add -A
if git diff --cached -U0 | grep '^+' | grep -v '^+++' | grep -iqE "$SECRET_RE"; then
  echo "These changes look like they contain a secret:" >&2
  git diff --cached -U0 | grep '^+' | grep -v '^+++' | grep -iE "$SECRET_RE" | cut -c1-100 >&2
  git reset -q
  die "Nothing was committed. Remove the secret (keep it in an environment variable instead), then run claude-sync again."
fi

# 3. Commit, merge changes pushed from other PCs, push.
if git diff --cached --quiet; then
  log "No local changes to commit"
else
  git commit -q -m "sync from ${HOSTNAME:-$(hostname)} $(date '+%Y-%m-%d %H:%M')"
  log "Committed: $(git log -1 --format=%s)"
fi
git pull -q --rebase --autostash || die "Could not merge changes from GitHub. Fix the conflict in $DOTFILES_DIR, then run claude-sync again."
git push -q
log "Pushed to $(git remote get-url origin)"

# 4. Copied items do not update on their own: copy pulled changes back.
for f in "${FILES[@]}"; do
  [ -f "$SRC/$f" ] || continue
  cmp -s "$SRC/$f" "$CLAUDE_DIR/$f" 2>/dev/null || cp "$SRC/$f" "$CLAUDE_DIR/$f"
done
for d in "${DIRS[@]}"; do
  [ -d "$SRC/$d" ] && [ -d "$CLAUDE_DIR/$d" ] || continue
  is_linked_dir "$SRC/$d" "$CLAUDE_DIR/$d" && continue
  tar -C "$SRC/$d" --exclude=./.gitkeep -cf - . | tar -C "$CLAUDE_DIR/$d" -xf -
done

log "Done. To install plugins added on another PC, run the bootstrap command again."
