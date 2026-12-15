---
name: wrap-up
description: Finish a piece of work safely - review, explain, ask once, merge (and push if a remote exists). Use when the user says done, ship it, wrap up, finished, 好了, 收工, 完成了, or when Claude judges a feature is complete.
---

# wrap-up

Finish the work on the current branch and merge it into the default branch. Speak in the user's language, in plain words, no git jargon.

## Steps

1. **Check the work is saved.** `git status` must be clean on a working branch (not the default branch). If not, commit first with a plain-language message.
2. **Review.** Dispatch the `reviewer` agent on the branch diff. Verify each finding yourself (read the code; drop false alarms). Fix serious ones (blockers), commit, and re-review. Max 2 rounds. Still failing after that: explain the blocker plainly and stop. Do not merge.
3. **Tests/build.** If the project has a test or build command, run it. Failing: fix it or stop and explain.
4. **Summarize and ask once.** Tell the user in a few plain sentences what changed and what the review found. Then ask ONE question: merge into the main line (and, if `git remote` is non-empty, upload to the remote too)? Do not ask anything else.
5. **If the user agrees:**
   - If a remote exists: `git fetch`, then fast-forward the local default branch (`git switch <default>` and `git merge --ff-only origin/<default>`).
   - `git merge <work-branch>` into the default branch.
   - Conflicts: resolve them yourself, run tests/build if present, then tell the user plainly which side you kept and why. If you are not confident, run `git merge --abort`, explain, and stop. Never lose files.
   - If a remote exists: `git push`. If rejected, explain plainly what happened and stop. Never force push.
   - After a successful merge: `git branch -d <work-branch>` (lowercase `-d`, never `-D`).

## Rules

- Ask the user exactly once.
- Never `git push --force`, `-f`, or `--force-with-lease` (a hook blocks these).
- Find the default branch from the repo (`git symbolic-ref refs/remotes/origin/HEAD`, else `main`/`master`); do not assume the name.
- If the user says no, leave everything as is and say where the work lives (branch name).
