#!/usr/bin/env bash
# PreToolUse (Bash) hook for autopilot-git.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib.sh
. "$SCRIPT_DIR/lib.sh"

ap_read_stdin
case "$AP_IN" in
  *git*) ;;
  *) exit 0 ;;
esac

ap_cd_cwd || exit 0
HOOK_CWD="$(pwd)"

cmd="$(ap_json_field command)"
[ -n "$cmd" ] || exit 0
case "$cmd" in
  *git*) ;;
  *) exit 0 ;;
esac

# Emit pairs of lines (ACTION, target_dir) for git push/reset/clean/commit invocations,
# resolving preceding `cd <dir>` and `git -C <dir>` and descending into `sh -c "..."`.
parse_git_actions() {
  printf '%s' "$1" | LC_ALL=C awk '
    function join_dir(base, d) {
      if (d == "" || d == ".") return base
      if (substr(d, 1, 1) == "/") return d
      if (base == "" || base == ".") return d
      sub(/\/+$/, "", base)
      if (base == "") return "/" d
      return base "/" d
    }
    function emit(kind, dir) {
      printf "%s\n%s\n", kind, dir
    }
    function flush_word() {
      if (has_word) {
        nw++
        w[nw] = word
        word = ""
        has_word = 0
      }
    }
    function handle_segment(   j, k, m, cmd_pos, base, subcmd, git_dir, saw_c, joined) {
      if (nw == 0) return

      cmd_pos = 1
      while (cmd_pos <= nw) {
        if (w[cmd_pos] == "!" || w[cmd_pos] == "command" || w[cmd_pos] == "builtin" || w[cmd_pos] == "time" || w[cmd_pos] == "nohup" || w[cmd_pos] == "exec" || w[cmd_pos] ~ /^[A-Za-z_][A-Za-z0-9_]*=/) {
          cmd_pos++
        } else {
          break
        }
      }
      if (cmd_pos > nw) { nw = 0; return }

      base = w[cmd_pos]
      sub(/^.*\//, "", base)

      if (base == "cd") {
        m = cmd_pos + 1
        while (m <= nw && w[m] ~ /^-[LPe@]+$/) m++
        if (m <= nw && w[m] == "--") m++
        if (m <= nw && w[m] != "-") {
          cur_dir = join_dir(cur_dir, w[m])
        }
        nw = 0
        return
      }

      if (base == "eval") {
        joined = ""
        for (m = cmd_pos + 1; m <= nw; m++) {
          joined = (m == cmd_pos + 1 ? w[m] : joined " " w[m])
        }
        if (joined != "") {
          qtail++
          q_str[qtail] = joined
          q_dir[qtail] = cur_dir
        }
        nw = 0
        return
      }

      if (base ~ /^(echo|printf|grep|egrep|fgrep|rg|ag|sed|awk)$/) {
        nw = 0
        return
      }

      for (j = cmd_pos; j <= nw; j++) {
        base = w[j]
        sub(/^.*\//, "", base)

        if (base ~ /^(sh|bash|zsh|dash|ksh|ash|mksh)$/) {
          saw_c = 0
          for (m = j + 1; m <= nw; m++) {
            if (!saw_c) {
              if (w[m] == "--") break
              if (w[m] ~ /^-[a-zA-Z]*c[a-zA-Z]*$/) saw_c = 1
            } else {
              if (w[m] == "--") continue
              qtail++
              q_str[qtail] = w[m]
              q_dir[qtail] = cur_dir
              break
            }
          }
          break
        }

        if (base == "git") {
          git_dir = cur_dir
          k = j + 1
          subcmd = ""
          while (k <= nw) {
            if (w[k] == "-C") {
              k++
              if (k <= nw) git_dir = join_dir(git_dir, w[k])
              k++
            } else if (w[k] ~ /^-C.+$/) {
              git_dir = join_dir(git_dir, substr(w[k], 3))
              k++
            } else if (w[k] == "-c") {
              k += 2
            } else if (w[k] ~ /^-c.+$/) {
              k++
            } else if (w[k] ~ /^--(git-dir|work-tree|namespace|super-prefix|config-env|exec-path)$/) {
              k += 2
            } else if (w[k] ~ /^-/) {
              k++
            } else {
              subcmd = w[k]
              break
            }
          }
          if (subcmd == "push") {
            for (m = k + 1; m <= nw; m++) {
              if (w[m] ~ /^(--force|--force-with-lease(=.*)?|--force-if-includes(=.*)?|-[a-zA-Z]*f[a-zA-Z]*)$/ || substr(w[m], 1, 1) == "+") {
                emit("PUSH_FORCE", git_dir)
                break
              }
            }
          } else if (subcmd == "reset") {
            for (m = k + 1; m <= nw; m++) {
              if (w[m] == "--hard") {
                emit("RESET_HARD", git_dir)
                break
              }
            }
          } else if (subcmd == "clean") {
            for (m = k + 1; m <= nw; m++) {
              if (w[m] ~ /^(--force|-[a-zA-Z]*f[a-zA-Z]*)$/) {
                emit("CLEAN_FORCE", git_dir)
                break
              }
            }
          } else if (subcmd == "commit") {
            emit("COMMIT", git_dir)
          }
          break
        }
      }
      nw = 0
    }
    { buf = (NR == 1 ? $0 : buf "\n" $0) }
    END {
      qhead = 1
      qtail = 1
      q_str[1] = buf
      q_dir[1] = ""
      while (qhead <= qtail) {
        s = q_str[qhead]
        cur_dir = q_dir[qhead]
        qhead++
        n = length(s)
        nw = 0
        word = ""
        has_word = 0
        in_sq = 0
        in_dq = 0
        depth = 0
        for (i = 1; i <= n; i++) {
          c = substr(s, i, 1)
          if (in_sq) {
            if (c == "\047") in_sq = 0
            else word = word c
          } else if (in_dq) {
            if (c == "\"") {
              in_dq = 0
            } else if (c == "\\") {
              i++
              if (i <= n) {
                nc = substr(s, i, 1)
                if (nc == "\"" || nc == "\\" || nc == "$" || nc == "`") word = word nc
                else if (nc != "\n") word = word "\\" nc
              }
            } else {
              word = word c
            }
          } else {
            if (c == "\047") {
              in_sq = 1
              has_word = 1
            } else if (c == "\"") {
              in_dq = 1
              has_word = 1
            } else if (c == "\\") {
              i++
              if (i <= n) {
                nc = substr(s, i, 1)
                if (nc != "\n") {
                  word = word nc
                  has_word = 1
                }
              }
            } else if (c == " " || c == "\t") {
              flush_word()
            } else if (c == "#" && !has_word) {
              while (i <= n && substr(s, i, 1) != "\n") i++
              flush_word()
              handle_segment()
            } else if (c == ";" || c == "\n") {
              flush_word()
              handle_segment()
            } else if (c == "(" || c == "{") {
              flush_word()
              handle_segment()
              paren_dir[depth++] = cur_dir
            } else if (c == ")" || c == "}") {
              flush_word()
              handle_segment()
              if (depth > 0) cur_dir = paren_dir[--depth]
            } else if (c == "&") {
              flush_word()
              handle_segment()
              if (substr(s, i + 1, 1) == "&") i++
            } else if (c == "|") {
              flush_word()
              handle_segment()
              if (substr(s, i + 1, 1) == "|") i++
            } else {
              word = word c
              has_word = 1
            }
          }
        }
        flush_word()
        handle_segment()
      }
    }
  '
}

secret_ere='sk-ant-|(^|[^A-Za-z0-9_])sk-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|ghp_|github_pat_|xox[bp]-|-----BEGIN .*PRIVATE KEY'
hits=""

add_hit() {
  case ", $hits," in
    *", $1 ("*) return 0 ;;
  esac
  hits="${hits}${hits:+, }$1 ($2)"
}

check_sensitive_name() {
  local f="$1"
  local base="${f##*/}"
  case "$base" in
    .env.example) return 1 ;;
    .env*)
      add_hit "$f" "sensitive environment file"
      return 0
      ;;
    *.pem|*.key|id_rsa*)
      add_hit "$f" "sensitive key file"
      return 0
      ;;
  esac
  return 1
}

emit_scan_targets() {
  local has_any=0 f base
  exec 3>&1
  {
    while IFS= read -r -d '' f; do
      base="${f##*/}"
      case "$base" in
        .env.example) ;;
        .env*) printf 'ENV:%s\n' "$f" >&3; continue ;;
        *.pem|*.key|id_rsa*) printf 'KEY:%s\n' "$f" >&3; continue ;;
      esac
      if [ -f "$f" ] && [ ! -L "$f" ]; then
        has_any=1
        printf './%s\0' "$f"
      fi
    done
    if [ "$has_any" -eq 0 ]; then
      printf '/dev/null\0'
    fi
  } | LC_ALL=C xargs -0 grep -IlE -- "$secret_ere" 2>/dev/null
}

scan_path_list() {
  local line
  while IFS= read -r line; do
    case "$line" in
      ENV:*) add_hit "${line#ENV:}" "sensitive environment file" ;;
      KEY:*) add_hit "${line#KEY:}" "sensitive key file" ;;
      ./*)   add_hit "${line#./}" "suspected secret in contents" ;;
    esac
  done < <(emit_scan_targets)
}

check_commit() {
  local gd cur_branch def_branch head_ref f has_any rc
  gd="$(ap_git_dir_abs)" || return 0

  # Block committing directly on the default branch when HEAD exists and no merge is in progress.
  if ap_has_head && [ ! -f "$gd/MERGE_HEAD" ]; then
    cur_branch="$(git symbolic-ref --short -q HEAD 2>/dev/null || true)"
    def_branch="$(ap_default_branch)"
    if [ -n "$cur_branch" ] && [ -n "$def_branch" ] && [ "$cur_branch" = "$def_branch" ]; then
      ap_deny "Do not commit directly on the default branch (${def_branch}). Create a feature branch first with: git switch -c <descriptive-branch-name>"
      exit 0
    fi
  fi

  hits=""
  if ap_has_head; then
    head_ref="HEAD"
  else
    head_ref="4b825dc642cb6eb9a060e54bf8d69288fbee4904"
  fi

  # Secret scan across worktree tracked modifications and untracked non-ignored files.
  scan_path_list < <(
    git diff --name-only -z "$head_ref" 2>/dev/null
    git ls-files --others --exclude-standard -z 2>/dev/null
  )

  # Secret scan across staged blob contents.
  while IFS= read -r -d '' f; do
    check_sensitive_name "$f" && continue
    if git show ":$f" 2>/dev/null | LC_ALL=C grep -IEq -e "$secret_ere" 2>/dev/null; then
      add_hit "$f" "suspected secret in staged contents"
    fi
  done < <(git diff --cached --name-only --diff-filter=ACMR -z "$head_ref" 2>/dev/null)

  # shortcut: gitleaks gets the concatenated contents, so its hit cannot name the file; regex layer names files.
  if command -v gitleaks >/dev/null 2>&1; then
    rc=0
    {
      {
        git diff --name-only -z "$head_ref" 2>/dev/null
        git ls-files --others --exclude-standard -z 2>/dev/null
      } | {
        has_any=0
        while IFS= read -r -d '' f; do
          if [ -f "$f" ] && [ ! -L "$f" ]; then
            has_any=1
            printf './%s\0' "$f"
          fi
        done
        if [ "$has_any" -eq 0 ]; then
          printf '/dev/null\0'
        fi
      } | xargs -0 cat 2>/dev/null

      while IFS= read -r -d '' f; do
        check_sensitive_name "$f" && continue
        git show ":$f" 2>/dev/null
      done < <(git diff --cached --name-only --diff-filter=ACMR -z "$head_ref" 2>/dev/null)
    } 2>/dev/null | gitleaks stdin --no-banner --redact -l fatal --exit-code 1 >/dev/null 2>&1 || rc=$?
    if [ "$rc" -eq 1 ]; then
      add_hit "changed files" "secret found by gitleaks"
    fi
  fi

  if [ -n "$hits" ]; then
    ap_deny "Commit blocked by autopilot-git because potential secrets were detected in: ${hits}. Remove the secrets or ignore sensitive files in .gitignore before committing."
    exit 0
  fi
}

while IFS= read -r action && IFS= read -r target_dir; do
  cd "$HOOK_CWD" || continue
  if [ -n "$target_dir" ]; then
    cd "$target_dir" 2>/dev/null || continue
  fi
  ap_in_repo || continue
  ap_enabled || continue
  ap_cd_toplevel || continue

  case "$action" in
    PUSH_FORCE)
      ap_deny "Force pushing is blocked by autopilot-git to protect shared history. Use a normal 'git push' instead (or pull/merge first if rejected)."
      exit 0
      ;;
    RESET_HARD)
      ap_deny "Destructive command 'git reset --hard' is blocked by autopilot-git so you do not lose work. Use the time-machine skill instead to restore safely."
      exit 0
      ;;
    CLEAN_FORCE)
      ap_deny "Destructive command 'git clean -f' is blocked by autopilot-git so you do not lose untracked files. Use the time-machine skill instead to restore safely."
      exit 0
      ;;
    COMMIT)
      check_commit
      ;;
  esac
done < <(parse_git_actions "$cmd")

exit 0
