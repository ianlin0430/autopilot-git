#!/usr/bin/env bash
# Shared helpers for autopilot-git hooks. Sourced by session-start.sh, stop.sh, pre-bash.sh.
# Compatible with bash 3.2 (macOS default); no jq, python, or node.

unset CDPATH
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0=false

AP_IN=""

ap_read_stdin() {
  AP_IN="$(cat)" || AP_IN=""
}

# Echo first string value of "name":"..." from AP_IN, unescaping basic JSON escapes.
ap_json_field() {
  local key="$1"
  [ -n "$AP_IN" ] || return 0
  printf '%s' "$AP_IN" | awk -v k="$key" '
    { buf = (NR == 1 ? $0 : buf "\n" $0) }
    END {
      target = "\"" k "\""
      pos = 1
      n = length(buf)
      while (pos <= n) {
        idx = index(substr(buf, pos), target)
        if (idx == 0) exit
        if (pos + idx - 2 >= 1 && substr(buf, pos + idx - 2, 1) == "\\") {
          pos = pos + idx
          continue
        }
        p = pos + idx + length(target) - 1
        while (p <= n && substr(buf, p, 1) ~ /[ \t\r\n]/) p++
        if (substr(buf, p, 1) == ":") {
          p++
          while (p <= n && substr(buf, p, 1) ~ /[ \t\r\n]/) p++
          if (substr(buf, p, 1) == "\"") {
            p++
            out = ""
            while (p <= n) {
              c = substr(buf, p, 1)
              if (c == "\\") {
                p++
                if (p <= n) {
                  nc = substr(buf, p, 1)
                  if (nc == "n") out = out "\n"
                  else if (nc == "t") out = out "\t"
                  else if (nc == "r") out = out "\r"
                  else out = out nc
                }
              } else if (c == "\"") {
                printf "%s", out
                exit
              } else {
                out = out c
              }
              p++
            }
            exit
          }
        }
        pos = pos + idx
      }
    }
  '
}

ap_cd_cwd() {
  local cwd
  cwd="$(ap_json_field cwd)"
  if [ -n "$cwd" ] && [ -d "$cwd" ]; then
    cd "$cwd" || return 1
  fi
  return 0
}

ap_in_repo() {
  [ "$(git rev-parse --is-inside-work-tree 2>/dev/null || true)" = "true" ]
}

ap_cd_toplevel() {
  local top
  top="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  [ -n "$top" ] && [ -d "$top" ] && cd "$top"
}

ap_enabled() {
  local val
  val="$(git config --get autopilot.enabled 2>/dev/null || true)"
  [ "$val" != "false" ]
}

ap_has_head() {
  git rev-parse --verify -q HEAD >/dev/null 2>&1
}

ap_default_branch() {
  local ref db
  if ref="$(git symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null)"; then
    printf '%s' "${ref#refs/remotes/origin/}"
    return 0
  fi
  db="$(git config --get init.defaultBranch 2>/dev/null || true)"
  if [ -n "$db" ] && git show-ref --verify --quiet "refs/heads/$db"; then
    printf '%s' "$db"
    return 0
  fi
  if git show-ref --verify --quiet "refs/heads/main"; then
    printf 'main'
    return 0
  fi
  if git show-ref --verify --quiet "refs/heads/master"; then
    printf 'master'
    return 0
  fi
}

ap_git_dir_abs() {
  local gd
  gd="$(git rev-parse --absolute-git-dir 2>/dev/null || true)"
  if [ -z "$gd" ]; then
    gd="$(git rev-parse --git-dir 2>/dev/null || true)"
    [ -n "$gd" ] || return 1
    gd="$(cd "$gd" && pwd)"
  fi
  printf '%s' "$gd"
}

ap_state_dir() {
  local gd dir
  gd="$(ap_git_dir_abs)" || return 1
  dir="${gd}/autopilot"
  [ -d "$dir" ] || mkdir -p "$dir"
  printf '%s' "$dir"
}

ap_changed_lines() {
  local tracked=0 untracked=0 f has_any=0
  if ap_has_head; then
    tracked="$(git diff HEAD --numstat 2>/dev/null | awk '{ if ($1 ~ /^[0-9]+$/) s+=$1; if ($2 ~ /^[0-9]+$/) s+=$2 } END { print s+0 }')"
  else
    tracked="$(git diff 4b825dc642cb6eb9a060e54bf8d69288fbee4904 --numstat 2>/dev/null | awk '{ if ($1 ~ /^[0-9]+$/) s+=$1; if ($2 ~ /^[0-9]+$/) s+=$2 } END { print s+0 }')"
  fi
  untracked="$(
    git ls-files --others --exclude-standard -z 2>/dev/null | {
      while IFS= read -r -d '' f; do
        if [ -f "$f" ] && [ ! -L "$f" ]; then
          has_any=1
          printf './%s\0' "$f"
        fi
      done
      if [ "$has_any" -eq 0 ]; then
        printf '/dev/null\0'
      fi
    } | LC_ALL=C xargs -0 grep -Ic '' -- 2>/dev/null | awk -F: '{ s += $NF } END { print s+0 }'
  )"
  printf '%d' $((tracked + untracked))
}

ap_json_escape() {
  printf '%sX' "$1" | LC_ALL=C awk '
    BEGIN {
      for (i = 1; i < 32; i++) {
        ctrl[sprintf("%c", i)] = sprintf("\\u%04x", i)
      }
      ctrl["\b"] = "\\b"
      ctrl["\f"] = "\\f"
      ctrl["\n"] = "\\n"
      ctrl["\r"] = "\\r"
      ctrl["\t"] = "\\t"
    }
    { buf = (NR == 1 ? $0 : buf "\n" $0) }
    END {
      out = ""
      n = length(buf)
      for (i = 1; i < n; i++) {
        c = substr(buf, i, 1)
        if (c == "\\") out = out "\\\\"
        else if (c == "\"") out = out "\\\""
        else if (c in ctrl) out = out ctrl[c]
        else out = out c
      }
      printf "%s", out
    }
  '
}

ap_context() {
  local esc
  esc="$(ap_json_escape "$1")"
  printf '{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"%s"}}\n' "$esc"
}

ap_block() {
  local esc
  esc="$(ap_json_escape "$1")"
  printf '{"decision":"block","reason":"%s"}\n' "$esc"
}

ap_deny() {
  local esc
  esc="$(ap_json_escape "$1")"
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$esc"
}
