---
name: time-machine
description: Go back to an earlier version of the project without losing anything. Use when the user says undo, go back, previous version, revert, restore, 回到剛剛, 上一版, 復原, 還原, or says an earlier version was better.
---

# time-machine

Take the project back to an earlier save point, safely. Speak in the user's language, plain words, no git jargon.

## Steps

1. **List save points.** `git log -10 --format='%h %ar %s'`. Show about 10 as: time + what was done (plain words). Ask which one they want.
2. **Protect unsaved work.** If `git status --porcelain` is not empty: `git stash push -u -m autopilot-before-restore` (`-u` includes new files).
3. **Restore.**
   - Default: start a new branch from that save point: `git switch -c restore-<short-description> <hash>`. Nothing is deleted; the old branch is untouched.
   - If the user wants to undo just one change: `git revert <hash>` (adds a new save point that cancels it).
4. **Tell the user plainly** where everything is: the old branch name (still has the later work), and if you stashed, that their unsaved work is kept and `git stash pop` (or `git stash list` to find `autopilot-before-restore`) brings it back. Say how to return: `git switch <old-branch>`.

## Rules

- Never `git reset --hard`. Never `git clean`. A hook blocks `git reset --hard` and `git clean -f` and points here.
- If git is in the middle of a merge/rebase, or HEAD is detached, explain the state and ask before doing anything.
