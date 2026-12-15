# autopilot-git v0.1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Claude Code plugin (hooks + 2 skills + reviewer agent) that runs git for vibe coders: branch on first commit, plain-language commits, secret blocking, review before merge, time machine.

**Architecture:** Three bash hook scripts share `scripts/lib.sh`. Hooks read raw stdin JSON and grep fields (no jq). Skills and the agent are Markdown. `tests/run.sh` builds temp repos and pipes JSON into each script.

**Tech Stack:** bash 3.2-compatible (macOS default), git, BSD/GNU coreutils. No jq, node or python at runtime.

**Spec:** `docs/superpowers/specs/2026-12-15-autopilot-git-design.md`

## Global Constraints

- Hooks: bash only; never require `jq`. Use `gitleaks` only if on PATH.
- Disable switch: `git config autopilot.enabled false` → all three hooks exit 0 with no output (AC-9).
- Stop threshold: block when changed lines ≥ 50 AND ≥ last-nudge + 50. State file: `$(git rev-parse --git-dir)/autopilot/last-nudge`.
- Changed lines = `git diff HEAD --numstat` sum (no HEAD → diff against empty tree / `git diff --cached` + worktree) + line count of untracked, non-ignored, non-binary files.
- Secret filenames: `.env*` except `.env.example`; `*.pem`; `*.key`; `id_rsa*`. Content patterns: `sk-ant-`, `sk-` (word-boundary + ≥20 key chars), `AKIA[0-9A-Z]{16}`, `ghp_`, `github_pat_`, `xox[bp]-`, `-----BEGIN .*PRIVATE KEY`.
- Deny messages name the file and reason, never the matched secret.
- Never force push; block `git push` with `--force`/`-f`/`--force-with-lease`; block `git reset --hard` and `git clean -f*`.
- Hook output JSON shapes (from code.claude.com/docs/en/hooks.md, verified 2026-12-15):
  - SessionStart: `{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"…"}}`
  - Stop: `{"decision":"block","reason":"…"}`
  - PreToolUse: `{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"…"}}`
- hooks.json invokes `bash "${CLAUDE_PLUGIN_ROOT}/scripts/<name>.sh"`.
- Fake secrets in tests are built by string concatenation at runtime; no full key pattern is committed.
- Tests isolate git config: `GIT_CONFIG_GLOBAL=/dev/null`, `GIT_CONFIG_NOSYSTEM=1`, and set user/email/defaultBranch per temp repo.

## Spike result (Task 1, done)

- Real SessionStart stdin (captured, claude 2.1.330): `{"session_id":…,"transcript_path":…,"cwd":"/path","hook_event_name":"SessionStart","source":"startup"}`.
- PreToolUse/Stop could not be captured: nested `claude -p` fails with "Credit balance is too low" after SessionStart. Shapes taken from the docs: PreToolUse has `tool_name`, `tool_input.command` (JSON-escaped string), `cwd`; Stop has `stop_hook_active`, `cwd`.
- Consequence for grep: read `cwd` with a `"cwd":"…"` extractor; detect commands by grepping the raw stdin for `git[^"]*commit` etc. Commands appear JSON-escaped (`\"`, `\\`), so treat the whole stdin as the haystack instead of decoding.

## Review Focus

1. `sk-` inside ordinary words (`task-runner`, `disk-usage`) must NOT block a commit.
2. Brand-new repo with no HEAD: Stop line counting and the secret scan must work (staged files included); first commit on the default branch is allowed.
3. Command runs in a subdirectory or with `git -C path` / `cd sub &&`: scripts use stdin `cwd`, then `git rev-parse` from there.
4. Repo is a worktree (`.git` is a file): state path comes from `git rev-parse --git-dir`.
5. `-f` in a commit message or another command (`git commit -m "fix -f flag"`, `rm -f x && git push`) must not count as force push; only flags of the `git push` segment do.

---

### Task 1: Spike (done, see above)

### Task 2: Tests first — `tests/run.sh`

**Files:** Create `tests/run.sh` (executable).

**Interfaces:**
- Produces: `bash tests/run.sh` prints `PASS <name>` / `FAIL <name>` per case and exits non-zero on any failure.
- Helpers inside run.sh: `mkrepo [--no-commit]` (temp repo, config isolated, cd into it), `run_hook <script> <json>` (pipes json to `bash scripts/<script>.sh`, captures stdout+exit), `assert_contains`, `assert_not_contains`, `assert_empty`.
- JSON fixtures built inline, e.g. `pre_json 'git add . && git commit -m x'` → `{"hook_event_name":"PreToolUse","tool_name":"Bash","cwd":"$PWD","tool_input":{"command":"…"}}`.

- [ ] **Step 1: Write cases (all must fail before scripts exist)**
  - session_start: non-repo dir → output contains `additionalContext` and `git init`; cwd = `$HOME` → empty; inside repo → contains detected default branch name; repo with `init.defaultBranch=trunk` → contains `trunk`; mid-merge repo → contains a "do not act automatically" marker (`MERGE` state text); disabled → empty.
  - stop: `stop_hook_active:true` → empty; 49 changed lines → empty; 50 lines → contains `"decision":"block"`; same again → empty; +50 more → block; untracked new 60-line file → block; clean tree → state file removed; no-HEAD repo with 60 staged lines → block; worktree repo → state under `git rev-parse --git-dir`; disabled → empty.
  - pre_bash: commit on default branch with existing commits → deny mentioning `git switch -c`; commit on feature branch → empty; first commit in no-HEAD repo → empty; `.env` untracked → deny, names `.env`; `.env.example` only → empty; file containing `sk-ant-`+40 chars → deny, output excludes the key; same via `git add . && git commit -m x` → deny; staged secret in no-HEAD repo → deny; `task-runner` / `disk-usage` text → empty; `git push --force origin main`, `git push -f`, `git push --force-with-lease` → deny; `git commit -m "fix -f flag"` on feature branch → empty; `git reset --hard HEAD~1`, `git clean -fd` → deny mentioning time machine; `git status` → empty; disabled → empty.
- [ ] **Step 2: Run `bash tests/run.sh`** — Expected: FAIL (scripts missing).
- [ ] **Step 3: Commit** `test: add hook test suite (failing)`.

### Task 3: `scripts/lib.sh` + three hooks

**Files:** Create `scripts/lib.sh`, `scripts/session-start.sh`, `scripts/stop.sh`, `scripts/pre-bash.sh`, `templates/gitignore`.

**Interfaces (lib.sh, sourced):**
- `ap_read_stdin` → sets `AP_IN` (raw stdin).
- `ap_json_field <name>` → echoes first string value of `"name":"…"` from `AP_IN`.
- `ap_enabled` → returns 1 when `git config --get autopilot.enabled` is `false`.
- `ap_default_branch` → origin/HEAD target, else `init.defaultBranch` if that branch exists, else `main`/`master` if exists, else current branch.
- `ap_has_head` → 0 if `git rev-parse --verify -q HEAD`.
- `ap_changed_lines` → integer (tracked diff vs HEAD or vs empty tree when no HEAD, incl. staged; plus untracked non-ignored non-binary lines).
- `ap_state_dir` → `$(git rev-parse --git-dir)/autopilot`, created on demand.
- `ap_json_escape <text>` → JSON string body (escapes `\`, `"`, newline, tab).
- `ap_deny <reason>` / `ap_block <reason>` / `ap_context <text>` → print the exact JSON shapes in Global Constraints.

- [ ] **Step 1:** Implement lib.sh and the three scripts per spec sections "session-start.sh / stop.sh / pre-bash.sh". Each script: read stdin, `cd` to stdin `cwd` (fall back to `$PWD`), exit 0 silently when disabled or (stop/pre-bash) not in a repo.
- [ ] **Step 2:** `templates/gitignore`: `.env*`, `!.env.example`, `*.pem`, `*.key`, `id_rsa*`, `node_modules/`, `.DS_Store`, `__pycache__/`, `.venv/`, `dist/`, `build/`.
- [ ] **Step 3: Run `bash tests/run.sh`** — Expected: all PASS.
- [ ] **Step 4: Commit** `feat: hooks for session start, stop nudge and bash guard`.

### Task 4: Skills and reviewer agent

**Files:** `skills/wrap-up/SKILL.md`, `skills/time-machine/SKILL.md`, `agents/reviewer.md`.

- [ ] **Step 1:** wrap-up per spec "skills/wrap-up" steps 1–5 + decision 11 (conflicts). Description triggers: done, ship it, wrap up, finished, 好了, 收工, 完成了.
- [ ] **Step 2:** time-machine per spec "skills/time-machine" steps 1–3; never `reset --hard`; stash with `git stash push -u -m autopilot-before-restore`. Triggers: undo, go back, previous version, revert, 回到剛剛, 上一版, 復原.
- [ ] **Step 3:** reviewer agent: read-only tools (Read, Grep, Glob, Bash for `git diff`), reviews branch vs default branch, output ranked by severity (blocker / should-fix / nit) with file:line.
- [ ] **Step 4: Commit** `feat: wrap-up and time-machine skills, reviewer agent`.

### Task 5: Manifests

**Files:** `.claude-plugin/plugin.json` (`name: autopilot-git`, `version: 0.1.0`, `description`), `.claude-plugin/marketplace.json` (`name`, `owner.name`, `plugins:[{name:"autopilot-git",source:"./"}]`), `hooks/hooks.json` (SessionStart matcher `startup|resume|clear|compact`, Stop, PreToolUse matcher `Bash`).

- [ ] **Step 1:** Write the three files.
- [ ] **Step 2: Run `claude plugin validate .`** — Expected: passes with no errors.
- [ ] **Step 3: Commit** `feat: plugin and marketplace manifests`.

### Task 6: README (en, zh-TW) + MIT LICENSE

- [ ] Install (`/plugin marketplace add <path-or-repo>` then `/plugin install autopilot-git`), what it does, how to turn off, known limits (Windows untested, checkpoints don't cover Bash edits, skill auto-trigger not guaranteed). Commit `docs: README and license`.

### Task 7: Review + E2E

- [ ] Independent `security-reviewer` + `code-reviewer` on `scripts/` (data loss, secret leak, command injection). Fix findings, rerun tests.
- [ ] E2E with `claude --plugin-dir` in a temp project, AC-1–8, results recorded in `docs/e2e-results.md`. Blocked while nested `claude` returns "Credit balance is too low"; record what ran and what didn't.
