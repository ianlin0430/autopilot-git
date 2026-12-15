#!/usr/bin/env bash
# Stop hook for autopilot-git.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib.sh
. "$SCRIPT_DIR/lib.sh"

ap_read_stdin
ap_cd_cwd || exit 0

if printf '%s' "$AP_IN" | grep -Eq '"stop_hook_active"[[:space:]]*:[[:space:]]*true'; then
  exit 0
fi

ap_in_repo || exit 0
ap_enabled || exit 0
ap_cd_toplevel || exit 0

changed="$(ap_changed_lines)"
gd="$(ap_git_dir_abs)" || exit 0
state_file="${gd}/autopilot/last-nudge"

if [ "$changed" -eq 0 ]; then
  rm -f "$state_file"
  exit 0
fi

last=0
if [ -f "$state_file" ]; then
  raw_last="$(cat "$state_file" 2>/dev/null || true)"
  case "$raw_last" in
    ''|*[!0-9]*) last=0 ;;
    *) last="$raw_last" ;;
  esac
fi

if [ "$changed" -lt "$last" ]; then
  state_dir="$(ap_state_dir)" || exit 0
  printf '%s\n' "$changed" > "${state_dir}/last-nudge"
  last="$changed"
fi

if [ "$changed" -lt 50 ]; then
  exit 0
fi

if [ "$changed" -ge $((last + 50)) ]; then
  state_dir="$(ap_state_dir)" || exit 0
  printf '%s\n' "$changed" > "${state_dir}/last-nudge"
  ap_block "You have ${changed} unsaved changed lines. Decide whether the current feature or task is finished: if it is finished, commit it with a short plain-language message in the user's language; if it is not finished yet, stop and respond to the user directly."
fi

exit 0
