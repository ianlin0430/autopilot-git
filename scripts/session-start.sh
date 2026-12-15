#!/usr/bin/env bash
# SessionStart hook for autopilot-git.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PLUGIN_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=scripts/lib.sh
. "$SCRIPT_DIR/lib.sh"

ap_read_stdin
ap_cd_cwd || exit 0
ap_enabled || exit 0

if ! ap_in_repo; then
  cur_dir="$(pwd)"
  home_dir=""
  if [ -n "${HOME:-}" ] && [ -d "$HOME" ]; then
    home_dir="$(cd "$HOME" && pwd)"
  fi
  if [ "$cur_dir" = "/" ] || { [ -n "$home_dir" ] && [ "$cur_dir" = "$home_dir" ]; }; then
    exit 0
  fi
  ap_context "This folder is not a git repository yet. Ask the user once in plain language (in the user's language) if they want you to start saving their progress automatically. Only if they say yes, run 'git init' and copy '${PLUGIN_ROOT}/templates/gitignore' to '.gitignore'."
  exit 0
fi

gd="$(ap_git_dir_abs)" || exit 0

if [ -f "$gd/MERGE_HEAD" ]; then
  ap_context "This repository has a MERGE in progress. Do not run automatic git actions right now; explain the merge state to the user in plain language (in the user's language) and ask how they want to proceed."
  exit 0
fi

if [ -d "$gd/rebase-merge" ] || [ -d "$gd/rebase-apply" ]; then
  ap_context "This repository has a REBASE in progress. Do not run automatic git actions right now; explain the rebase state to the user in plain language (in the user's language) and ask how they want to proceed."
  exit 0
fi

if ap_has_head && ! git symbolic-ref -q HEAD >/dev/null 2>&1; then
  ap_context "This repository is in a detached HEAD state (not on a branch). Do not run automatic git actions right now; explain this state to the user in plain language (in the user's language) and ask how they want to proceed."
  exit 0
fi

default_branch="$(ap_default_branch)"
if [ -n "$default_branch" ]; then
  ap_context "autopilot-git is active in this repository (detected default branch: ${default_branch}). Follow these rules:
1. Commit only when a feature or task is done, using short plain-language commit messages in the user's language (no git jargon).
2. Create a descriptive branch before the first commit when on ${default_branch} (unless the repository has no commits yet).
3. When the user says they are done or a feature is finished, trigger the wrap-up skill to review, summarize in plain language, and merge.
4. When the user wants to undo or go back to a previous version, trigger the time-machine skill instead of destructive commands."
else
  ap_context "autopilot-git is active in this repository. Follow these rules:
1. Commit only when a feature or task is done, using short plain-language commit messages in the user's language (no git jargon).
2. When the user says they are done or a feature is finished, trigger the wrap-up skill to review, summarize in plain language, and merge.
3. When the user wants to undo or go back to a previous version, trigger the time-machine skill instead of destructive commands."
fi
exit 0
