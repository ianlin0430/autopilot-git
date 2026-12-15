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

# ---------- regression (reviewer findings) ----------
deny() { assert_contains '"permissionDecision":"deny"'; }
t_pb_cd_into_repo() { mkrepo; feature; local r="$PWD" p; p="$(mktemp -d "$TMP_ROOT/par.XXXXXX")"; mv "$r" "$p/myapp"; cd "$p" || exit 1
  echo "k=$(fake_key)" > myapp/s.txt
  run_hook pre-bash "$(pre_json 'cd myapp && git add -A && git commit -m x')"; deny; assert_not_contains "$KEY_BODY"; }
t_pb_git_C_other_repo() { mkrepo; feature; echo ok > t.txt; git add t.txt; git commit -q -m t; echo "k=$(fake_key)" > t.txt
  local r="$PWD" p; p="$(mktemp -d "$TMP_ROOT/par.XXXXXX")"; mv "$r" "$p/other"; cd "$p" || exit 1
  run_hook pre-bash "$(pre_json 'git -C other commit -am x')"; deny; assert_not_contains "$KEY_BODY"; }
t_pb_sh_c_commit() { mkrepo; feature; echo "k=$(fake_key)" > s.txt
  run_hook pre-bash "$(pre_json 'sh -c "git add -A && git commit -m x"')"; deny; }
t_pb_git_c_option_commit() { mkrepo; feature; echo "k=$(fake_key)" > s.txt; git add s.txt
  run_hook pre-bash "$(pre_json 'git -c user.name="A B" -c user.email=x commit -am x')"; deny; }
t_pb_env_prefix_commit() { mkrepo; feature; echo "k=$(fake_key)" > s.txt; git add s.txt
  run_hook pre-bash "$(pre_json 'env FOO=1 git commit -am x')"; deny; }
t_pb_sh_c_push_f() { mkrepo; feature; run_hook pre-bash "$(pre_json 'sh -c "git push -f"')"; deny; }
t_pb_push_plus_refspec() { mkrepo; feature; run_hook pre-bash "$(pre_json 'git push origin +main')"; deny; }
t_pb_unknown_default_branch_ok() { local d; d="$(mktemp -d "$TMP_ROOT/case.XXXXXX")"; cd "$d" || exit 1
  git -c init.defaultBranch=trunk init -q .; git config user.name t; git config user.email t@example.com; git config commit.gpgsign false
  echo hi > a; git add a; git commit -q -m init; git switch -q -c feat; echo more >> a
  run_hook pre-bash "$(pre_json 'git commit -am x')"; assert_empty; }
t_pb_dash_filename() { mkrepo; feature; : > ./-; echo "k=$(fake_key)" > z.js
  run_hook pre-bash "$(pre_json 'git add -A && git commit -m x')"; deny; }
t_pb_staged_then_removed() { mkrepo; feature; echo "k=$(fake_key)" > app.js; git add app.js; echo clean > app.js
  run_hook pre-bash "$(pre_json 'git commit -m x')"; deny; }
t_pb_json_control_char() { mkrepo; feature; : > "$(printf '.env\033x')"
  run_hook pre-bash "$(pre_json 'git commit -m x')"; deny
  printf '%s' "$OUT" | python3 -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null || fail "output is not valid JSON"; }
t_stop_partial_commit_rebaselines() { mkrepo; seq 300 > a.txt; seq 60 > b.txt
  run_hook stop "$(stop_json)"; assert_contains '"decision":"block"'
  git add a.txt; git commit -q -m a
  run_hook stop "$(stop_json)"; assert_empty
  seq 120 > b.txt
  run_hook stop "$(stop_json)"; assert_contains '"decision":"block"'; }
t_stop_many_untracked_fast() { mkrepo; feature; local i=0 t0 t1
  mkdir many; while [ $i -lt 3000 ]; do printf 'x\n' > "many/f$i.txt"; i=$((i+1)); done
  t0=$(date +%s); run_hook stop "$(stop_json)"; t1=$(date +%s)
  [ $((t1-t0)) -lt 5 ] || fail "stop took $((t1-t0))s on 3000 untracked files"
  t0=$(date +%s); run_hook pre-bash "$(pre_json 'git commit -m x')"; t1=$(date +%s)
  [ $((t1-t0)) -lt 5 ] || fail "pre-bash took $((t1-t0))s on 3000 untracked files"; }
t_pb_no_git_fast() { mkrepo; local body t0 t1 j
  body="$(seq 2000 | sed 's/$/\\n/' | tr -d '\n')"
  j='{"session_id":"t","hook_event_name":"PreToolUse","tool_name":"Bash","cwd":"'"$PWD"'","tool_input":{"command":"cat > f.txt <<'"'EOF'"'\n'"$body"'EOF"}}'
  t0=$(date +%s); run_hook pre-bash "$j"; t1=$(date +%s)
  assert_empty; [ $((t1-t0)) -lt 2 ] || fail "pre-bash took $((t1-t0))s on 2000-line heredoc"; }


# gitleaks stub: flags stdin containing LEAKME (stands in for a real gitleaks finding)
gl_stub() { mkdir -p "$TMP_ROOT/glbin"; printf '#!/bin/sh\ngrep -q LEAKME && exit 99; exit 0\n' > "$TMP_ROOT/glbin/gitleaks"; chmod +x "$TMP_ROOT/glbin/gitleaks"; }
t_pb_gitleaks_hit() { mkrepo; feature; echo "token=LEAKME" > conf.txt; gl_stub
  PATH="$TMP_ROOT/glbin:$PATH" run_hook pre-bash "$(pre_json 'git add . && git commit -m x')"; assert_contains '"permissionDecision":"deny"'; assert_not_contains LEAKME; }
t_pb_gitleaks_clean() { mkrepo; feature; echo "token=fine" > conf.txt; gl_stub
  PATH="$TMP_ROOT/glbin:$PATH" run_hook pre-bash "$(pre_json 'git add . && git commit -m x')"; assert_empty; }

# ---------- regression (review-fixes-2) ----------
t_pb_cd_subst_toplevel() { mkrepo; feature; echo "k=$(fake_key)" > s.txt
  run_hook pre-bash "$(pre_json 'cd "$(git rev-parse --show-toplevel)" && git add -A && git commit -m x')"
  deny; assert_not_contains "$KEY_BODY"; }
t_pb_cd_var_path() { mkrepo; feature; echo ok > s.txt; git add s.txt; git commit -q -m s; echo "k=$(fake_key)" > s.txt
  run_hook pre-bash "$(pre_json 'cd "$PWD" && git commit -am x')"
  deny; assert_not_contains "$KEY_BODY"; }
t_pb_git_C_tilde_force() { mkrepo
  run_hook pre-bash "$(pre_json 'git -C ~/nowhere push --force')"; deny; }
t_pb_heredoc_apostrophe() { mkrepo; feature; echo "k=$(fake_key)" > s.txt
  local j
  j='{"session_id":"t","hook_event_name":"PreToolUse","tool_name":"Bash","cwd":"'"$PWD"'","tool_input":{"command":"cat > n.md <<'\''EOF'\''\nIt'\''s done\nEOF\ngit add -A && git commit -m x"}}'
  run_hook pre-bash "$j"; deny; assert_not_contains "$KEY_BODY"; }
t_pb_heredoc_text_no_false_deny() { mkrepo; feature
  local j
  j='{"session_id":"t","hook_event_name":"PreToolUse","tool_name":"Bash","cwd":"'"$PWD"'","tool_input":{"command":"cat > doc.md <<'\''EOF'\''\nnever run git push --force\nEOF"}}'
  run_hook pre-bash "$j"; assert_empty; }
t_pb_if_cd_commit() { mkrepo; feature; local r="$PWD" p; p="$(mktemp -d "$TMP_ROOT/par.XXXXXX")"; mv "$r" "$p/G"; cd "$p" || exit 1
  echo "k=$(fake_key)" > G/s.txt
  run_hook pre-bash "$(pre_json 'if cd G; then git add -A && git commit -m x; fi')"; deny; assert_not_contains "$KEY_BODY"; }
t_pb_dquote_subst_push() { mkrepo
  run_hook pre-bash "$(pre_json 'out="$(git push --force 2>&1)"')"; deny; }
t_pb_rm_committed_env_ok() { mkrepo; feature; echo FOO=bar > .env; git add -f .env; git commit -q -m "add env"
  git rm -q --cached .env
  run_hook pre-bash "$(pre_json 'git commit -m "stop tracking env"')"; assert_empty; }
t_pb_placeholder_ok() { mkrepo; feature
  printf 'ANTHROPIC_API_KEY=sk-ant-your-key-here\nGH=ghp_xxx\n' > .env.example
  run_hook pre-bash "$(pre_json 'git add -A && git commit -m x')"; assert_empty; }
t_pb_many_staged_fast() { mkrepo; feature; local i=0 t0 t1
  mkdir many; while [ $i -lt 3000 ]; do printf 'x\n' > "many/f$i.txt"; i=$((i+1)); done
  git add -A
  t0=$(date +%s); run_hook pre-bash "$(pre_json 'git commit -m x')"; t1=$(date +%s)
  assert_empty; [ $((t1-t0)) -lt 5 ] || fail "pre-bash took $((t1-t0))s on 3000 staged files"; }
t_pb_cdpath_valid_json() { mkrepo; feature; local r="$PWD" p; p="$(mktemp -d "$TMP_ROOT/par.XXXXXX")"; mv "$r" "$p/F"; cd "$p" || exit 1
  echo "k=$(fake_key)" > F/s.txt
  export CDPATH=.
  run_hook pre-bash "$(pre_json 'cd F && git add -A && git commit -m x')"
  unset CDPATH
  deny; assert_not_contains "$KEY_BODY"
  printf '%s' "$OUT" | python3 -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null || fail "output is not valid JSON"; }
t_ss_no_default_branch_text() { local d; d="$(mktemp -d "$TMP_ROOT/case.XXXXXX")"; cd "$d" || exit 1
  git init -q .
  run_hook session-start "$(start_json)"; assert_contains additionalContext
  assert_not_contains 'branch: )'; assert_not_contains 'on  ('; }

# ---------- regression (bypass review: fix-spec A) ----------
# pre_json_nl: like pre_json but turns real newlines into \n (multi-line commands)
pre_json_nl() { printf '{"session_id":"t","hook_event_name":"PreToolUse","tool_name":"Bash","cwd":"%s","tool_input":{"command":"%s"}}' "$PWD" "$(json_esc "$1" | awk 'BEGIN{ORS=""} {if (NR>1) printf "\\n"; print}')"; }
NL='
'
pb() { run_hook pre-bash "$(pre_json_nl "$1")"; }
t_bp_c1_arith_cmd() { mkrepo; feature; pb "((x=1<<2))${NL}git push --force"; deny; }
t_bp_c2_heredoc_in_subst() { mkrepo; feature; pb "x=\$(cat <<'EOF'${NL}) '${NL}EOF${NL}git push --force${NL}# '${NL})"; deny; }
t_bp_c3_ansi_c_quote() { mkrepo; feature; pb "echo \$'\\'' ; git push --force #'"; deny; }
t_bp_c4_false_and_cd() { mkrepo; feature; pb 'false && cd /tmp; git push --force'; deny; }
t_bp_c5_cd_in_pipe() { mkrepo; feature; pb 'cd /tmp | :; git push --force'; deny; }
t_bp_c6_cd_dash() { mkrepo; feature; pb 'cd /tmp && cd - >/dev/null && git push --force'; deny; }
t_bp_c7_git_dir() { mkrepo; feature; pb "cd /tmp && git --git-dir=$PWD/.git --work-tree=$PWD push --force"; deny; }
t_bp_c8_var_command() { mkrepo; feature; pb 'g=git; $g push --force'; deny; }
t_bp_c9_arith_for() { mkrepo; feature; pb "for ((i=0;i<1<<1;i++)); do :; done${NL}git push --force"; deny; }
t_bp_s1_add_f_ignored() { mkrepo; feature; echo cfg.txt > .gitignore; git add .gitignore; git commit -q -m ig
  echo "k=$(fake_key)" > cfg.txt; pb 'git add -f cfg.txt && git commit -m x'; deny; assert_not_contains "$KEY_BODY"; }
t_bp_s2_add_nul_file() { mkrepo; feature; { printf 'a\0b\n'; echo "k=$(fake_key)"; } > blob.dat
  pb 'git add blob.dat && git commit -m x'; deny; assert_not_contains "$KEY_BODY"; }
t_bp_s3_staged_nul_file() { mkrepo; feature; { printf 'a\0b\n'; echo "k=$(fake_key)"; } > blob.dat; git add blob.dat
  pb 'git commit -m x'; deny; assert_not_contains "$KEY_BODY"; }
t_bp_s4_false_and_cd_commit() { mkrepo; pb 'false && cd /tmp; git commit --allow-empty -m x'; deny; }
t_bp_s5_commit_on_default() { mkrepo; pb 'git commit --allow-empty -m x'; deny; }
t_bp_r_arith_bracket() { mkrepo; feature; pb "x=\$[1<<2]${NL}git push --force"; deny; }
t_bp_r_git_dir_env() { mkrepo; local r="$PWD" d; d="$(mktemp -d "$TMP_ROOT/par.XXXXXX")"; cd "$d" || exit 1
  pb "GIT_DIR=$r/.git git commit --allow-empty -m x"; deny; }
t_bp_r_alias_push_force() { mkrepo; feature; pb "git -c alias.p='push --force' p"; deny; }
t_bp_r_ansi_c_git() { mkrepo; feature; pb "\$'git' push --force"; deny; }
t_bp_gitleaks_rc1_deny() { mkrepo; feature; echo "token=fine" > conf.txt
  local bd; bd="$(mktemp -d "$TMP_ROOT/glerr.XXXXXX")"
  printf '#!/bin/sh\ncat >/dev/null\nexit 1\n' > "$bd/gitleaks"; chmod +x "$bd/gitleaks"
  PATH="$bd:$PATH" run_hook pre-bash "$(pre_json 'git add . && git commit -m x')"; deny; assert_matches 'gitleaks failed'; }
t_bp_cd_other_repo_while_cwd_main() { mkrepo; local r="$PWD" p; p="$(mktemp -d "$TMP_ROOT/par.XXXXXX")"
  git clone -q "$r" "$p/o"; git -C "$p/o" switch -q -c feat; git -C "$p/o" config user.name t; git -C "$p/o" config user.email t@example.com
  pb "cd $p/o && git commit --allow-empty -m x"; deny; }  # known trade-off: fail-closed
# must still pass
t_bp_ok_heredoc_commit() { mkrepo; feature
  pb "git commit -m \"\$(cat <<'EOF'${NL}fix: avoid ((x)) and \$'a' and push --force${NL}EOF${NL})\""; assert_empty; }
t_bp_ok_msg_with_push() { mkrepo; feature; pb 'git commit -m "docs: explain push --force and (( x ))"'; assert_empty; }
t_bp_ok_add_all_commit() { mkrepo; feature; echo x > n.txt; pb 'git add -A && git commit -m "x"'; assert_empty; }
t_bp_ok_cd_sub_commit() { mkrepo; feature; mkdir sub; echo x > sub/n.txt; pb 'cd sub && git commit -m x'; assert_empty; }

# ---------- regression (bypass review round 2) ----------
mkother() { local o; o="$(mktemp -d "$TMP_ROOT/oth.XXXXXX")"; git -C "$o" -c init.defaultBranch=main init -q .; printf '%s' "$o"; }
t_bp2_shift_alpha_arith() { mkrepo; feature; pb "((mask = 1<<bits))${NL}git push --force"; deny; }
t_bp2_shift_alpha_for() { mkrepo; feature; pb "for ((i=0;i<1<<n;i++)); do :; done${NL}git reset --hard HEAD~1"; deny; }
t_bp2_shift_alpha_bracket() { mkrepo; feature; pb "x=\$[1<<n]${NL}git push --force"; deny; }
t_bp2_shift_in_squote() { mkrepo; feature; pb "echo 'a<<EOF'${NL}g=git; \$g push --force"; deny; }
t_bp2_cwd_disabled_cd_other() { mkrepo; disable; local o; o="$(mkother)"; pb "cd $o && git push --force"; deny; }
t_bp2_cwd_disabled_git_C_other() { mkrepo; disable; local o; o="$(mkother)"; pb "git -C $o reset --hard"; deny; }
t_bp2_cwd_disabled_gate_quiet() { mkrepo; feature; disable; pb 'g=git; $g push --force'; assert_empty; }
t_bp2_add_edit_commit() { mkrepo; feature; echo x > t.txt; pb 'git add -e t.txt && git commit -m x'; deny; }
t_bp2_add_patch_combined_commit() { mkrepo; feature; echo x > t.txt; pb 'git add -fp t.txt && git commit -m x'; deny; }
t_bp2_ok_arith_echo_commit() { mkrepo; feature; pb 'echo $((2+2)) && git commit -m x'; assert_empty; }
t_bp2_ok_subst_cmd_path() { mkrepo; feature; pb '"$(git rev-parse --show-toplevel)"/scripts/test.sh && git push'; assert_empty; }
t_bp2_ok_home_path_cmd() { mkrepo; feature; pb '$HOME/.local/bin/ruff check . && git commit -m x'; assert_empty; }
t_bp2_ok_norepo_var_cmd() { local d; d="$(mktemp -d "$TMP_ROOT/case.XXXXXX")"; cd "$d" || exit 1; pb 'cd /tmp && CC=gcc $MAKE clean'; assert_empty; }
t_bp2_multiline_msg_construct_denied() { mkrepo; feature; pb "git commit -m \"fix: parser${NL}${NL}- handle ((x)) and --git-dir in hooks\""; deny; }  # known false positive: use heredoc

for c in \
  t_pb_gitleaks_hit t_pb_gitleaks_clean t_ss_non_repo t_ss_home_silent t_ss_repo_default_branch t_ss_custom_default_branch t_ss_mid_merge t_ss_disabled \
  t_stop_active_flag t_stop_49_lines t_stop_50_lines t_stop_same_again t_stop_plus_50_more t_stop_untracked_60 \
  t_stop_clean_removes_state t_stop_no_head_staged_60 t_stop_worktree_state t_stop_disabled \
  t_pb_commit_on_default t_pb_commit_on_feature t_pb_first_commit_no_head t_pb_env_untracked t_pb_env_example_ok \
  t_pb_secret_content t_pb_secret_chained_add t_pb_secret_staged_no_head t_pb_sk_in_words_ok \
  t_pb_push_force t_pb_push_f t_pb_push_force_with_lease t_pb_f_in_commit_msg t_pb_rm_f_then_push \
  t_pb_reset_hard t_pb_clean_fd t_pb_git_status t_pb_disabled t_pb_subdir_cwd t_pb_commit_during_merge_ok \
  t_pb_cd_into_repo t_pb_git_C_other_repo t_pb_sh_c_commit t_pb_git_c_option_commit t_pb_env_prefix_commit \
  t_pb_sh_c_push_f t_pb_push_plus_refspec t_pb_unknown_default_branch_ok t_pb_dash_filename t_pb_staged_then_removed \
  t_pb_json_control_char t_stop_partial_commit_rebaselines t_stop_many_untracked_fast t_pb_no_git_fast \
  t_pb_cd_subst_toplevel t_pb_cd_var_path t_pb_git_C_tilde_force t_pb_heredoc_apostrophe t_pb_heredoc_text_no_false_deny \
  t_pb_if_cd_commit t_pb_dquote_subst_push t_pb_rm_committed_env_ok t_pb_placeholder_ok \
  t_pb_many_staged_fast t_pb_cdpath_valid_json t_ss_no_default_branch_text \
  t_bp_c1_arith_cmd t_bp_c2_heredoc_in_subst t_bp_c3_ansi_c_quote t_bp_c4_false_and_cd t_bp_c5_cd_in_pipe t_bp_c6_cd_dash t_bp_c7_git_dir t_bp_c8_var_command t_bp_c9_arith_for t_bp_s1_add_f_ignored t_bp_s2_add_nul_file t_bp_s3_staged_nul_file t_bp_s4_false_and_cd_commit t_bp_s5_commit_on_default t_bp_r_arith_bracket t_bp_r_git_dir_env t_bp_r_alias_push_force t_bp_r_ansi_c_git t_bp_gitleaks_rc1_deny t_bp_cd_other_repo_while_cwd_main t_bp_ok_heredoc_commit t_bp_ok_msg_with_push t_bp_ok_add_all_commit t_bp_ok_cd_sub_commit \
  t_bp2_shift_alpha_arith t_bp2_shift_alpha_for t_bp2_shift_alpha_bracket t_bp2_shift_in_squote t_bp2_cwd_disabled_cd_other t_bp2_cwd_disabled_git_C_other t_bp2_cwd_disabled_gate_quiet t_bp2_add_edit_commit t_bp2_add_patch_combined_commit t_bp2_ok_arith_echo_commit t_bp2_ok_subst_cmd_path t_bp2_ok_home_path_cmd t_bp2_ok_norepo_var_cmd t_bp2_multiline_msg_construct_denied
do run_case "$c"; done

echo "Summary: $PASSN passed, $FAILN failed, $((PASSN+FAILN)) total"
[ "$FAILN" -eq 0 ]
