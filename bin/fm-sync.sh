#!/usr/bin/env bash
# bin/fm-sync.sh - sync this home's private data/ and config/ directories
# across machines through a dedicated private git repository, independent of
# this repo's own .git.
#
# Usage: fm-sync.sh init <git-url>
#        fm-sync.sh push [-m <message>]
#        fm-sync.sh pull
#        fm-sync.sh status
#
# Scope is fixed and narrow: only the "data" and "config" directories at the
# repo root are ever added, committed, or checked out. ".env" and "state/" are
# never touched - .env holds credentials and state/ holds machine-specific
# locks, PIDs, and sockets that mean nothing on another machine. Every git
# operation below passes an explicit "-- data config" pathspec so a future
# edit cannot silently widen it to a blanket "git add -A". "git add" against
# the sync history still consults this repo's own .gitignore (gitignore is a
# work-tree convention, not tied to which --git-dir is active), which lists
# "data/" and "config/" as ignored for the main repo's own history - exactly
# why they need this separate one - so every add below passes "-f" to add
# them to the sync history regardless.
#
# Mechanics: a second, independent BARE git directory ".fm-sync.git" lives at
# the repo root (added to this repo's own .gitignore, so the main checkout
# never sees it) and every operation against it passes an explicit
# --work-tree pointing at the main repo root. This is the common "bare repo
# dotfiles manager" pattern. It is created with "git init --bare", never with
# "git init --separate-git-dir" against the repo root - that flag would
# instead replace this repo's own real ".git" with a pointer file, destroying
# this checkout's own git history. The main repo's own .git is never touched
# by any command in this script.
#
# "init" is one-time per machine: on a repo with no history yet (this is the
# first machine), it commits and pushes whatever data/config already exist
# locally. On a repo that already has history (a later machine), it checks
# out data/ and config/ from origin's default branch - refusing rather than
# overwriting if either path already has local content, since that is an
# unresolved conflict a human should look at, not something to guess through.
#
# "push" stages only data and config, commits if anything changed, and
# refuses (reporting the fact) rather than pushing when the local branch is
# behind origin - pull first. "pull" fetches and fast-forwards only; it
# refuses on local uncommitted changes to data/config (push or stash first)
# and on real divergence (inspect with the raw git commands this script
# prints, then resolve by hand) rather than attempting an automatic merge of
# captain-private records.
#
# The remote must be a PRIVATE repository: it will hold backlog items,
# project registry entries, and captain preferences.
#
# Device-local exception: a file or directory directly under data/ or config/
# whose name ends in ".local" (e.g. config/wiki-path.local) holds a value that
# is correct for this machine only, such as an absolute filesystem path. It is
# never added, committed, pushed, or checked out by any command below - init,
# push, and pull all exclude it - so each device keeps its own value and a
# sync never overwrites one machine's path with another's. Create it once per
# device; it stays local for good.

set -euo pipefail

FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SYNC_GIT_DIR="$FM_ROOT/.fm-sync.git"
SYNC_PATHS=(data config)

sg() {  # run git against the sync history, never the main repo's .git
  git --git-dir="$SYNC_GIT_DIR" --work-tree="$FM_ROOT" "$@"
}

ensure_sync_paths() {
  local p
  for p in "${SYNC_PATHS[@]}"; do
    mkdir -p "$FM_ROOT/$p"
  done
}

# device_local_entries: echoes the absolute path of every *.local file or
# directory under the sync paths, one per line (empty output if none).
device_local_entries() {
  local p
  for p in "${SYNC_PATHS[@]}"; do
    [ -d "$FM_ROOT/$p" ] || continue
    find "$FM_ROOT/$p" -mindepth 1 -name '*.local' -print 2>/dev/null
  done
}

# unstage_device_local: after a forced "add" of the sync paths, drop any
# *.local entries back out of the index so they are never part of the commit.
unstage_device_local() {
  local -a locals=()
  mapfile -t locals < <(device_local_entries)
  [ "${#locals[@]}" -eq 0 ] || sg reset -q -- "${locals[@]}"
}

usage() {
  cat <<'EOF'
Usage: fm-sync.sh init <git-url>
       fm-sync.sh push [-m <message>]
       fm-sync.sh pull
       fm-sync.sh status
EOF
}

require_initialized() {
  if [ ! -d "$SYNC_GIT_DIR" ]; then
    echo "error: fm-sync.sh: not initialized here; run 'fm-sync.sh init <git-url>' first" >&2
    exit 1
  fi
}

cmd_init() {
  local url=${1:-}
  if [ -z "$url" ]; then
    echo "error: fm-sync.sh init: missing <git-url>" >&2
    usage >&2
    exit 1
  fi
  if [ -d "$SYNC_GIT_DIR" ]; then
    echo "error: fm-sync.sh init: already initialized at $SYNC_GIT_DIR; use push/pull instead" >&2
    exit 1
  fi
  ensure_sync_paths

  git init -q --bare -b main "$SYNC_GIT_DIR"
  sg config --local status.showUntrackedFiles no
  sg remote add origin "$url"
  sg fetch origin -q 2>/dev/null || true

  if sg rev-parse --verify -q origin/main >/dev/null 2>&1; then
    local conflict=0 p
    for p in "${SYNC_PATHS[@]}"; do
      # *.local entries are device-specific and never came from a sync, so
      # their mere presence is not a conflict with origin/main's history.
      if [ -e "$FM_ROOT/$p" ] && [ -n "$(find "$FM_ROOT/$p" -mindepth 1 \( -name '*.local' -prune \) -o -print -quit 2>/dev/null)" ]; then
        echo "error: fm-sync.sh init: $p already has local content and origin/main already has history; resolve manually with: git --git-dir=$SYNC_GIT_DIR --work-tree=$FM_ROOT <command>" >&2
        conflict=1
      fi
    done
    [ "$conflict" -eq 0 ] || exit 1
    sg branch -q main origin/main
    local present_paths=() p2
    for p2 in "${SYNC_PATHS[@]}"; do
      if [ -n "$(sg ls-tree -r --name-only origin/main -- "$p2" 2>/dev/null)" ]; then
        present_paths+=("$p2")
      fi
    done
    if [ "${#present_paths[@]}" -gt 0 ]; then
      sg checkout -q origin/main -- "${present_paths[@]}"
    fi
    sg branch -q --set-upstream-to=origin/main main
    echo "fm-sync.sh: pulled existing data/config from $url"
  else
    sg add -f -- "${SYNC_PATHS[@]}"
    unstage_device_local
    if sg diff --cached --quiet; then
      sg commit -q --allow-empty -m "sync: initial"
    else
      sg commit -q -m "sync: initial"
    fi
    sg push -q -u origin main
    echo "fm-sync.sh: pushed initial data/config to $url"
  fi
}

cmd_push() {
  require_initialized
  ensure_sync_paths
  local message=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -m) message=${2:-}; shift 2 ;;
      *) echo "error: fm-sync.sh push: unknown argument: $1" >&2; exit 1 ;;
    esac
  done
  [ -n "$message" ] || message="sync: $(date -u +%Y-%m-%dT%H:%M:%SZ)"

  sg fetch -q origin main 2>/dev/null || true
  if sg rev-parse --verify -q origin/main >/dev/null 2>&1; then
    local behind
    behind=$(sg rev-list --count HEAD..origin/main 2>/dev/null || echo 0)
    if [ "$behind" -gt 0 ]; then
      echo "error: fm-sync.sh push: local is behind origin/main ($behind commit(s)); run 'fm-sync.sh pull' first" >&2
      exit 1
    fi
  fi

  sg add -f -- "${SYNC_PATHS[@]}"
  unstage_device_local
  if sg diff --cached --quiet; then
    echo "fm-sync.sh push: nothing changed in data/config"
    return 0
  fi
  sg commit -q -m "$message"
  sg push -q origin main
  echo "fm-sync.sh push: pushed ($message)"
}

cmd_pull() {
  require_initialized
  ensure_sync_paths
  if ! sg diff --quiet -- "${SYNC_PATHS[@]}" || ! sg diff --cached --quiet -- "${SYNC_PATHS[@]}"; then
    echo "error: fm-sync.sh pull: local data/config has uncommitted changes; run 'fm-sync.sh push' or resolve them first" >&2
    exit 1
  fi
  sg fetch -q origin main
  if ! sg merge -q --ff-only origin/main; then
    echo "error: fm-sync.sh pull: local and origin/main have diverged; resolve manually with: git --git-dir=$SYNC_GIT_DIR --work-tree=$FM_ROOT <command>" >&2
    exit 1
  fi
  echo "fm-sync.sh pull: up to date with origin/main"
}

cmd_status() {
  require_initialized
  ensure_sync_paths
  sg fetch -q origin main 2>/dev/null || true
  sg status -- "${SYNC_PATHS[@]}"
  if sg rev-parse --verify -q origin/main >/dev/null 2>&1; then
    local ahead behind
    ahead=$(sg rev-list --count origin/main..HEAD 2>/dev/null || echo 0)
    behind=$(sg rev-list --count HEAD..origin/main 2>/dev/null || echo 0)
    echo "fm-sync.sh status: ahead=$ahead behind=$behind (vs origin/main)"
  fi
}

main() {
  local cmd=${1:-}
  [ -n "$cmd" ] || { usage >&2; exit 1; }
  shift || true
  case "$cmd" in
    init) cmd_init "$@" ;;
    push) cmd_push "$@" ;;
    pull) cmd_pull "$@" ;;
    status) cmd_status "$@" ;;
    -h|--help) usage ;;
    *) echo "error: fm-sync.sh: unknown command: $cmd" >&2; usage >&2; exit 1 ;;
  esac
}

main "$@"
