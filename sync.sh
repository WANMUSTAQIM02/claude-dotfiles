#!/usr/bin/env bash
# Commit and push Claude Code config changes (settings, CLAUDE.md, skills,
# agents, commands, hud) to the claude-dotfiles repo. Run it as: claude-sync
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: claude-sync [options]

Commits config changes made on this PC, merges changes pushed from other PCs,
and pushes the result to GitHub.

  --no-push        commit and merge, but do not push (bootstrap uses this)
  --keep-local     when a file changed both here and on another PC, keep this PC's version
  --keep-repo      when a file changed both here and on another PC, keep the repo's version
  --allow-secret   commit even though a change looks like a token or key
  --allow-delete   commit even though the change deletes most of the tracked files
EOF
}

push=1 prefer="" allow_secret=0 allow_delete=0
for arg in "$@"; do
  case "$arg" in
    --no-push)      push=0 ;;
    --keep-local)   prefer=local ;;
    --keep-repo)    prefer=repo ;;
    --allow-secret) allow_secret=1 ;;
    --allow-delete) allow_delete=1 ;;
    -h|--help)      usage; exit 0 ;;
    *)              usage >&2; exit 2 ;;
  esac
done

if [ -t 2 ]; then blue=$'\033[1;34m' yellow=$'\033[1;33m' red=$'\033[1;31m' off=$'\033[0m'; else blue="" yellow="" red="" off=""; fi
log()  { printf '%s==>%s %s\n' "$blue" "$off" "$*"; }
warn() { printf '%swarning:%s %s\n' "$yellow" "$off" "$*" >&2; }
die()  { printf '%serror:%s %s\n' "$red" "$off" "$*" >&2; exit 1; }

# Git Bash on Windows may hand us C:\... paths; turn them into /c/... paths.
to_unix() { if command -v cygpath >/dev/null 2>&1; then cygpath -u "$1"; else printf '%s\n' "$1"; fi; }

DOTFILES_DIR="$(cd "$(dirname "$(to_unix "${BASH_SOURCE[0]}")")" && pwd)"
if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
  CLAUDE_DIR="$(to_unix "$CLAUDE_CONFIG_DIR")"
elif [ -n "${USERPROFILE:-}" ] && command -v cygpath >/dev/null 2>&1; then
  CLAUDE_DIR="$(cygpath -u "$USERPROFILE")/.claude"   # where Claude Code looks on Windows, even if HOME differs
else
  CLAUDE_DIR="$HOME/.claude"
fi
CLAUDE_DIR="$(cd "$CLAUDE_DIR" 2>/dev/null && pwd || printf '%s\n' "$CLAUDE_DIR")"
SRC="$DOTFILES_DIR/claude"
FILES=(settings.json CLAUDE.md)
DIRS=(skills agents commands hud)
STAMP="$(date +%Y%m%d-%H%M%S)"

# Values that look like tokens, keys or passwords. A match stops the sync.
SECRET_RE='(^|[^A-Za-z0-9_-])(sk-ant-[A-Za-z0-9_-]{20,}|sk-[A-Za-z0-9_-]{20,}|gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}|xox[abprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{35})|-----BEGIN [A-Z ]*PRIVATE KEY-----|[Bb]earer [A-Za-z0-9._~+/=-]{20,}|[A-Za-z0-9_]*([Tt][Oo][Kk][Ee][Nn]|[Ss][Ee][Cc][Rr][Ee][Tt]|[Pp][Aa][Ss][Ss][Ww]([Oo][Rr])?[Dd]|[Aa][Pp][Ii]_?[Kk][Ee][Yy]|[Aa][Cc][Cc][Ee][Ss][Ss]_?[Kk][Ee][Yy]|[Pp][Rr][Ii][Vv][Aa][Tt][Ee]_?[Kk][Ee][Yy])(_?[Kk][Ee][Yy]|_?[Vv][Aa][Ll][Uu][Ee])?["'\'']?[[:space:]]*[:=][[:space:]]*(["'\''][A-Za-z0-9+/_.~=-]{16,}["'\'']|[A-Za-z0-9+/_~-]{16,})'
# (A key = value match needs a quoted value, or an unquoted one without dots,
# so code such as `apiKey = process.env.API_KEY` is not flagged.)

[ -d "$DOTFILES_DIR/.git" ] || die "$DOTFILES_DIR is not a git repo. Run the bootstrap command first."
cd "$DOTFILES_DIR"
GIT_DIR_ABS="$(cd "$(git rev-parse --git-dir)" && pwd)"
# Copy of settings.json and CLAUDE.md as they were at the last sync, used to
# tell which side changed when ~/.claude holds copies instead of links. It lives
# in the config folder, so a wiped or second config folder starts without one.
BASE_DIR="$CLAUDE_DIR/.claude-sync-base"

if [ -d "$GIT_DIR_ABS/rebase-merge" ] || [ -d "$GIT_DIR_ABS/rebase-apply" ] || [ -f "$GIT_DIR_ABS/MERGE_HEAD" ]; then
  die "A git rebase or merge is still in progress in $DOTFILES_DIR. Finish it (fix the files, git add them, git rebase --continue) or cancel it (git rebase --abort), then run claude-sync again."
fi

if ! git config user.email >/dev/null; then
  export GIT_AUTHOR_NAME=WANMUSTAQIM02 GIT_COMMITTER_NAME=WANMUSTAQIM02
  export GIT_AUTHOR_EMAIL=96516056+WANMUSTAQIM02@users.noreply.github.com
  export GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
fi

# True when both files are missing, or both exist with the same content.
same() {
  if [ -e "$1" ] && [ -e "$2" ]; then cmp -s "$1" "$2"; else [ ! -e "$1" ] && [ ! -e "$2" ]; fi
}
has_upstream() { git rev-parse -q --verify '@{u}' >/dev/null 2>&1; }
rebase_in_progress() { [ -d "$GIT_DIR_ABS/rebase-merge" ] || [ -d "$GIT_DIR_ABS/rebase-apply" ]; }

# Settles a stopped `git pull --rebase` when the only conflicts are in
# settings.json or CLAUDE.md and --keep-local or --keep-repo was given.
# During a rebase "ours" (stage 2) is GitHub's version and "theirs" (stage 3)
# is this PC's commit. Returns non-zero if it cannot settle it.
resolve_rebase() {
  local rounds=0 files f backup
  [ -n "$prefer" ] || return 1
  while rebase_in_progress; do
    rounds=$((rounds + 1))
    [ "$rounds" -le 50 ] || return 1
    files="$(git diff --name-only --diff-filter=U)"
    if [ -z "$files" ]; then
      # Keeping GitHub's version can leave this PC's commit empty: drop it.
      git diff --cached --quiet || return 1
      git rebase --skip >/dev/null 2>&1 || rebase_in_progress || return 0
      continue
    fi
    for f in $files; do
      case "$f" in claude/settings.json|claude/CLAUDE.md) ;; *) return 1 ;; esac
    done
    for f in $files; do
      backup="$f.backup-$STAMP"
      if [ "$prefer" = local ]; then
        [ -e "$backup" ] || git show ":2:$f" > "$backup" 2>/dev/null || rm -f "$backup"
        git checkout --theirs -- "$f" || return 1
      else
        git show ":3:$f" > "$backup" 2>/dev/null || rm -f "$backup"
        git checkout --ours -- "$f" || return 1
      fi
      git add -- "$f"
      log "Kept the $prefer version of ${f#claude/}; the other version is saved as $DOTFILES_DIR/$backup"
    done
    GIT_EDITOR=true git rebase --continue >/dev/null 2>&1 || true
  done
  return 0
}

# 1. Bring in edits made on this PC.
#    Linked items already are the repo files. settings.json and CLAUDE.md may
#    be copies (Windows without symlink rights, or a program that replaced the
#    symlink with a file); the copy saved at the last sync says which side changed.
conflicts="" taken=""
for f in "${FILES[@]}"; do
  local_f="$CLAUDE_DIR/$f" repo_f="$SRC/$f" base_f="$BASE_DIR/$f"
  [ -f "$local_f" ] || continue
  [ "$local_f" -ef "$repo_f" ] && continue
  same "$local_f" "$repo_f" && continue
  same "$local_f" "$base_f" && continue   # unchanged here; the newer repo version is copied over in step 4
  if same "$repo_f" "$base_f" || [ "$prefer" = local ]; then
    if [ -e "$repo_f" ] && ! same "$repo_f" "$base_f"; then
      cp "$repo_f" "$repo_f.backup-$STAMP"
      log "Kept this PC's $f; the repo's version is saved as $repo_f.backup-$STAMP"
    fi
    cp "$local_f" "$repo_f"
    taken="$taken $f"
  elif [ "$prefer" != repo ]; then
    conflicts="$conflicts $f"
  fi
done
if [ -n "$conflicts" ]; then
  for f in $conflicts; do
    warn "$f changed both on this PC ($CLAUDE_DIR/$f) and in the repo ($SRC/$f)."
  done
  die "Nothing was synced. Make the two files match, or run claude-sync --keep-local (keep this PC's version) or claude-sync --keep-repo (take the repo's version). The version you drop is saved as a .backup file."
fi

for d in "${DIRS[@]}"; do
  [ -e "$CLAUDE_DIR/$d" ] || continue
  [ "$CLAUDE_DIR/$d" -ef "$SRC/$d" ] && continue
  warn "$CLAUDE_DIR/$d is not linked to the repo, so it is not synced. Run the bootstrap command to link it."
done

# 2. Refuse to commit anything that looks like a secret, a mass deletion, or a
#    folder that is a git repo of its own.
git add -A
if [ "$allow_secret" -eq 0 ]; then
  # Added lines go to one file and the file each came from to another, so the
  # pattern only ever sees the content.
  added_lines="$GIT_DIR_ABS/claude-sync-added" added_files="$GIT_DIR_ABS/claude-sync-added-files"
  : > "$added_files"
  git diff --cached -U0 --no-color |
    awk -v files="$added_files" '/^\+\+\+ /{file=substr($0,7); next} /^\+/{print substr($0,2); print file > files}' > "$added_lines"
  hit_lines="$(grep -nE -- "$SECRET_RE" "$added_lines" | cut -d: -f1 || true)"
  if [ -n "$hit_lines" ]; then
    git reset -q
    echo "These changes look like they contain a secret:" >&2
    for n in $(printf '%s\n' "$hit_lines" | head -n 20); do
      printf '  %s: %s\n' "$(sed -n "${n}p" "$added_files")" "$(sed -n "${n}p" "$added_lines" | cut -c1-100)" >&2
    done
    rm -f "$added_lines" "$added_files"
    die "Nothing was committed. Move the secret to an environment variable, or run claude-sync --allow-secret if it is not a secret."
  fi
  rm -f "$added_lines" "$added_files"
fi
gitlinks="$(git diff --cached --raw --diff-filter=AM | awk '$2 == "160000" { sub(/^[^\t]*\t/, ""); print }')"
if [ -n "$gitlinks" ]; then
  git reset -q
  printf '  %s\n' "$gitlinks" >&2
  die "These folders are git repositories of their own (installed with git clone?), so their files would not be synced. Delete the .git folder inside each one, then run claude-sync again."
fi
if [ "$allow_delete" -eq 0 ]; then
  deleted="$(git diff --cached --name-only --diff-filter=D)"
  n_deleted="$(printf '%s' "$deleted" | grep -c . || true)"
  n_tracked="$(git ls-tree -r --name-only HEAD -- claude | grep -c . || true)"
  if [ "$n_deleted" -ge 5 ] && [ $((n_deleted * 2)) -gt "$n_tracked" ]; then
    git reset -q
    printf '%s\n' "$deleted" | head -n 20 >&2
    die "This would delete $n_deleted of $n_tracked files from the repo. Nothing was committed. If that is what you want, run claude-sync --allow-delete."
  fi
fi

# 3. Commit, then merge changes pushed from other PCs.
if git diff --cached --quiet; then
  log "No local changes to commit"
else
  git commit -q -m "sync from ${HOSTNAME:-$(hostname)} $(date '+%Y-%m-%d %H:%M')"
  log "Committed: $(git log -1 --format=%s)"
fi
# The repo now holds the versions taken from this PC in step 1.
mkdir -p "$BASE_DIR"
for f in $taken; do cp "$CLAUDE_DIR/$f" "$BASE_DIR/$f"; done

branch="$(git symbolic-ref --short -q HEAD)" || die "$DOTFILES_DIR is not on a branch. Run: git -C \"$DOTFILES_DIR\" checkout main"
if ! has_upstream; then
  git fetch -q origin || die "Could not reach GitHub (see the message above). Your changes are committed on this PC; run claude-sync again later."
  if git rev-parse -q --verify "refs/remotes/origin/$branch" >/dev/null; then
    git branch --set-upstream-to="origin/$branch" >/dev/null
  fi
fi
if has_upstream && ! git pull -q --rebase --autostash; then
  rebase_in_progress || die "Could not get changes from GitHub (see the message above). Your changes are committed on this PC; run claude-sync again later."
  if resolve_rebase; then
    log "Merged the changes from GitHub"
  else
    git rebase --abort || true
    die "Changes on GitHub conflict with this PC's changes. Nothing was lost: your changes are committed on this PC. If the conflict is only in settings.json or CLAUDE.md, run claude-sync --keep-local (keep this PC's version) or claude-sync --keep-repo (take the version from GitHub). Otherwise merge by hand: cd \"$DOTFILES_DIR\" && git pull --rebase, fix the files it names, git add them, git rebase --continue, then run claude-sync again."
  fi
fi

# 4. Copies do not update on their own: bring pulled changes over, then save
#    what was synced for next time.
mkdir -p "$BASE_DIR"
for f in "${FILES[@]}"; do
  local_f="$CLAUDE_DIR/$f" repo_f="$SRC/$f" base_f="$BASE_DIR/$f"
  [ -f "$repo_f" ] || continue
  if [ ! -e "$local_f" ]; then
    warn "$local_f is missing. Run the bootstrap command to restore it."
    continue
  fi
  if ! [ "$local_f" -ef "$repo_f" ] && ! same "$local_f" "$repo_f"; then
    if same "$local_f" "$base_f"; then
      :
    elif [ "$prefer" = repo ]; then
      cp "$local_f" "$local_f.backup-$STAMP"
      log "Took the repo's $f; this PC's version is saved as $local_f.backup-$STAMP"
    else
      warn "$local_f changed while claude-sync was running. Run claude-sync again."
      continue
    fi
    cp "$repo_f" "$local_f"
    log "Updated $local_f from the repo"
  fi
  cp "$repo_f" "$base_f"
done

# 5. Push.
if [ "$push" -eq 0 ]; then
  if has_upstream; then ahead="$(git rev-list --count '@{u}..HEAD')"; else ahead="$(git rev-list --count HEAD)"; fi
  [ "$ahead" -eq 0 ] || log "$ahead commit(s) on this PC are not on GitHub yet. Run claude-sync to push them."
elif has_upstream; then
  git push -q || die "Could not push to GitHub (see the message above). Your changes are committed on this PC; run claude-sync again later."
  log "Pushed to $(git remote get-url origin)"
else
  git push -q -u origin "$branch" || die "Could not push to GitHub (see the message above). Your changes are committed on this PC; run claude-sync again later."
  log "Pushed to $(git remote get-url origin)"
fi

log "Done. To install plugins added on another PC, run the bootstrap command again."
