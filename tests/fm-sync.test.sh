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
  test_pull_refuses_on_uncommitted_local_changes
