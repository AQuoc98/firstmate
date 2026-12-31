#!/usr/bin/env bash
# Behavior tests for bin/fm-sync.sh: syncing a home's private data/ and
# config/ directories across machines through a dedicated private git
# history, independent of this repo's own .git.
#
# Every fixture below runs against a throwaway "remote" bare repo and one or
# more throwaway "machine" directories under the test's own tmproot, never
# against this checkout's real data/config/.git.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SYNC="$ROOT/bin/fm-sync.sh"
TMP_ROOT=$(fm_test_tmproot fm-sync)
fm_git_identity

remote_at() { printf 'file://%s\n' "$1"; }

seed_machine() {  # <machine-dir> <captain.md content>
  mkdir -p "$1/data" "$1/config" "$1/state" "$1/bin"
  printf 'data/\nconfig/\nstate/\n.env\n' > "$1/.gitignore"
  printf '%s\n' "$2" > "$1/data/captain.md"
  printf 'secret-env-should-never-sync\n' > "$1/.env"
  printf 'secret-state-should-never-sync\n' > "$1/state/junk"
}

# A fresh machine that has cloned the main repo but never run fm-sync.sh
# before: it already carries the tracked .gitignore excluding data/config/
# state/.env, but has no content under any of them yet.
seed_fresh_machine() {  # <machine-dir>
  mkdir -p "$1"
  printf 'data/\nconfig/\nstate/\n.env\n' > "$1/.gitignore"
}

test_init_first_machine_pushes_existing_content() {
  local remote="$TMP_ROOT/t1-remote.git" a="$TMP_ROOT/t1-a"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null ||
    fail "init on a fresh machine with existing data/config should push, not fail"
  [ -d "$a/.fm-sync.git" ] || fail "init should create .fm-sync.git in the machine root"
  git --git-dir="$remote" rev-parse --verify -q refs/heads/main >/dev/null 2>&1 ||
    fail "init should push an initial commit to the remote's main branch"
  pass "fm-sync.sh init: first machine with existing data/config pushes an initial commit"
}

test_init_second_machine_pulls_existing_content() {
  local remote="$TMP_ROOT/t2-remote.git" a="$TMP_ROOT/t2-a" b="$TMP_ROOT/t2-b"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null || fail "setup: init on machine A failed"

  seed_fresh_machine "$b"
  FM_ROOT_OVERRIDE="$b" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null ||
    fail "init on a fresh machine against an already-seeded remote should pull, not fail"
  [ -f "$b/data/captain.md" ] || fail "init should check out data/ from the remote on a fresh machine"
  [ "$(cat "$b/data/captain.md")" = "captain prefs A" ] || fail "pulled content should match the remote's committed content"
  [ ! -e "$b/.env" ] || fail "init must never create .env from the sync history"
  pass "fm-sync.sh init: second machine with no local data/config pulls existing content"
}

test_init_refuses_on_local_conflict() {
  local remote="$TMP_ROOT/t3-remote.git" a="$TMP_ROOT/t3-a" b="$TMP_ROOT/t3-b"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null || fail "setup: init on machine A failed"

  seed_machine "$b" "captain prefs B, never synced yet"
  if FM_ROOT_OVERRIDE="$b" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null 2>&1; then
    fail "init must refuse rather than silently overwrite a machine's own pre-existing data/config"
  fi
  [ "$(cat "$b/data/captain.md")" = "captain prefs B, never synced yet" ] ||
    fail "a refused init must leave the local content untouched"
  pass "fm-sync.sh init: refuses rather than overwriting when local data/config already has unsynced content"
}

test_push_pull_roundtrip() {
  local remote="$TMP_ROOT/t4-remote.git" a="$TMP_ROOT/t4-a" b="$TMP_ROOT/t4-b"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null || fail "setup: init on machine A failed"
  seed_fresh_machine "$b"
  FM_ROOT_OVERRIDE="$b" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null || fail "setup: init on machine B failed"

  printf 'captain prefs A, edited on B\n' > "$b/data/captain.md"
  FM_ROOT_OVERRIDE="$b" bash "$SYNC" push -m "sync: test edit" >/dev/null ||
    fail "push should succeed when local is a clean fast-forward ahead of origin"

  FM_ROOT_OVERRIDE="$a" bash "$SYNC" pull >/dev/null ||
    fail "pull should fast-forward cleanly when origin has moved ahead"
  [ "$(cat "$a/data/captain.md")" = "captain prefs A, edited on B" ] ||
    fail "pull should bring the other machine's pushed edit into the local working tree"
  pass "fm-sync.sh push/pull: an edit on one machine round-trips to another via the shared remote"
}

test_never_touches_env_or_state() {
  local remote="$TMP_ROOT/t5-remote.git" a="$TMP_ROOT/t5-a"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null || fail "setup: init on machine A failed"
  local tracked
  tracked=$(git --git-dir="$a/.fm-sync.git" --work-tree="$a" ls-tree -r --name-only HEAD)
  case "$tracked" in
    *.env*) fail ".env must never be tracked by the sync history" ;;
  esac
  case "$tracked" in
    *state/*) fail "state/ must never be tracked by the sync history" ;;
  esac
  pass "fm-sync.sh: the sync history never tracks .env or state/"
}

test_push_nothing_changed_is_a_noop() {
  local remote="$TMP_ROOT/t6-remote.git" a="$TMP_ROOT/t6-a"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null || fail "setup: init on machine A failed"
  local before after
  before=$(git --git-dir="$a/.fm-sync.git" --work-tree="$a" rev-parse HEAD)
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" push >/dev/null || fail "push with nothing changed should still exit 0"
  after=$(git --git-dir="$a/.fm-sync.git" --work-tree="$a" rev-parse HEAD)
  [ "$before" = "$after" ] || fail "push with nothing changed must not create an empty commit"
  pass "fm-sync.sh push: a no-op push creates no empty commit"
}

test_push_refuses_when_behind() {
  local remote="$TMP_ROOT/t7-remote.git" a="$TMP_ROOT/t7-a" b="$TMP_ROOT/t7-b"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null || fail "setup: init on machine A failed"
  seed_fresh_machine "$b"
  FM_ROOT_OVERRIDE="$b" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null || fail "setup: init on machine B failed"

  printf 'edited on B first\n' > "$b/data/captain.md"
  FM_ROOT_OVERRIDE="$b" bash "$SYNC" push -m "sync: from B" >/dev/null || fail "setup: push from machine B failed"

  printf 'edited on A, unaware of B\n' > "$a/data/captain.md"
  if FM_ROOT_OVERRIDE="$a" bash "$SYNC" push -m "sync: from A" >/dev/null 2>&1; then
    fail "push must refuse when the local branch is behind origin/main"
  fi
  pass "fm-sync.sh push: refuses rather than pushing when local is behind origin"
}

test_device_local_entries_never_enter_sync_history() {
  local remote="$TMP_ROOT/t9-remote.git" a="$TMP_ROOT/t9-a"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  printf '/mnt/c/a/my-wiki\n' > "$a/config/wiki-path.local"
  mkdir -p "$a/data/secrets.local"
  printf 'machine-only\n' > "$a/data/secrets.local/token"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null ||
    fail "setup: init on machine A with device-local entries failed"
  local tracked
  tracked=$(git --git-dir="$a/.fm-sync.git" --work-tree="$a" ls-tree -r --name-only HEAD)
  case "$tracked" in
    *.local*) fail "a *.local file or directory must never enter the sync history: $tracked" ;;
  esac
  [ -f "$a/config/wiki-path.local" ] || fail "init must leave the device-local file on disk"
  pass "fm-sync.sh init: *.local files and directories never enter the sync history"
}

test_device_local_file_does_not_block_init_pull() {
  local remote="$TMP_ROOT/t10-remote.git" a="$TMP_ROOT/t10-a" b="$TMP_ROOT/t10-b"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null || fail "setup: init on machine A failed"

  seed_fresh_machine "$b"
  mkdir -p "$b/config"
  printf '/Users/ken/my-wiki\n' > "$b/config/wiki-path.local"
  FM_ROOT_OVERRIDE="$b" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null ||
    fail "a pre-existing *.local file must not make init treat config/ as conflicting local content"
  [ "$(cat "$b/data/captain.md")" = "captain prefs A" ] ||
    fail "init should still pull the remote's content alongside a pre-existing device-local file"
  [ "$(cat "$b/config/wiki-path.local")" = "/Users/ken/my-wiki" ] ||
    fail "init must leave machine B's own device-local file untouched"
  pass "fm-sync.sh init: a pre-existing *.local file does not block pulling from an already-seeded remote"
}

test_push_ignores_device_local_changes() {
  local remote="$TMP_ROOT/t11-remote.git" a="$TMP_ROOT/t11-a"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null || fail "setup: init on machine A failed"

  printf '/mnt/c/a/my-wiki\n' > "$a/config/wiki-path.local"
  local out
  out=$(FM_ROOT_OVERRIDE="$a" bash "$SYNC" push 2>&1) ||
    fail "push must succeed even when only a device-local file changed"
  assert_contains "$out" "nothing changed" "a device-local-only edit should push as a no-op"
  local tracked
  tracked=$(git --git-dir="$a/.fm-sync.git" --work-tree="$a" ls-tree -r --name-only HEAD)
  case "$tracked" in
    *.local*) fail "push must never commit a *.local file: $tracked" ;;
  esac
  pass "fm-sync.sh push: a device-local-only change stays uncommitted and unpushed"
}

test_pull_refuses_on_uncommitted_local_changes() {
  local remote="$TMP_ROOT/t8-remote.git" a="$TMP_ROOT/t8-a"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null || fail "setup: init on machine A failed"

  printf 'uncommitted local edit\n' > "$a/data/captain.md"
  if FM_ROOT_OVERRIDE="$a" bash "$SYNC" pull >/dev/null 2>&1; then
    fail "pull must refuse rather than discarding an uncommitted local edit"
  fi
  [ "$(cat "$a/data/captain.md")" = "uncommitted local edit" ] ||
    fail "a refused pull must leave the uncommitted local edit untouched"
  pass "fm-sync.sh pull: refuses rather than discarding uncommitted local changes"
}

test_push_excludes_task_artifacts_tws562_scenario() {
  local remote="$TMP_ROOT/t12-remote.git" a="$TMP_ROOT/t12-a"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null || fail "setup: init failed"

  # Task-shaped data that must never enter the sync history: a per-task
  # directory with a brief and dispatch record, task archives, a backlog,
  # another project's brief, and the per-device secondmate registry.
  mkdir -p "$a/data/TWS-562" "$a/data/et-blueprint"
  printf 'Implement TWS-562 client ticket work\n' > "$a/data/TWS-562/brief.md"
  printf '{"task":"TWS-562","status":"off","profile":null}\n' > "$a/data/TWS-562/dispatch-resolution.json"
  printf -- '- [ ] TWS-562 archived task entry\n' > "$a/data/note-archive.md"
  printf 'completed task history\n' > "$a/data/done-archive.md"
  printf -- '- [ ] example task\n' > "$a/data/backlog.md"
  printf 'project brief\n' > "$a/data/et-blueprint/brief.md"
  printf -- '- mate (home: /mnt/c/Users/example/home)\n' > "$a/data/secondmates.md"

  printf 'captain prefs A, edited\n' > "$a/data/captain.md"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" push -m "sync: test edit" >/dev/null ||
    fail "push of an allowed edit alongside excluded task data should succeed"

  local tracked
  tracked=$(git --git-dir="$a/.fm-sync.git" --work-tree="$a" ls-tree -r --name-only HEAD)
  case "$tracked" in
    *TWS-562*) fail "sync history must never track a per-task directory: $tracked" ;;
  esac
  case "$tracked" in
    *note-archive*) fail "sync history must never track the task note archive: $tracked" ;;
  esac
  case "$tracked" in
    *done-archive*) fail "sync history must never track the completed task archive: $tracked" ;;
  esac
  case "$tracked" in
    *backlog*) fail "sync history must never track the task backlog: $tracked" ;;
  esac
  case "$tracked" in
    *et-blueprint*) fail "sync history must never track per-project briefs: $tracked" ;;
  esac
  case "$tracked" in
    *secondmates*) fail "sync history must never track the per-device secondmate registry: $tracked" ;;
  esac
  [ "$(git --git-dir="$a/.fm-sync.git" --work-tree="$a" show HEAD:data/captain.md)" = "captain prefs A, edited" ] ||
    fail "the allowed captain.md edit should be the content that syncs"
  [ -f "$a/data/TWS-562/brief.md" ] || fail "excluded task files must stay on disk untouched"
  [ -f "$a/data/note-archive.md" ] || fail "excluded archive must stay on disk untouched"
  [ "$(cat "$a/data/done-archive.md")" = "completed task history" ] || fail "completed task history must remain local"
  pass "fm-sync.sh push: task artifacts (TWS-562 scenario) are excluded while allowed edits sync"
}

test_tracked_done_archive_cleanup_preserves_local_history() {
  local remote="$TMP_ROOT/t19-remote.git" a="$TMP_ROOT/t19-a"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null || fail "setup: init failed"
  printf 'old completed task\n' > "$a/data/done-archive.md"
  git --git-dir="$a/.fm-sync.git" --work-tree="$a" add -f -- data/done-archive.md
  git --git-dir="$a/.fm-sync.git" --work-tree="$a" commit -q -m "sync: legacy archive"
  git --git-dir="$a/.fm-sync.git" --work-tree="$a" push -q origin main
  printf 'local completed task history\n' > "$a/data/done-archive.md"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" validate >/dev/null || fail "modified tracked archive should be excluded"
  git --git-dir="$a/.fm-sync.git" --work-tree="$a" rm -q --cached -f -- data/done-archive.md
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" push -m "sync: remove legacy archive" >/dev/null ||
    fail "staged archive removal should sync without deleting the local file"
  [ "$(cat "$a/data/done-archive.md")" = "local completed task history" ] ||
    fail "cleanup must preserve the modified local archive"
  if git --git-dir="$remote" cat-file -e main:data/done-archive.md 2>/dev/null; then
    fail "cleanup must remove the archive from the remote tree"
  fi
  pass "fm-sync.sh push: legacy archive cleanup preserves local history"
}

test_init_excludes_task_artifacts() {
  local remote="$TMP_ROOT/t13-remote.git" a="$TMP_ROOT/t13-a"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  mkdir -p "$a/data/TWS-562"
  printf 'task brief\n' > "$a/data/TWS-562/brief.md"
  printf -- '- [ ] task\n' > "$a/data/backlog.md"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null ||
    fail "first-machine init with excluded task data present should still succeed for allowed files"
  local tracked
  tracked=$(git --git-dir="$remote" ls-tree -r --name-only main)
  case "$tracked" in
    *TWS-562*) fail "init must never push a per-task directory: $tracked" ;;
  esac
  case "$tracked" in
    *backlog*) fail "init must never push the task backlog: $tracked" ;;
  esac
  [ -f "$a/data/TWS-562/brief.md" ] || fail "init must leave excluded task files on disk"
  pass "fm-sync.sh init: first machine pushes only allowlisted paths, task artifacts stay local"
}

test_push_rejects_ambiguous_data_file() {
  local remote="$TMP_ROOT/t14-remote.git" a="$TMP_ROOT/t14-a"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null || fail "setup: init failed"

  printf 'mystery content\n' > "$a/data/mystery-new-file.md"
  printf 'captain prefs A, edited\n' > "$a/data/captain.md"
  local before after out
  before=$(git --git-dir="$a/.fm-sync.git" --work-tree="$a" rev-parse HEAD)
  if out=$(FM_ROOT_OVERRIDE="$a" bash "$SYNC" push -m "sync: ambiguous" 2>&1); then
    fail "push must stop rather than guess at an unclassified data file"
  fi
  assert_contains "$out" "data/mystery-new-file.md" "a refused push must name the ambiguous path"
  after=$(git --git-dir="$a/.fm-sync.git" --work-tree="$a" rev-parse HEAD)
  [ "$before" = "$after" ] || fail "a refused push must not create a commit"

  rm "$a/data/mystery-new-file.md"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" push -m "sync: after classification fix" >/dev/null ||
    fail "push should succeed once the ambiguous file is removed"
  pass "fm-sync.sh push: an unclassified top-level data file stops the push and names the path"
}

test_push_rejects_absolute_path_in_allowed_file() {
  local remote="$TMP_ROOT/t15-remote.git" a="$TMP_ROOT/t15-a"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null || fail "setup: init failed"

  printf 'prefs for /Users/example/device-path\n' > "$a/data/captain.md"
  local before after out
  before=$(git --git-dir="$a/.fm-sync.git" --work-tree="$a" rev-parse HEAD)
  if out=$(FM_ROOT_OVERRIDE="$a" bash "$SYNC" push -m "sync: absolute path" 2>&1); then
    fail "push must reject a device-specific absolute path even in an allowed file"
  fi
  assert_contains "$out" "data/captain.md" "a refused push must name the content-blocked path"
  after=$(git --git-dir="$a/.fm-sync.git" --work-tree="$a" rev-parse HEAD)
  [ "$before" = "$after" ] || fail "a content-blocked push must not create a commit"
  pass "fm-sync.sh push: a device-specific absolute path in an allowed file stops the push"
}

test_validate_and_push_reject_manually_staged_forbidden_path() {
  local remote="$TMP_ROOT/t16-remote.git" a="$TMP_ROOT/t16-a"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null || fail "setup: init failed"

  mkdir -p "$a/data/TWS-562"
  printf 'task brief\n' > "$a/data/TWS-562/brief.md"
  git --git-dir="$a/.fm-sync.git" --work-tree="$a" add -f -- data/TWS-562/brief.md

  if FM_ROOT_OVERRIDE="$a" bash "$SYNC" validate >/dev/null 2>&1; then
    fail "validate must reject a manually staged forbidden path"
  fi
  if FM_ROOT_OVERRIDE="$a" bash "$SYNC" push -m "sync: bypass attempt" >/dev/null 2>&1; then
    fail "push must not let a manually staged forbidden path bypass the allowlist"
  fi
  local tracked
  tracked=$(git --git-dir="$a/.fm-sync.git" --work-tree="$a" ls-tree -r --name-only HEAD)
  case "$tracked" in
    *TWS-562*) fail "a bypass attempt must never commit a per-task directory: $tracked" ;;
  esac
  [ -z "$(git --git-dir="$a/.fm-sync.git" --work-tree="$a" diff --cached --name-only)" ] ||
    fail "a refused push must unstage the violating path"
  pass "fm-sync.sh: manually staged task data fails validate and cannot bypass push"
}

test_tracked_forbidden_deletion_syncs_via_push() {
  local remote="$TMP_ROOT/t17-remote.git" a="$TMP_ROOT/t17-a"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null || fail "setup: init failed"

  # Simulate one legacy commit that predates the allowlist by committing a
  # task directory with the raw sync git commands and pushing it directly.
  mkdir -p "$a/data/TWS-562"
  printf 'legacy task brief\n' > "$a/data/TWS-562/brief.md"
  git --git-dir="$a/.fm-sync.git" --work-tree="$a" add -f -- data/TWS-562/brief.md
  git --git-dir="$a/.fm-sync.git" --work-tree="$a" commit -q -m "sync: legacy task data"
  git --git-dir="$a/.fm-sync.git" --work-tree="$a" push -q origin main

  rm "$a/data/TWS-562/brief.md"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" push -m "sync: remove legacy task data" >/dev/null ||
    fail "a deletion of a tracked forbidden path should stage and push as cleanup"
  local tracked
  tracked=$(git --git-dir="$remote" ls-tree -r --name-only main)
  case "$tracked" in
    *TWS-562*) fail "the cleanup push must remove the task directory from the remote tree: $tracked" ;;
  esac
  pass "fm-sync.sh push: deleting tracked legacy task data syncs as a normal cleanup commit"
}

test_memory_archive_is_allowlisted() {
  local remote="$TMP_ROOT/t20-remote.git" a="$TMP_ROOT/t20-a"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null ||
    fail "setup: init failed"

  printf 'durable memory\n' > "$a/data/memory-archive.md"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" push -m "sync: allow memory archive" >/dev/null ||
    fail "push should accept the allowlisted memory archive"
  [ "$(git --git-dir="$remote" show main:data/memory-archive.md)" = "durable memory" ] ||
    fail "push must sync the memory archive to the remote"
  pass "fm-sync.sh push: allowlisted memory archive is synced"
}

test_status_shows_untracked_task_files() {
  local remote="$TMP_ROOT/t18-remote.git" a="$TMP_ROOT/t18-a"
  git init -q --bare -b main "$remote"
  seed_machine "$a" "captain prefs A"
  FM_ROOT_OVERRIDE="$a" bash "$SYNC" init "$(remote_at "$remote")" >/dev/null || fail "setup: init failed"

  local out
  out=$(FM_ROOT_OVERRIDE="$a" bash "$SYNC" status 2>&1) || fail "status should succeed on a clean machine"
  assert_contains "$out" "0 to stage" "a clean tracked tree must report no stage candidates"
  mkdir -p "$a/data/TWS-562"
  printf 'task brief\n' > "$a/data/TWS-562/brief.md"
  out=$(FM_ROOT_OVERRIDE="$a" bash "$SYNC" status 2>&1) || fail "status should succeed with local-only task files present"
  assert_contains "$out" "data/TWS-562/brief.md" "status must show untracked task files instead of hiding them"
  assert_contains "$out" "excluded local-only" "status must label task files as excluded local-only"
  pass "fm-sync.sh status: untracked task files are visible and labelled local-only"
}

fm_test_run \
  test_init_first_machine_pushes_existing_content \
  test_init_second_machine_pulls_existing_content \
  test_init_refuses_on_local_conflict \
  test_push_pull_roundtrip \
  test_never_touches_env_or_state \
  test_push_nothing_changed_is_a_noop \
  test_push_refuses_when_behind \
  test_device_local_entries_never_enter_sync_history \
  test_device_local_file_does_not_block_init_pull \
  test_push_ignores_device_local_changes \
  test_pull_refuses_on_uncommitted_local_changes \
  test_push_excludes_task_artifacts_tws562_scenario \
  test_init_excludes_task_artifacts \
  test_push_rejects_ambiguous_data_file \
  test_push_rejects_absolute_path_in_allowed_file \
  test_validate_and_push_reject_manually_staged_forbidden_path \
  test_tracked_forbidden_deletion_syncs_via_push \
  test_tracked_done_archive_cleanup_preserves_local_history \
  test_memory_archive_is_allowlisted \
  test_status_shows_untracked_task_files
