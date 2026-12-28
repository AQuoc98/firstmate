#!/usr/bin/env bash
# Tests for worker model inheritance (config/model-inherit).
#
# Two surfaces are under test:
#   A) The resolver, bin/fm-harness.sh primary-model. For an OpenCode primary
#      (identified through the same ancestry evidence detect_own uses, faked
#      here through a stubbed ps) it emits "<providerID>/<id>" read from the
#      OpenCode session database. Every miss - a non-opencode primary, a
#      missing OPENCODE_SESSION_ID, a missing session database, an empty row,
#      an unreadable record - prints exactly one reason line on stderr, emits
#      nothing on stdout, and exits 0: a missing model is a normal outcome,
#      never an error and never a substitution.
#   B) The spawn integration in bin/fm-spawn.sh. With config/model-inherit
#      present, a spawn with no explicit --model launches the worker with the
#      resolved model and records it in the task meta; an explicit --model that
#      disagrees with it is refused unless --inherit-override states why, and
#      the stated reason is recorded; an explicit --model equal to the
#      inherited one needs no reason; a resolution miss prints the reason and
#      launches without a model; without the flag nothing changes.
# The claude launches are observed through the same capturing tmux stub the
# other spawn suites use, so no real harness runs.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=/dev/null
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

# This suite drives the primary identity itself, so the ambient markers of
# whichever harness launched it must never leak into a verdict, and the
# ambient session id must never leak into a resolution.
unset CLAUDECODE PI_CODING_AGENT FM_PI_HARNESS GROK_AGENT CURSOR_AGENT CURSOR_INVOKED_AS \
  OPENCODE_SESSION_ID

HARNESS="$ROOT/bin/fm-harness.sh"
TMP_ROOT=$(fm_test_tmproot fm-model-inherit)
BASE_PATH=${FM_TEST_BASE_PATH:-/usr/bin:/bin:/usr/sbin:/sbin}

FIXTURE_MODEL=anthropic/claude-opus-4-6
FIXTURE_ROW=$(printf '{"providerID":"anthropic","id":"claude-opus-4-6"}')

# make_resolver_fakebin <dir> <comm> <row> [sqlite3-missing]
# A fakebin whose ps reports <comm> as the process name the ancestry walk sees
# at hop one, and whose sqlite3 logs its argv to <dir>/sqlite3-args and answers
# every query with <row>. The session database itself is only probed with -f,
# so an empty fixture file stands in for it.
make_resolver_fakebin() {  # <dir> <comm> <row> [no-sqlite3]
  local dir=$1 comm=$2 row=$3 fakebin
  fakebin=$(fm_fakebin "$dir")
  cat > "$fakebin/ps" <<SH
#!/usr/bin/env bash
case "\$*" in
  *ppid=*) printf '%s\n' 1 ;;
  *'-o comm= -p '*) printf '%s\n' '$comm' ;;
  *'-o args= -p '*) printf '%s\n' '$comm' ;;
  *) exec /usr/bin/ps "\$@" 2>/dev/null ;;
esac
SH
  if [ "${4:-}" != no-sqlite3 ]; then
    cat > "$fakebin/sqlite3" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> '$dir/sqlite3-args'
printf '%s\n' '$row'
SH
    chmod +x "$fakebin/sqlite3"
  fi
  chmod +x "$fakebin/ps"
  printf '%s\n' "$fakebin"
}

# run_resolver <fakebin> <home> [session-id] -- runs primary-model with the
# ambient identity markers dropped and a fixture session id, and echoes the
# combined result as "stdout|stderr" with newlines flattened.
run_resolver() {  # <fakebin> <home> [session-id]
  local fakebin=$1 home=$2 sid=${3:-}
  local out err
  out=$(PATH="$fakebin:$BASE_PATH" HOME="$home" OPENCODE_SESSION_ID="$sid" \
    bash "$HARNESS" primary-model 2>"$TMP_ROOT/resolver.err")
  err=$(tr '\n' '~' < "$TMP_ROOT/resolver.err")
  printf '%s|%s' "$out" "$err"
}

# --- A. the resolver --------------------------------------------------------

test_resolver_emits_provider_id_pair() {
  local dir fakebin home got
  dir="$TMP_ROOT/resolver-hit"
  fakebin=$(make_resolver_fakebin "$dir" opencode "$FIXTURE_ROW")
  home="$dir/home"
  mkdir -p "$home/.local/share/opencode"
  : > "$home/.local/share/opencode/opencode.db"
  got=$(run_resolver "$fakebin" "$home" ses_abc)
  assert_contains "$got" "$FIXTURE_MODEL" "resolver should emit the provider/model pair"
  assert_not_contains "$got" "model-inherit:" "a hit must print no reason line"
  pass "primary-model emits <providerID>/<id> for an opencode primary"
}

test_resolver_queries_the_session_by_id() {
  local dir fakebin home got log
  dir="$TMP_ROOT/resolver-query"
  fakebin=$(make_resolver_fakebin "$dir" opencode "$FIXTURE_ROW")
  home="$dir/home"
  mkdir -p "$home/.local/share/opencode"
  : > "$home/.local/share/opencode/opencode.db"
  run_resolver "$fakebin" "$home" "ses_it's-quoted" >/dev/null
  log="$dir/sqlite3-args"
  [ -f "$log" ] || fail "the resolver never invoked sqlite3"
  assert_grep "session_v2" "$log" "the query should target the session_v2 table"
  assert_grep "ses_it''s-quoted" "$log" "a session id containing a quote should be escaped, not break the query"
  assert_not_contains "$(tr -d '~' < "$TMP_ROOT/resolver.err")" "error" "an escaped query must not surface a sqlite error"
  pass "primary-model looks the session up in session_v2 by its escaped id"
}

test_resolver_non_opencode_primary_prints_one_reason() {
  local dir fakebin home got
  dir="$TMP_ROOT/resolver-non-oc"
  fakebin=$(make_resolver_fakebin "$dir" bash "$FIXTURE_ROW")
  home="$dir/home"
  mkdir -p "$home/.local/share/opencode"
  : > "$home/.local/share/opencode/opencode.db"
  got=$(run_resolver "$fakebin" "$home" ses_abc)
  case "$got" in
    "|model-inherit:"*"not opencode"*) : ;;
    *) fail "a non-opencode primary should print one not-opencode reason and no model"$'\n'"got: $got" ;;
  esac
  pass "a non-opencode primary resolves to nothing with one reason line"
}

test_resolver_missing_session_id_prints_one_reason() {
  local dir fakebin home got
  dir="$TMP_ROOT/resolver-no-sid"
  fakebin=$(make_resolver_fakebin "$dir" opencode "$FIXTURE_ROW")
  home="$dir/home"
  mkdir -p "$home/.local/share/opencode"
  : > "$home/.local/share/opencode/opencode.db"
  got=$(run_resolver "$fakebin" "$home" "")
  case "$got" in
    "|model-inherit:"*"OPENCODE_SESSION_ID is not set"*) : ;;
    *) fail "a missing session id should print one reason and no model"$'\n'"got: $got" ;;
  esac
  [ ! -f "$dir/sqlite3-args" ] || fail "the resolver should stop before the database without a session id"
  pass "a missing OPENCODE_SESSION_ID resolves to nothing with one reason line"
}

test_resolver_missing_database_prints_one_reason() {
  local dir fakebin home got
  dir="$TMP_ROOT/resolver-no-db"
  fakebin=$(make_resolver_fakebin "$dir" opencode "$FIXTURE_ROW")
  home="$dir/home"
  mkdir -p "$home"
  got=$(run_resolver "$fakebin" "$home" ses_abc)
  case "$got" in
    "|model-inherit:"*"session database"*"missing"*) : ;;
    *) fail "a missing session database should print one reason and no model"$'\n'"got: $got" ;;
  esac
  [ ! -f "$dir/sqlite3-args" ] || fail "the resolver should stop before sqlite3 when the database is absent"
  pass "a missing session database resolves to nothing with one reason line"
}

test_resolver_unreadable_record_prints_one_reason() {
  local dir fakebin home got
  dir="$TMP_ROOT/resolver-bad-row"
  fakebin=$(make_resolver_fakebin "$dir" opencode '{"providerID":123}')
  home="$dir/home"
  mkdir -p "$home/.local/share/opencode"
  : > "$home/.local/share/opencode/opencode.db"
  got=$(run_resolver "$fakebin" "$home" ses_abc)
  case "$got" in
    "|model-inherit:"*"not a readable provider/model pair"*) : ;;
    *) fail "an unreadable record should print one reason and no model"$'\n'"got: $got" ;;
  esac
  pass "an unreadable session record resolves to nothing with one reason line"
}

test_resolver_empty_row_prints_one_reason() {
  local dir fakebin home got
  dir="$TMP_ROOT/resolver-empty-row"
  fakebin=$(make_resolver_fakebin "$dir" opencode '')
  home="$dir/home"
  mkdir -p "$home/.local/share/opencode"
  : > "$home/.local/share/opencode/opencode.db"
  got=$(run_resolver "$fakebin" "$home" ses_abc)
  case "$got" in
    "|model-inherit:"*"no recorded model"*) : ;;
    *) fail "an empty row should print one reason and no model"$'\n'"got: $got" ;;
  esac
  pass "a session with no recorded model resolves to nothing with one reason line"
}

# --- B. the spawn integration -----------------------------------------------

# make_spawn_fakebin_for_inherit <dir>: the shared spawn stubs (capturing tmux,
# no-op treehouse, timeout, pi probes, node for trust registration) plus the ps
# and sqlite3 stubs the resolver needs. The ps stub answers opencode so the
# resolver's ancestry walk finds an OpenCode primary inside the spawn world.
make_spawn_fakebin_for_inherit() {  # <dir>
  local dir=$1 fakebin
  fakebin=$(fm_test_make_spawn_fakebin "$dir")
  cat > "$fakebin/timeout" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = -k ]; then shift 2; fi
shift
exec "$@"
SH
  cat > "$fakebin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *ppid=*) printf '%s\n' 1 ;;
  *'-o comm= -p '*) printf '%s\n' opencode ;;
  *'-o args= -p '*) printf '%s\n' opencode ;;
  *) exec /usr/bin/ps "$@" 2>/dev/null ;;
esac
SH
  cat > "$fakebin/sqlite3" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> '$dir/sqlite3-args'
printf '%s\n' '${FIXTURE_ROW}'
SH
  chmod +x "$fakebin/timeout" "$fakebin/ps" "$fakebin/sqlite3"
  printf '%s\n' "$fakebin"
}

# make_inherit_case <name> [<id> ...]: a spawn world with a claude crew
# harness, a project worktree, and a brief per id. Also pre-creates the throwaway
# spawn HOME's OpenCode session-database path. Echoes the | record the other
# spawn suites parse.
make_inherit_case() {  # <name> [<id> ...]
  local name=$1 case_dir home proj wt fakebin launchlog id
  shift
  case_dir="$TMP_ROOT/$name"
  home="$case_dir/home"
  proj="$case_dir/project"
  wt="$case_dir/wt"
  launchlog="$case_dir/launch.log"
  fakebin=$(make_spawn_fakebin_for_inherit "$case_dir/fake")
  fm_test_spawn_home "$home" claude
  fm_git_worktree "$proj" "$wt" "wt-$name"
  for id in "$@"; do
    fm_test_spawn_brief "$home" "$id"
  done
  mkdir -p "$home/user-home/.local/share/opencode"
  : > "$home/user-home/.local/share/opencode/opencode.db"
  printf '%s\n' "$case_dir|$home|$proj|$wt|$fakebin|$launchlog"
}

# run_inherit_spawn [-] <home> <wt> <fakebin> <launchlog> [args...]: runs the
# spawn with OPENCODE_SESSION_ID scrubbed ("-") or set to a fixture value, so
# no case depends on the harness that launched this suite.
run_inherit_spawn() {  # <session-id|-> <home> <wt> <fakebin> <launchlog> [args...]
  local sid=$1 home=$2 wt=$3 fakebin=$4 launchlog=$5 rc=0
  shift 5
  : > "$launchlog"
  rm -f "$fakebin/../sqlite3-args"
  if [ "$sid" = - ]; then
    unset OPENCODE_SESSION_ID
  else
    export OPENCODE_SESSION_ID=$sid
  fi
  CLAUDE_CONFIG_DIR='' FM_FAKE_LAUNCH_LOG="$launchlog" GROK_HOME="$home/grok-home" \
    fm_test_run_spawn "$home" "$wt" "$fakebin" "$@" || rc=$?
  unset OPENCODE_SESSION_ID
  return "$rc"
}

read_inherit_case() {  # <record-var>
  IFS='|' read -r CASE_DIR HOME_DIR PROJ_DIR WT_DIR FAKEBIN_DIR LAUNCH_LOG <<EOF
$1
EOF
}

test_spawn_with_flag_launches_the_inherited_model() {
  local rec id out status launch meta
  id=inherit-hit
  rec=$(make_inherit_case inherit-hit "$id")
  read_inherit_case "$rec"
  printf '%s\n' inherit > "$HOME_DIR/config/model-inherit"
  out=$(run_inherit_spawn ses_abc "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id" "$PROJ_DIR" --mode no-mistakes --yolo off)
  status=$?
  expect_code 0 "$status" "spawn with the inherit flag should succeed"$'\n'"$out"
  launch=$(fm_test_launch_unframe "$(cat "$LAUNCH_LOG")")
  assert_contains "$launch" "--model '$FIXTURE_MODEL'" \
    "the launch should carry the resolved primary model"
  meta="$HOME_DIR/state/$id.meta"
  assert_grep "model=$FIXTURE_MODEL" "$meta" "the task meta should record the inherited model"
  pass "a flagged spawn with no --model launches and records the inherited primary model"
}

test_spawn_explicit_model_without_reason_is_refused() {
  local rec id out status
  id=inherit-pin-refused
  rec=$(make_inherit_case inherit-pin-refused "$id")
  read_inherit_case "$rec"
  printf '%s\n' inherit > "$HOME_DIR/config/model-inherit"
  out=$(run_inherit_spawn ses_abc "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id" "$PROJ_DIR" --mode no-mistakes --yolo off --model sonnet)
  status=$?
  expect_code 1 "$status" "an explicit --model against model-inherit must be refused without a reason"$'\n'"$out"
  assert_contains "$out" "config/model-inherit" "the refusal should name the inheritance flag"
  assert_contains "$out" "sonnet" "the refusal should name the explicit model that was passed"
  assert_contains "$out" "$FIXTURE_MODEL" "the refusal should name the inherited model it would have used"
  assert_contains "$out" "--inherit-override" "the refusal should name the reason flag"
  [ ! -s "$LAUNCH_LOG" ] || fail "a refused pin must not launch anything"
  [ ! -f "$HOME_DIR/state/$id.meta" ] || fail "a refused pin must not write task metadata"
  pass "an explicit --model against model-inherit is refused and names both models"
}

test_spawn_explicit_model_with_reason_pins_and_records_it() {
  local rec id out status launch meta reason
  id=inherit-pin-reason
  reason='captain pinned sonnet for this compatibility task'
  rec=$(make_inherit_case inherit-pin-reason "$id")
  read_inherit_case "$rec"
  printf '%s\n' inherit > "$HOME_DIR/config/model-inherit"
  out=$(run_inherit_spawn ses_abc "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id" "$PROJ_DIR" --mode no-mistakes --yolo off --model sonnet --inherit-override "$reason")
  status=$?
  expect_code 0 "$status" "an explicit --model with a stated reason should launch"$'\n'"$out"
  launch=$(fm_test_launch_unframe "$(cat "$LAUNCH_LOG")")
  assert_contains "$launch" "--model 'sonnet'" "the deliberate pin should reach the launch"
  assert_not_contains "$launch" "$FIXTURE_MODEL" "the inherited model must not appear"
  meta="$HOME_DIR/state/$id.meta"
  assert_grep "model=sonnet" "$meta" "the task meta should record the deliberate pin"
  assert_grep "inherit_override=$reason" "$meta" "the task meta should record the stated reason"
  pass "a deliberate --model pin with --inherit-override launches and records its reason"
}

test_spawn_explicit_inherited_model_needs_no_reason() {
  local rec id out status launch meta
  id=inherit-same
  rec=$(make_inherit_case inherit-same "$id")
  read_inherit_case "$rec"
  printf '%s\n' inherit > "$HOME_DIR/config/model-inherit"
  out=$(run_inherit_spawn ses_abc "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id" "$PROJ_DIR" --mode no-mistakes --yolo off --model "$FIXTURE_MODEL")
  status=$?
  expect_code 0 "$status" "an explicit model equal to the inherited one needs no reason"$'\n'"$out"
  launch=$(fm_test_launch_unframe "$(cat "$LAUNCH_LOG")")
  assert_contains "$launch" "--model '$FIXTURE_MODEL'" "the matching model should reach the launch"
  meta="$HOME_DIR/state/$id.meta"
  assert_grep "model=$FIXTURE_MODEL" "$meta" "the task meta should record the model"
  assert_no_grep "inherit_override=" "$meta" "a matching value is not a pin and needs no recorded reason"
  pass "an explicit model equal to the inherited one launches without a reason"
}

test_spawn_unresolved_model_notices_and_launches_without_one() {
  local rec id out status launch meta err
  id=inherit-miss
  rec=$(make_inherit_case inherit-miss "$id")
  read_inherit_case "$rec"
  printf '%s\n' inherit > "$HOME_DIR/config/model-inherit"
  out=$(run_inherit_spawn - "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id" "$PROJ_DIR" --mode no-mistakes --yolo off)
  status=$?
  expect_code 0 "$status" "a resolution miss must not fail the spawn"$'\n'"$out"
  assert_contains "$out" "model-inherit:" "the miss should print its one-line reason"
  assert_contains "$out" "OPENCODE_SESSION_ID is not set" "the reason should name the concrete miss"
  launch=$(fm_test_launch_unframe "$(cat "$LAUNCH_LOG")")
  assert_not_contains "$launch" "--model" "a miss must launch without a model, never a substitute"
  meta="$HOME_DIR/state/$id.meta"
  assert_grep "model=default" "$meta" "the task meta should keep the default model"
  pass "an unresolved primary model prints its reason and launches without a model"
}

test_spawn_without_flag_keeps_the_default_launch() {
  local rec id out status launch meta
  id=inherit-off
  rec=$(make_inherit_case inherit-off "$id")
  read_inherit_case "$rec"
  out=$(run_inherit_spawn ses_abc "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id" "$PROJ_DIR" --mode no-mistakes --yolo off)
  status=$?
  expect_code 0 "$status" "spawn without the flag should succeed"$'\n'"$out"
  launch=$(fm_test_launch_unframe "$(cat "$LAUNCH_LOG")")
  assert_not_contains "$launch" "--model" "no flag and no explicit model must launch without one"
  meta="$HOME_DIR/state/$id.meta"
  assert_grep "model=default" "$meta" "the task meta should keep the default model"
  [ ! -f "$CASE_DIR/fake/../sqlite3-args" ] \
    || fail "the resolver must not be consulted without the flag"
  pass "without the flag a spawn keeps the pre-existing no-model launch"
}

fm_test_run \
  test_resolver_emits_provider_id_pair \
  test_resolver_queries_the_session_by_id \
  test_resolver_non_opencode_primary_prints_one_reason \
  test_resolver_missing_session_id_prints_one_reason \
  test_resolver_missing_database_prints_one_reason \
  test_resolver_unreadable_record_prints_one_reason \
  test_resolver_empty_row_prints_one_reason \
  test_spawn_with_flag_launches_the_inherited_model \
  test_spawn_explicit_model_without_reason_is_refused \
  test_spawn_explicit_model_with_reason_pins_and_records_it \
  test_spawn_explicit_inherited_model_needs_no_reason \
  test_spawn_unresolved_model_notices_and_launches_without_one \
  test_spawn_without_flag_keeps_the_default_launch

echo "# all fm-model-inherit tests passed"
