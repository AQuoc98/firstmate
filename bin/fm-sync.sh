#!/usr/bin/env bash
# bin/fm-sync.sh - sync this home's allowlisted private data/ and config/
# files across machines through a dedicated private git repository,
# independent of this repo's own .git.
#
# Usage: fm-sync.sh init <git-url>
#        fm-sync.sh push [-m <message>]
#        fm-sync.sh pull
#        fm-sync.sh status
#        fm-sync.sh validate
#
# Sync scope is an explicit allowlist, enforced by path classification plus a
# staged-index revalidation, never a blanket add of data/ and config/:
#
#   Allowed:
#     - data/captain.md, data/captain-shared.md, data/learnings.md,
#       data/memory-archive.md, and data/projects.md (operational rules,
#       shared preferences, curated and archived learnings, and the project
#       registry limited to routing entries)
#     - config/** regular files (shared configuration), except the exclusions
#       below
#
#   Forbidden (known local-only paths, excluded by default and never staged):
#     - any nested path under data/ (per-task directories holding briefs,
#       worker instructions, dispatch records, reports, and task notes)
#     - data/backlog.md, data/note-archive.md, and data/done-archive.md
#       (task records)
#     - data/secondmates.md (per-device provisioning registry; its entries
#       carry device-specific absolute home paths)
#     - any *.local file or directory at any depth under data/ or config/
#       (device-local values such as config/wiki-path.local)
#     - runtime files (*.lock, *.pid, *.sock) and credentials (.env)
#     - state/ and .env at the repo root (never in sync scope at all)
#
#   Ambiguous:
#     - any other top-level file under data/ is unclassified. init, push, and
#       validate stop and report it rather than guessing whether it may sync;
#       classify it deliberately (allowlist it here, in the tests, and in
#       docs/configuration.md, or keep it local-only) and retry.
#
# Allowed candidates whose content contains a device-specific absolute home
# path (/Users/<name>/, /home/<name>/, or a Windows Users path) are also
# rejected: such values belong in a *.local file on that device only.
#
# Deletions are the one exception to path classification: deleting a tracked
# path may always be staged, so cleanup can remove legacy task data from the
# tree with a normal follow-up commit. Additions and modifications must
# classify as allowed, and the staged index is revalidated (path class plus
# content) immediately before any commit, so pre-staged paths cannot bypass
# the scope on push.
#
# Every git operation below passes an explicit "-- data config" pathspec so
# a future edit cannot silently widen the scope to a blanket "git add"-style
# sweep of the work tree. "git add" against the sync history still consults
# this repo's own .gitignore (gitignore is a work-tree convention, not tied
# to which --git-dir is active), which lists "data/" and "config/" as ignored
# for the main repo's own history - exactly why they need this separate one -
# so every add below passes "-f" to add allowlisted paths regardless.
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
# first machine), it validates the local candidates, then commits and pushes
# only the allowlisted files already present. On a repo that already has
# history (a later machine), it checks out only the allowlisted paths present
# in origin/main - refusing rather than overwriting if either sync directory
# already has local content, since that is an unresolved conflict a human
# should look at, not something to guess through.
#
# "push" stages only allowlisted candidates (plus deletions), revalidates
# the staged index, commits if anything changed, and refuses (reporting the
# fact) rather than pushing when the local branch is behind origin - pull
# first. "pull" fetches and fast-forwards only; it refuses on local
# uncommitted changes to tracked files, on untracked files an incoming
# addition would overwrite, and on real divergence (inspect with the raw git
# commands this script prints, then resolve by hand) rather than attempting
# an automatic merge of captain-private records. When an incoming
# fast-forward deletes tracked local-only paths, pull lists them before
# merging: preserve any copy still needed outside data/ and config/ first
# (see docs/configuration.md "Cross-device sync" migration note).
#
# "validate" runs the same candidate classification and staged-index check
# without staging or committing anything, so a cleanup can be verified
# before its commit is created by hand with the raw sync git commands.
#
# The remote must be a PRIVATE repository: it holds captain and shared
# preferences, curated learnings, the project registry, and shared config -
# never task data. See docs/configuration.md "Cross-device sync" for the
# governing scope rules this header implements.

set -euo pipefail

FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SYNC_GIT_DIR="$FM_ROOT/.fm-sync.git"
SYNC_PATHS=(data config)
SYNC_ALLOWED_DATA_FILES=(data/captain.md data/captain-shared.md data/learnings.md data/memory-archive.md data/projects.md)
SYNC_FORBIDDEN_DATA_FILES=(data/backlog.md data/note-archive.md data/done-archive.md data/secondmates.md)
SYNC_ABS_PATH_RE='(/Users/|/home/|/mnt/c/Users/|[A-Za-z]:\\Users\\)'

CAND_STAGE=()
CAND_DELETION_XY=()
CAND_DELETION_PATH=()
CAND_EXCLUDED=()
CAND_AMBIGUOUS=()
CAND_CONTENT_BAD=()
DISK_ALLOWED=()
DISK_EXCLUDED=()
DISK_AMBIGUOUS=()
DISK_CONTENT_BAD=()
STAGED_VIOLATIONS=()

sg() {  # run git against the sync history, never the main repo's .git
  git --git-dir="$SYNC_GIT_DIR" --work-tree="$FM_ROOT" "$@"
}

ensure_sync_paths() {
  local p
  for p in "${SYNC_PATHS[@]}"; do
    mkdir -p "$FM_ROOT/$p"
  done
}

usage() {
  cat <<'EOF'
Usage: fm-sync.sh init <git-url>
       fm-sync.sh push [-m <message>]
       fm-sync.sh pull
       fm-sync.sh status
       fm-sync.sh validate
EOF
}

require_initialized() {
  if [ ! -d "$SYNC_GIT_DIR" ]; then
    echo "error: fm-sync.sh: not initialized here; run 'fm-sync.sh init <git-url>' first" >&2
    exit 1
  fi
}

# classify_sync_path <repo-relative-path>: prints allowed, forbidden, or
# ambiguous. Forbidden means a known local-only pattern that is excluded by
# default; ambiguous means no rule covers the path, so sync must stop.
classify_sync_path() {
  local path=$1 f
  for f in "${SYNC_ALLOWED_DATA_FILES[@]}"; do
    if [ "$path" = "$f" ]; then printf 'allowed\n'; return 0; fi
  done
  for f in "${SYNC_FORBIDDEN_DATA_FILES[@]}"; do
    if [ "$path" = "$f" ]; then printf 'forbidden\n'; return 0; fi
  done
  case "$path" in
    *.local|*.local/*|*.lock|*.pid|*.sock|.env|*/.env|state/*) printf 'forbidden\n' ;;
    data/*/*) printf 'forbidden\n' ;;
    config/*) printf 'allowed\n' ;;
    *) printf 'ambiguous\n' ;;
  esac
}

content_has_absolute_path_file() {
  local path=$1
  [ -f "$FM_ROOT/$path" ] || return 1
  grep -a -E -q "$SYNC_ABS_PATH_RE" "$FM_ROOT/$path"
}

content_has_absolute_path_staged() {
  local path=$1
  sg show ":$path" 2>/dev/null | grep -a -E -q "$SYNC_ABS_PATH_RE"
}

# collect_candidates: populate the CAND_* arrays from the sync work tree
# status plus a filesystem enumeration. Status alone is not enough: data/
# and config/ are gitignored in the work tree, so git status never reports
# new untracked files inside them (and status.showUntrackedFiles=no hides
# them further) - exactly how task folders used to enter a commit unseen.
# The find pass below classifies every on-disk file that status did not
# already report and that the sync index does not track. Deletions are
# recorded with their two-column status; a staged deletion (X=D) needs no
# further staging, an unstaged one (Y=D) is staged by stage_candidates.
collect_candidates() {
  CAND_STAGE=()
  CAND_DELETION_XY=()
  CAND_DELETION_PATH=()
  CAND_EXCLUDED=()
  CAND_AMBIGUOUS=()
  CAND_CONTENT_BAD=()
  local -a seen=()
  local entry xy path cls fpath rel known s
  while IFS= read -r -d '' entry; do
    xy=${entry:0:2}
    path=${entry:3}
    case "$xy" in
      *R*|*C*) IFS= read -r -d '' _ || true ;;
    esac
    seen+=("$path")
    if [[ "$xy" == *D* ]]; then
      CAND_DELETION_XY+=("$xy")
      CAND_DELETION_PATH+=("$path")
      continue
    fi
    cls=$(classify_sync_path "$path")
    case "$cls" in
      allowed)
        CAND_STAGE+=("$path")
        if content_has_absolute_path_file "$path"; then
          CAND_CONTENT_BAD+=("$path")
        fi
        ;;
      forbidden) CAND_EXCLUDED+=("$path") ;;
      *) CAND_AMBIGUOUS+=("$path") ;;
    esac
  done < <(sg status --porcelain=v1 -z --untracked-files=all -- "${SYNC_PATHS[@]}")
  while IFS= read -r -d '' fpath; do
    rel=${fpath#"$FM_ROOT"/}
    known=0
    if [ "${#seen[@]}" -gt 0 ]; then
      for s in "${seen[@]}"; do
        if [ "$s" = "$rel" ]; then known=1; break; fi
      done
    fi
    [ "$known" -eq 1 ] && continue
    if sg ls-files --error-unmatch -- "$rel" >/dev/null 2>&1; then
      continue
    fi
    cls=$(classify_sync_path "$rel")
    case "$cls" in
      allowed)
        CAND_STAGE+=("$rel")
        if content_has_absolute_path_file "$rel"; then
          CAND_CONTENT_BAD+=("$rel")
        fi
        ;;
      forbidden) CAND_EXCLUDED+=("$rel") ;;
      *) CAND_AMBIGUOUS+=("$rel") ;;
    esac
  done < <(find "$FM_ROOT/data" "$FM_ROOT/config" -type f -print0 2>/dev/null)
}

report_path_list() {  # <header> <path>...
  local header=$1
  shift
  [ "$#" -eq 0 ] && return 0
  printf '%s\n' "$header" >&2
  local p
  for p in "$@"; do
    printf '  %s\n' "$p" >&2
  done
}

report_excluded() {
  if [ "${#CAND_EXCLUDED[@]}" -gt 0 ]; then
    report_path_list "fm-sync.sh: excluded local-only paths (never staged):" "${CAND_EXCLUDED[@]}"
  fi
}

# assert_candidates_clean: fail (before anything is staged) when a candidate
# is ambiguous or carries device-specific content.
assert_candidates_clean() {
  report_excluded
  local failed=0
  if [ "${#CAND_AMBIGUOUS[@]}" -gt 0 ]; then
    failed=1
    report_path_list "error: fm-sync.sh: unclassified paths cannot be synced safely; classify each (allowlist it in fm-sync.sh, its tests, and docs/configuration.md, or keep it local-only) and retry:" "${CAND_AMBIGUOUS[@]}"
  fi
  if [ "${#CAND_CONTENT_BAD[@]}" -gt 0 ]; then
    failed=1
    report_path_list "error: fm-sync.sh: allowed paths containing device-specific absolute paths cannot sync; move device values to a *.local file:" "${CAND_CONTENT_BAD[@]}"
  fi
  return "$failed"
}

stage_candidates() {
  local p i
  if [ "${#CAND_STAGE[@]}" -gt 0 ]; then
    for p in "${CAND_STAGE[@]}"; do
      sg add -f -- "$p"
    done
  fi
  if [ "${#CAND_DELETION_PATH[@]}" -gt 0 ]; then
    for i in "${!CAND_DELETION_PATH[@]}"; do
      # An already-staged deletion must not be re-added from the work tree:
      # the file may still exist on disk after an explicit rm --cached.
      if [[ "${CAND_DELETION_XY[$i]}" == D* ]]; then
        continue
      fi
      sg add -f -- "${CAND_DELETION_PATH[$i]}"
    done
  fi
}

# check_staged_index: every staged addition/modification must classify as
# allowed and pass the content scan; staged deletions are exempt. Sets
# STAGED_VIOLATIONS and returns non-zero when the list is non-empty. This
# never mutates the index; callers that must stop a commit unstage after.
check_staged_index() {
  STAGED_VIOLATIONS=()
  local status path cls
  while IFS= read -r -d '' status; do
    case "$status" in
      R*|C*)
        IFS= read -r -d '' _ || true
        IFS= read -r -d '' path || true
        ;;
      *)
        IFS= read -r -d '' path || true
        ;;
    esac
    [ -n "$path" ] || continue
    cls=$(classify_sync_path "$path")
    if [ "$cls" != allowed ]; then
      STAGED_VIOLATIONS+=("$path")
      continue
    fi
    if content_has_absolute_path_staged "$path"; then
      STAGED_VIOLATIONS+=("$path")
    fi
  done < <(sg diff --cached --name-status -z --diff-filter=AMRCT -- "${SYNC_PATHS[@]}")
  [ "${#STAGED_VIOLATIONS[@]}" -eq 0 ]
}

unstage_sync_scope() {
  sg reset -q -- "${SYNC_PATHS[@]}" || true
}

# collect_disk_candidates: filesystem classification used by init before any
# sync repo exists, over every regular file under data/ and config/.
collect_disk_candidates() {
  DISK_ALLOWED=()
  DISK_EXCLUDED=()
  DISK_AMBIGUOUS=()
  DISK_CONTENT_BAD=()
  local fpath rel cls
  while IFS= read -r -d '' fpath; do
    rel=${fpath#"$FM_ROOT"/}
    cls=$(classify_sync_path "$rel")
    case "$cls" in
      allowed)
        DISK_ALLOWED+=("$rel")
        if content_has_absolute_path_file "$rel"; then
          DISK_CONTENT_BAD+=("$rel")
        fi
        ;;
      forbidden) DISK_EXCLUDED+=("$rel") ;;
      *) DISK_AMBIGUOUS+=("$rel") ;;
    esac
  done < <(find "$FM_ROOT/data" "$FM_ROOT/config" -type f -print0 2>/dev/null)
}

assert_disk_candidates_clean() {
  if [ "${#DISK_EXCLUDED[@]}" -gt 0 ]; then
    report_path_list "fm-sync.sh: excluded local-only paths (never staged):" "${DISK_EXCLUDED[@]}"
  fi
  local failed=0
  if [ "${#DISK_AMBIGUOUS[@]}" -gt 0 ]; then
    failed=1
    report_path_list "error: fm-sync.sh init: unclassified paths cannot be synced safely; classify each (allowlist it in fm-sync.sh, its tests, and docs/configuration.md, or keep it local-only) and retry:" "${DISK_AMBIGUOUS[@]}"
  fi
  if [ "${#DISK_CONTENT_BAD[@]}" -gt 0 ]; then
    failed=1
    report_path_list "error: fm-sync.sh init: allowed paths containing device-specific absolute paths cannot sync; move device values to a *.local file:" "${DISK_CONTENT_BAD[@]}"
  fi
  return "$failed"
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
  # Validate before creating any sync repo: an ambiguous or content-blocked
  # candidate stops init with nothing created, so fixing the classification
  # and re-running init stays possible.
  collect_disk_candidates
  if ! assert_disk_candidates_clean; then
    exit 1
  fi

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
    # Check out only allowlisted paths from origin/main. Legacy forbidden
    # paths in an older remote tree are reported and left behind, never
    # copied onto this machine by init.
    local -a remote_allowed=() remote_excluded=()
    local rpath rcls
    while IFS= read -r -d '' rpath; do
      rcls=$(classify_sync_path "$rpath")
      if [ "$rcls" = allowed ]; then
        remote_allowed+=("$rpath")
      else
        remote_excluded+=("$rpath")
      fi
    done < <(sg ls-tree -r -z --name-only origin/main -- "${SYNC_PATHS[@]}")
    if [ "${#remote_excluded[@]}" -gt 0 ]; then
      report_path_list "fm-sync.sh init: excluded local-only paths present in origin/main (not checked out):" "${remote_excluded[@]}"
    fi
    if [ "${#remote_allowed[@]}" -gt 0 ]; then
      sg checkout -q origin/main -- "${remote_allowed[@]}"
    fi
    sg branch -q --set-upstream-to=origin/main main
    echo "fm-sync.sh: pulled existing data/config from $url"
  else
    if [ "${#DISK_ALLOWED[@]}" -gt 0 ]; then
      sg add -f -- "${DISK_ALLOWED[@]}"
    fi
    if ! check_staged_index; then
      report_path_list "error: fm-sync.sh init: staged paths violate the sync allowlist; unstaged and stopped:" "${STAGED_VIOLATIONS[@]}"
      unstage_sync_scope
      exit 1
    fi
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

  collect_candidates
  if ! assert_candidates_clean; then
    exit 1
  fi
  stage_candidates
  if ! check_staged_index; then
    report_path_list "error: fm-sync.sh push: staged paths violate the sync allowlist; unstaged and stopped before committing:" "${STAGED_VIOLATIONS[@]}"
    unstage_sync_scope
    exit 1
  fi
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
  # An incoming addition must never overwrite an untracked local file, and
  # an incoming deletion of a tracked local-only path must be announced
  # before the fast-forward removes the local copy.
  local -a collisions=() vanishing=()
  local rpath rcls
  while IFS= read -r -d '' rpath; do
    if [ -e "$FM_ROOT/$rpath" ] && ! sg ls-files --error-unmatch -- "$rpath" >/dev/null 2>&1; then
      collisions+=("$rpath")
    fi
  done < <(sg diff --name-only -z --diff-filter=A HEAD origin/main -- "${SYNC_PATHS[@]}")
  if [ "${#collisions[@]}" -gt 0 ]; then
    report_path_list "error: fm-sync.sh pull: incoming additions would overwrite untracked local files; move or delete them first:" "${collisions[@]}"
    exit 1
  fi
  while IFS= read -r -d '' rpath; do
    rcls=$(classify_sync_path "$rpath")
    if [ "$rcls" = forbidden ]; then
      vanishing+=("$rpath")
    fi
  done < <(sg diff --name-only -z --diff-filter=D HEAD origin/main -- "${SYNC_PATHS[@]}")
  if [ "${#vanishing[@]}" -gt 0 ]; then
    report_path_list "fm-sync.sh pull: note: this fast-forward deletes tracked local-only copies; preserve any copy still needed outside data/ and config/ first (see docs/configuration.md \"Cross-device sync\"):" "${vanishing[@]}"
  fi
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
  sg status --untracked-files=all -- "${SYNC_PATHS[@]}"
  if sg rev-parse --verify -q origin/main >/dev/null 2>&1; then
    local ahead behind
    ahead=$(sg rev-list --count origin/main..HEAD 2>/dev/null || echo 0)
    behind=$(sg rev-list --count HEAD..origin/main 2>/dev/null || echo 0)
    echo "fm-sync.sh status: ahead=$ahead behind=$behind (vs origin/main)"
  fi
  collect_candidates || true
  printf 'fm-sync.sh status: sync-scope candidates: %s to stage, %s deletion(s), %s excluded local-only\n' "${#CAND_STAGE[@]}" "${#CAND_DELETION_PATH[@]}" "${#CAND_EXCLUDED[@]}"
  if [ "${#CAND_EXCLUDED[@]}" -gt 0 ]; then
    report_path_list "fm-sync.sh status: excluded local-only paths (never staged):" "${CAND_EXCLUDED[@]}"
  fi
  if [ "${#CAND_AMBIGUOUS[@]}" -gt 0 ]; then
    report_path_list "fm-sync.sh status: WARNING unclassified paths would fail push/validate:" "${CAND_AMBIGUOUS[@]}"
  fi
  if [ "${#CAND_CONTENT_BAD[@]}" -gt 0 ]; then
    report_path_list "fm-sync.sh status: WARNING allowed paths with device-specific absolute paths would fail push/validate:" "${CAND_CONTENT_BAD[@]}"
  fi
}

cmd_validate() {
  require_initialized
  ensure_sync_paths
  collect_candidates || true
  if ! assert_candidates_clean; then
    exit 1
  fi
  if ! check_staged_index; then
    report_path_list "error: fm-sync.sh validate: staged paths violate the sync allowlist:" "${STAGED_VIOLATIONS[@]}"
    exit 1
  fi
  printf 'fm-sync.sh validate: ok (allowed candidate(s)=%s, deletion(s)=%s, excluded local-only=%s)\n' "${#CAND_STAGE[@]}" "${#CAND_DELETION_PATH[@]}" "${#CAND_EXCLUDED[@]}"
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
    validate) cmd_validate "$@" ;;
    -h|--help) usage ;;
    *) echo "error: fm-sync.sh: unknown command: $cmd" >&2; usage >&2; exit 1 ;;
  esac
}

main "$@"
