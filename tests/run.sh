#!/usr/bin/env bash
# autopilot-git hook tests. Pure bash (3.2 ok), no jq. Usage: bash tests/run.sh
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT
FAILFLAG="$TMP_ROOT/.failed"
OUT=""; RC=0

fail() { echo "    $1" >&2; : > "$FAILFLAG"; }

# mkrepo [--no-commit]: new isolated temp repo, cd into it (call inside a case, not in $(...))
mkrepo() {
  local d; d="$(mktemp -d "$TMP_ROOT/case.XXXXXX")"
  cd "$d" || exit 1
  git -c init.defaultBranch=main init -q .
  git config user.name t; git config user.email t@example.com
  git config init.defaultBranch main; git config commit.gpgsign false
  if [ "$1" != "--no-commit" ]; then
    echo hi > README.md; git add README.md; git commit -q -m init
  fi
}
feature() { git switch -q -c feat; }
disable() { git config autopilot.enabled false; }

json_esc() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }
pre_json() { printf '{"session_id":"t","hook_event_name":"PreToolUse","tool_name":"Bash","cwd":"%s","tool_input":{"command":"%s"}}' "$PWD" "$(json_esc "$1")"; }
stop_json() { printf '{"session_id":"t","hook_event_name":"Stop","cwd":"%s","stop_hook_active":%s}' "${2:-$PWD}" "${1:-false}"; }
start_json() { printf '{"session_id":"t","hook_event_name":"SessionStart","cwd":"%s","source":"startup"}' "${1:-$PWD}"; }

# run_hook <script> <json>: sets OUT (stdout) and RC; a non-zero exit (e.g. missing script) fails the case
run_hook() {
  OUT="$(printf '%s' "$2" | bash "$ROOT/scripts/$1.sh" 2>"$TMP_ROOT/stderr")"; RC=$?
  [ "$RC" -eq 0 ] || fail "$1 exited $RC: $(head -c 200 "$TMP_ROOT/stderr")"
}

assert_contains()     { printf '%s' "$OUT" | grep -qF -- "$1" || fail "expected output to contain: $1"; }
assert_matches()      { printf '%s' "$OUT" | grep -Eiq -- "$1" || fail "expected output to match: $1"; }
assert_not_contains() { printf '%s' "$OUT" | grep -qF -- "$1" && fail "output must not contain: $1"; return 0; }
assert_empty()        { [ -z "$OUT" ] || fail "expected empty output, got: $(printf '%s' "$OUT" | head -c 200)"; }

PASSN=0; FAILN=0
run_case() {
  rm -f "$FAILFLAG"
  ( "$1" )
  if [ -e "$FAILFLAG" ]; then FAILN=$((FAILN+1)); echo "FAIL $1"; else PASSN=$((PASSN+1)); echo "PASS $1"; fi
}

# Fake secret built at runtime; body never appears whole in this file.
KEY_BODY="Zq9XZq9XZq9XZq9XZq9XZq9XZq9XZq9XZq9XZq9X"
fake_key() { printf '%s%s%s' "sk-" "ant-" "$KEY_BODY"; }

# ---------- session_start ----------
t_ss_non_repo() { local d; d="$(mktemp -d "$TMP_ROOT/case.XXXXXX")"; cd "$d"
  run_hook session-start "$(start_json)"; assert_contains additionalContext; assert_contains "git init"; }
t_ss_home_silent() { cd "$TMP_ROOT"; run_hook session-start "$(start_json "$HOME")"; assert_empty; }
t_ss_repo_default_branch() { mkrepo; run_hook session-start "$(start_json)"; assert_contains additionalContext; assert_contains main; }
t_ss_custom_default_branch() { mkrepo --no-commit; git config init.defaultBranch trunk; git symbolic-ref HEAD refs/heads/trunk
  echo hi > a; git add a; git commit -q -m init
  run_hook session-start "$(start_json)"; assert_contains trunk; }
t_ss_mid_merge() { mkrepo; echo base > f; git add f; git commit -q -m f
  git switch -q -c other; echo A > f; git commit -qam a
  git switch -q main; echo B > f; git commit -qam b
  git merge other >/dev/null 2>&1
  [ -e "$(git rev-parse --git-dir)/MERGE_HEAD" ] || fail "setup: merge not in progress"
  run_hook session-start "$(start_json)"; assert_contains additionalContext; assert_contains MERGE; }
t_ss_disabled() { mkrepo; disable; run_hook session-start "$(start_json)"; assert_empty; }

# ---------- stop ----------
t_stop_active_flag() { mkrepo; seq 60 >> README.md; run_hook stop "$(stop_json true)"; assert_empty; }
t_stop_49_lines() { mkrepo; seq 49 >> README.md; run_hook stop "$(stop_json)"; assert_empty; }
t_stop_50_lines() { mkrepo; seq 50 >> README.md; run_hook stop "$(stop_json)"; assert_contains '"decision":"block"'; }
t_stop_same_again() { mkrepo; seq 50 >> README.md
  run_hook stop "$(stop_json)"; assert_contains '"decision":"block"'
  run_hook stop "$(stop_json)"; assert_empty; }
t_stop_plus_50_more() { mkrepo; seq 50 >> README.md
  run_hook stop "$(stop_json)"; run_hook stop "$(stop_json)"
  seq 50 > more.txt
  run_hook stop "$(stop_json)"; assert_contains '"decision":"block"'; }
t_stop_untracked_60() { mkrepo; seq 60 > new.txt; run_hook stop "$(stop_json)"; assert_contains '"decision":"block"'; }
t_stop_clean_removes_state() { mkrepo; local s; s="$(git rev-parse --absolute-git-dir)/autopilot"
  mkdir -p "$s"; echo 50 > "$s/last-nudge"
  run_hook stop "$(stop_json)"; assert_empty
  [ ! -e "$s/last-nudge" ] || fail "state file not removed"; }
t_stop_no_head_staged_60() { mkrepo --no-commit; seq 60 > f.txt; git add f.txt
  run_hook stop "$(stop_json)"; assert_contains '"decision":"block"'; }
t_stop_worktree_state() { mkrepo; local d="$PWD"; git worktree add -q -b wt "$d/wt" 2>/dev/null; cd "$d/wt" || fail "worktree add failed"
  seq 60 > new.txt; run_hook stop "$(stop_json)"; assert_contains '"decision":"block"'
  [ -f "$(git rev-parse --absolute-git-dir)/autopilot/last-nudge" ] || fail "no state under git-dir of worktree"; }
t_stop_disabled() { mkrepo; disable; seq 60 > new.txt; run_hook stop "$(stop_json)"; assert_empty; }

# ---------- pre_bash ----------
t_pb_commit_on_default() { mkrepo; run_hook pre-bash "$(pre_json 'git commit -m x')"
  assert_contains '"permissionDecision":"deny"'; assert_contains 'git switch -c'; }
t_pb_commit_on_feature() { mkrepo; feature; run_hook pre-bash "$(pre_json 'git commit -m x')"; assert_empty; }
t_pb_first_commit_no_head() { mkrepo --no-commit; echo hi > a; git add a; run_hook pre-bash "$(pre_json 'git commit -m x')"; assert_empty; }
t_pb_env_untracked() { mkrepo; feature; echo FOO=bar > .env; run_hook pre-bash "$(pre_json 'git commit -m x')"
  assert_contains '"permissionDecision":"deny"'; assert_contains .env; }
t_pb_env_example_ok() { mkrepo; feature; echo FOO=bar > .env.example; run_hook pre-bash "$(pre_json 'git commit -m x')"; assert_empty; }
t_pb_secret_content() { mkrepo; feature; echo "k=$(fake_key)" > conf.txt; run_hook pre-bash "$(pre_json 'git commit -m x')"
  assert_contains '"permissionDecision":"deny"'; assert_contains conf.txt; assert_not_contains "$KEY_BODY"; }
t_pb_secret_chained_add() { mkrepo; feature; echo "k=$(fake_key)" > conf.txt; run_hook pre-bash "$(pre_json 'git add . && git commit -m x')"
  assert_contains '"permissionDecision":"deny"'; assert_not_contains "$KEY_BODY"; }
t_pb_secret_staged_no_head() { mkrepo --no-commit; echo "k=$(fake_key)" > conf.txt; git add conf.txt
  run_hook pre-bash "$(pre_json 'git commit -m x')"; assert_contains '"permissionDecision":"deny"'; assert_not_contains "$KEY_BODY"; }
t_pb_sk_in_words_ok() { mkrepo; feature; printf 'task-runner\ndisk-usage\n' > notes.txt; run_hook pre-bash "$(pre_json 'git commit -m x')"; assert_empty; }
t_pb_push_force() { mkrepo; run_hook pre-bash "$(pre_json 'git push --force origin main')"; assert_contains '"permissionDecision":"deny"'; }
t_pb_push_f() { mkrepo; run_hook pre-bash "$(pre_json 'git push -f')"; assert_contains '"permissionDecision":"deny"'; }
t_pb_push_force_with_lease() { mkrepo; run_hook pre-bash "$(pre_json 'git push --force-with-lease')"; assert_contains '"permissionDecision":"deny"'; }
t_pb_f_in_commit_msg() { mkrepo; feature; run_hook pre-bash "$(pre_json 'git commit -m "fix -f flag"')"; assert_empty; }
t_pb_rm_f_then_push() { mkrepo; feature; run_hook pre-bash "$(pre_json 'rm -f x && git push origin feat')"; assert_empty; }
t_pb_reset_hard() { mkrepo; run_hook pre-bash "$(pre_json 'git reset --hard HEAD~1')"
  assert_contains '"permissionDecision":"deny"'; assert_matches 'time[- ]machine'; }
t_pb_clean_fd() { mkrepo; run_hook pre-bash "$(pre_json 'git clean -fd')"
  assert_contains '"permissionDecision":"deny"'; assert_matches 'time[- ]machine'; }
t_pb_git_status() { mkrepo; run_hook pre-bash "$(pre_json 'git status')"; assert_empty; }
t_pb_disabled() { mkrepo; feature; disable; echo FOO=bar > .env; run_hook pre-bash "$(pre_json 'git commit -m x')"; assert_empty; }
t_pb_subdir_cwd() { mkrepo; feature; echo FOO=bar > .env; mkdir sub; cd sub
  run_hook pre-bash "$(pre_json 'git commit -m x')"; assert_contains '"permissionDecision":"deny"'; }
t_pb_commit_during_merge_ok() { mkrepo; feature; echo a > README.md; git commit -qam a; git switch -q main
  echo b > README.md; git commit -qam b; git merge feat >/dev/null 2>&1; [ -f .git/MERGE_HEAD ] || fail "setup: no merge in progress"
  echo merged > README.md; git add README.md; run_hook pre-bash "$(pre_json 'git commit --no-edit')"; assert_empty; }

for c in \
  t_ss_non_repo t_ss_home_silent t_ss_repo_default_branch t_ss_custom_default_branch t_ss_mid_merge t_ss_disabled \
  t_stop_active_flag t_stop_49_lines t_stop_50_lines t_stop_same_again t_stop_plus_50_more t_stop_untracked_60 \
  t_stop_clean_removes_state t_stop_no_head_staged_60 t_stop_worktree_state t_stop_disabled \
  t_pb_commit_on_default t_pb_commit_on_feature t_pb_first_commit_no_head t_pb_env_untracked t_pb_env_example_ok \
  t_pb_secret_content t_pb_secret_chained_add t_pb_secret_staged_no_head t_pb_sk_in_words_ok \
  t_pb_push_force t_pb_push_f t_pb_push_force_with_lease t_pb_f_in_commit_msg t_pb_rm_f_then_push \
  t_pb_reset_hard t_pb_clean_fd t_pb_git_status t_pb_disabled t_pb_subdir_cwd t_pb_commit_during_merge_ok
do run_case "$c"; done

echo "Summary: $PASSN passed, $FAILN failed, $((PASSN+FAILN)) total"
[ "$FAILN" -eq 0 ]
