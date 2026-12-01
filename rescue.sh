#!/usr/bin/env bash
# rescue.sh — undo the bad pull, restore the "works" state, integrate origin safely.
#   ./rescue.sh            diagnose + restore + verify + merge origin (no push)
#   ./rescue.sh --dry      print what it would do, change nothing
#   ./rescue.sh --push     also push main + tags at the end
#   ./rescue.sh --fetch    git fetch origin first (needs network)
set -uo pipefail

find_root() {
  local d
  for d in "$PWD" "$(cd "$(dirname "$0")" 2>/dev/null && pwd)"; do
    while [ "$d" != "/" ] && [ -n "$d" ]; do
      if [ -d "$d/.git" ] && [ -f "$d/package.json" ] && [ -f "$d/src-tauri/tauri.conf.json" ]; then
        echo "$d"; return 0
      fi
      d=$(dirname "$d")
    done
  done
  return 1
}

main() {
  local ROOT; ROOT=$(find_root) || {
    echo "FATAL: no git repo root found above $PWD or the script location."
    echo "       Looked for .git + package.json + src-tauri/tauri.conf.json"
    return 1
  }
  cd "$ROOT" || { echo "FATAL: cannot cd $ROOT"; return 1; }
  echo "repo root: $ROOT"

  local DRY=0 PUSH=0 FETCH=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --dry) DRY=1; shift ;;
      --push) PUSH=1; shift ;;
      --fetch) FETCH=1; shift ;;
      --help|-h) sed -n '2,8p' "$0"; return 0 ;;
      *) echo "unknown arg: $1"; return 1 ;;
    esac
  done
  run() { if [ $DRY -eq 1 ]; then echo "  [dry] $*"; else "$@"; fi; }

  echo
  echo "── 1. Current state ──"
  echo "  HEAD:        $(git log -1 --oneline 2>/dev/null || echo '<none>')"
  if [ $FETCH -eq 1 ]; then
    echo "  fetching origin (one network round-trip)..."
    git fetch origin 2>&1 | sed 's/^/    /' || echo "    ! fetch failed — continuing with local refs"
  fi
  echo "  origin/main: $(git log -1 --oneline origin/main 2>/dev/null || echo '<not fetched>')"
  echo "  behind/ahead: $(git rev-list --left-right --count HEAD...origin/main 2>/dev/null || echo '?')"
  [ -f .git/MERGE_HEAD ]       && echo "  ! merge in progress"
  [ -d .git/rebase-merge ]     && echo "  ! rebase in progress"
  [ -d .git/rebase-apply ]     && echo "  ! rebase/am in progress"
  [ -f .git/CHERRY_PICK_HEAD ] && echo "  ! cherry-pick in progress"
  echo "  deleted in worktree:"
  git status --porcelain 2>/dev/null | awk '$1 ~ /D/ {print "    " $2}' | head -25
  echo "  unmerged:"
  git status --porcelain 2>/dev/null | awk '$1 ~ /U/ {print "    " $2}' | head -10

  echo
  echo "── 2. Filesystem backup (safety net) ──"
  local STAMP; STAMP=$(date +%Y%m%d_%H%M%S)
  local BK=".rescue_$STAMP"; mkdir -p "$BK"
  local d
  for d in src src-tauri/python; do
    [ -d "$d" ] && cp -r "$d" "$BK/" 2>/dev/null
  done
  echo "  backup -> $BK/ (only what still exists on disk)"

  echo
  echo "── 3. Abort any half-finished operation ──"
  if [ -f .git/MERGE_HEAD ]; then run git merge --abort && echo "  ✓ merge aborted"; fi
  if [ -d .git/rebase-merge ] || [ -d .git/rebase-apply ]; then run git rebase --abort && echo "  ✓ rebase aborted"; fi
  if [ -f .git/CHERRY_PICK_HEAD ]; then run git cherry-pick --abort && echo "  ✓ cherry-pick aborted"; fi

  echo
  echo "── 4. Pick the good reference ──"
  local GOOD="HEAD"
  local WORKS_SHA; WORKS_SHA=$(git log --all --format='%H %s' 2>/dev/null | awk '$2=="works"{print $1; exit}')
  local HEAD_MSG; HEAD_MSG=$(git log -1 --format='%s' 2>/dev/null)
  if [ -n "$WORKS_SHA" ] && [ "$HEAD_MSG" != "works" ]; then
    GOOD="$WORKS_SHA"; echo "  ▶ HEAD is '$HEAD_MSG'; restoring from commit 'works' ($WORKS_SHA)"
  else
    echo "  ▶ HEAD is the good state; restoring from HEAD"
  fi

  echo
  echo "── 5. Restore project files from '$GOOD' (index + worktree) ──"
  local P
  for P in src src-tauri/python src-tauri/src src-tauri/tauri.conf.json \
           src-tauri/Cargo.toml src-tauri/Cargo.lock package.json run.sh; do
    if git cat-file -e "$GOOD:$P" 2>/dev/null; then
      run git restore --source="$GOOD" --staged --worktree -- "$P" \
        && echo "  ✓ $P" || echo "  ✗ $P"
    else
      echo "  · $P not in $GOOD (skipped)"
    fi
  done

  echo
  echo "── 6. Clear leftover unmerged index entries ──"
  local U
  while IFS= read -r U; do
    [ -z "$U" ] && continue
    run git restore --staged -- "$U" 2>/dev/null && echo "  ✓ unstaged $U (file kept on disk, untracked)"
  done < <(git diff --name-only --diff-filter=U 2>/dev/null)

  echo
  echo "── 7. Verify the restored tree ──"
  local FAIL=0 f
  for f in src/app.js src/index.html src/styles.css run.sh \
           src-tauri/python/searcher.py src-tauri/python/downloader.py \
           src-tauri/python/providers/__init__.py src-tauri/python/providers/spotify.py \
           src-tauri/python/providers/youtube.py src-tauri/python/providers/ytmusic.py; do
    [ -f "$f" ] || { echo "  ✗ missing: $f"; FAIL=1; }
  done
  [ $FAIL -eq 0 ] && echo "  ✓ all key files present"
  local PY="python3"; [ -x venv/bin/python ] && PY="$ROOT/venv/bin/python"
  if [ $DRY -eq 0 ]; then
    while IFS= read -r f; do
      "$PY" -m py_compile "$f" 2>/dev/null || { echo "  ✗ syntax: $f"; FAIL=1; }
    done < <(find src-tauri/python -name '*.py' 2>/dev/null)
    [ $FAIL -eq 0 ] && echo "  ✓ all Python compiles"
    if command -v node >/dev/null 2>&1; then
      node --check src/app.js && echo "  ✓ app.js parses" || { echo "  ✗ app.js"; FAIL=1; }
    fi
  fi
  if [ $FAIL -eq 1 ]; then
    echo
    echo "  ✗ verification failed — your files are still in $BK/ and in commit 'works'."
    echo "    Nothing was pushed. Inspect and re-run."
    return 1
  fi

  echo
  echo "── 8. Integrate origin/main without losing your work ──"
  local BEHIND; BEHIND=$(git rev-list --count HEAD..origin/main 2>/dev/null || echo 0)
  if [ "${BEHIND:-0}" -gt 0 ]; then
    echo "  ▶ $BEHIND commit(s) incoming; merging with -X ours (your files win)"
    if run git merge --no-edit -X ours origin/main; then
      if git diff --name-only --diff-filter=U 2>/dev/null | grep -q .; then
        echo "  ✗ conflicts survived -X ours — aborting merge, keeping 'works' state"
        run git merge --abort
      else
        echo "  ✓ merged origin/main"
        for f in src-tauri/python/searcher.py src-tauri/python/providers/spotify.py src/app.js; do
          [ -f "$f" ] || { echo "  ✗ merge deleted $f — restoring"; run git restore --source="$GOOD" --staged --worktree -- "$f"; }
        done
      fi
    else
      echo "  ✗ merge failed — aborting, keeping 'works' state"
      run git merge --abort
    fi
  else
    echo "  · already up to date with origin/main"
  fi

  echo
  echo "── 9. Final state ──"
  git status --short | head -20
  echo "  log:"
  git log --oneline -4 | sed 's/^/    /'

  if [ $PUSH -eq 1 ] && [ $DRY -eq 0 ]; then
    echo
    echo "── 10. Push ──"
    git push && git push --tags && echo "  ✓ pushed"
  else
    echo
    echo "  Not pushed. When you're happy:  git push && git push --tags"
  fi
  echo
  echo "  Then rebuild sidecars if Python changed:  ./run.sh"
  return 0
}
main "$@"
