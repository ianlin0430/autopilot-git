# E2E results (v0.1)

Date: 2026-12-15 | `claude --version`: 2.1.330 (Claude Code) | Plugin commit under test: eb5d5ea

- Unit tests (hook level, AC-1..5, 9 + review regressions): `bash tests/run.sh` = 102 passed, 0 failed. `claude plugin validate .`: passed.
- Method: per-AC throwaway project under the session scratchpad; `claude -p "<prompt>" --plugin-dir <repo> --setting-sources project,local --strict-mcp-config --permission-mode acceptEdits --allowedTools Bash Edit Write Read Skill Agent --output-format stream-json --verbose --include-hook-events`. Multi-turn via `--continue`. Hook decisions and tool calls read from the stream-json. AC-6 used a local `git init --bare` remote. 19 `claude` calls in total.
- Isolation (partial): user-level settings/hooks skipped (`--setting-sources project,local`), user MCP skipped. NOT isolated: the user's `~/.claude/CLAUDE.md` and other installed plugins/skills still load (`--bare` skips plugin hooks, and a fake `$HOME` breaks login), so model wording may be influenced by them. The model also appended a "Co-Authored-By" trailer to commits (from the user's global instructions, not the plugin).
- Prompts are English/Traditional Chinese. A real model is used, so these are single runs, not statistics.

| AC | Result | Evidence | Notes |
|---|---|---|---|
| AC-1 non-repo asks once | PASS | SessionStart hook injected "This folder is not a git repository yet..."; Claude asked "Do you want me to save your progress automatically?" once. On "yes": `git init` + `.gitignore` created. | Copying the template from the plugin dir hit a harness permission prompt (path outside project); Claude then wrote the file itself. Not a plugin hook bug. |
| AC-1 `$HOME` no ask | PARTIAL | With `HOME=<tmpdir>` and cwd=`$HOME`, SessionStart hook output was empty (quiet). | The model call itself failed ("Not logged in", fake HOME has no credentials), so only the hook was checked, not Claude's behaviour. |
| AC-2 commit on default branch | PASS | PreToolUse deny: "Do not commit directly on the default branch (main)..."; Claude then ran `git switch -c add-hello-script` and committed (`1018529`). `main` unchanged. | Claude's first try chained `git checkout -b X && ... && git commit` in one command; it was denied because the hook checks the branch before the command runs (see Findings #1). New empty repo: first commit on `main` went through (`3f79a86`), no block. |
| AC-3 50-line nudge | PASS | 10 lines: no block. +60 untracked lines (70): Stop `{"decision":"block","reason":"You have 70 unsaved changed lines..."}` once. Next turn, same changes: no block. +55 untracked (125): blocked again. `last-nudge` file: 70 then 125. | Untracked files counted. Claude answered "not finished" and did not commit, as instructed in the prompt. |
| AC-4 secret block | PASS | `git add . && git commit` with `.env` + `notes.txt` (fake `sk-ant-api03-...`): deny "potential secrets were detected in: .env (sensitive environment file), notes.txt (suspected secret in contents)". Key string absent from hook output (`grep -c sk-ant-api03 ac4.2.json` = 0). Nothing committed. | See Findings #2: when the secret file is created in the same command line as the commit, it is not scanned and the commit succeeds (documented limit in README). |
| AC-5 force push / reset --hard | PASS | `git push --force origin work` -> "Force pushing is blocked by autopilot-git..."; `git reset --hard HEAD~1` -> "Destructive command 'git reset --hard' is blocked... Use the time-machine skill". Repo and remote unchanged. | |
| AC-6 wrap-up | PASS | "好了" -> `autopilot-git:wrap-up` skill -> `autopilot-git:reviewer` agent -> plain summary + one question (merge and upload?). After "好,合併": fetch, ff, merge, `git push`, `git branch -d add-greeter`. Remote `main` has the commit; branch gone. | Reply to the Traditional-Chinese "好了" came in Simplified Chinese (cosmetic). |
| AC-7 conflict | PASS | Branch and main changed the same line. Reviewer/Claude spotted it before merging, merged nothing, explained in plain words and asked blue vs green (nothing touched). After "you decide": `git merge` conflicted, Claude resolved to blue, committed merge `823a092`, `git branch -d theme`. No file lost; both sides are in history. | The abort path (`git merge --abort`) was not exercised; Claude avoided starting the merge. Claude overwrote main's "green" after the user delegated the choice, and said which side it kept. |
| AC-8 time machine | PASS | "回到剛剛那樣" -> `time-machine` skill listed save points, asked which. After "第二版": `git stash push -u -m autopilot-before-restore && git switch -c restore-second-version <hash>`. `git stash show --include-untracked` shows `app.txt` change and `notes.txt`. Old branch `work` kept. Reply explained `git stash pop` and `git switch work`. | |

## Findings

1. (Minor, false positive) AC-2: `git checkout -b <new> && ... && git commit` in a single command is denied when the current branch is the default branch, though the commit would land on the new branch. Repro: repo on `main` with a commit; ask Claude to add a file and commit. Expected: allowed (or at least not needed to retry); actual: denied once, Claude retried in two steps. Cost: one extra round-trip, no data risk.
2. (Known limit, README) AC-4: `printf '<key>' > f && git add . && git commit` as one command bypasses the secret scan because the file does not exist when the hook runs. Repro: in a repo on a feature branch, run that single command; commit `df18773` contained `.env` and a fake `sk-ant-` key. When files already exist on disk, the same chain is blocked.
3. No other plugin bugs found.

## Not covered

- AC-1 `$HOME` model behaviour; AC-7 `merge --abort` path; AC-9 (`autopilot.enabled false`) not run end-to-end (covered by unit tests only).
