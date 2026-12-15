#!/usr/bin/env bash
# PreToolUse (Bash) hook for autopilot-git.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib.sh
. "$SCRIPT_DIR/lib.sh"

ap_read_stdin
case "$AP_IN" in
  *git*|*push*|*commit*|*reset*|*clean*) ;;
  *) exit 0 ;;
esac

ap_cd_cwd || exit 0
HOOK_CWD="$(pwd)"

cmd="$(ap_json_field command)"
[ -n "$cmd" ] || exit 0
case "$cmd" in
  *git*|*push*|*commit*|*reset*|*clean*) ;;
  *) exit 0 ;;
esac

# Raw-string pre-gate, independent of the awk parser: deny shell constructs the parser cannot
# follow when the command also mentions a dangerous git verb. Threat model: accidents, not attackers.
# Heredoc bodies and plain -m "..." / -m '...' messages are dropped first so normal commits pass.
unverifiable_construct() {
  local s why=""
  s="$(printf '%s\n' "$1" | LC_ALL=C awk '
    hdn > 0 { line = $0; if (hds[1]) sub(/^\t+/, "", line)
              if (line == hdd[1]) { for (j = 1; j < hdn; j++) { hdd[j] = hdd[j+1]; hds[j] = hds[j+1] } hdn-- }
              next }
    { print; l = $0; gsub(/<<</, "", l)
      # ignore << inside closed quotes (keeping heredoc delimiters) and ((...)) / $[...]
      out = ""
      while ((q = match(l, /["\047]/)) > 0) {
        qc = substr(l, q, 1); pre = substr(l, 1, q - 1); e = index(substr(l, q + 1), qc)
        if (e == 0) break
        if (pre ~ /<<-?[ \t]*$/) { out = out pre substr(l, q, e + 1) } else { out = out pre }
        l = substr(l, q + e + 1)
      }
      l = out l
      gsub(/\$?\(\([^)]*\)\)/, "", l); gsub(/\$\[[^]]*\]/, "", l)
      while (match(l, /<<-?[ \t]*["\047\\]?[A-Za-z_][A-Za-z0-9_]*/)) {
        d = substr(l, RSTART, RLENGTH); l = substr(l, RSTART + RLENGTH)
        hdn++; hds[hdn] = (d ~ /^<<-/); sub(/^<<-?[ \t]*["\047\\]?/, "", d); hdd[hdn] = d
      } }
  ' | LC_ALL=C sed -E -e 's/(^|[[:space:]])(-[A-Za-z]*m|--message=?)[[:space:]]*"[^"$`]*"/\1/g' \
                      -e "s/(^|[[:space:]])(-[A-Za-z]*m|--message=?)[[:space:]]*'[^']*'/\\1/g")"
  printf '%s' "$s" | LC_ALL=C grep -Eq '(^|[^A-Za-z0-9_])(push|commit|reset|clean)([^A-Za-z0-9_]|$)' || return 1
  gate_has() { printf '%s' "$s" | LC_ALL=C grep -Eq -- "$1"; }
  if gate_has "\\\$'"; then why="ANSI-C quote \$'"
  elif gate_has '<<' && gate_has '\(\('; then why="arithmetic (("
  elif gate_has '<<' && gate_has '\$\['; then why="arithmetic \$["
  elif gate_has '(^|[;&|(])[[:space:]]*((then|do|else|elif|if|while|until|!|time|command|exec|\{)[[:space:]]+)*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*"?\$([A-Za-z_0-9]+"?([^/A-Za-z0-9_"]|$)|\{[A-Za-z_0-9]+\}"?([^/]|$))'; then why="variable in command position"
  elif gate_has '--git-dir|--work-tree|GIT_DIR=|GIT_WORK_TREE='; then why="git-dir/work-tree override"
  elif gate_has '-c[[:space:]]*["'"'"']?alias\.'; then why="git alias definition"
  fi
  [ -n "$why" ] || return 1
  printf '%s' "$why"
}
# Run the gate only where it can matter: in an enabled repo, or when the command can reach another one.
cd_may_reach_repo() {
  local a
  while IFS= read -r a; do
    a="${a//[\"\']/}"
    case "$a" in
      *'$'*|*'`'*) return 0 ;;
      '~') a="${HOME:-/}" ;;
      '~/'*) a="${HOME:-}/${a#\~/}" ;;
    esac
    [ -d "$a" ] && [ "$(cd "$a" 2>/dev/null && git rev-parse --is-inside-work-tree 2>/dev/null)" = "true" ] && return 0
  done < <(printf '%s\n' "$1" | LC_ALL=C grep -Eo '(^|[^A-Za-z0-9_])(cd|pushd)[[:space:]]+[^[:space:];&|)]+' | awk '{ print $NF }')
  return 1
}
gate_on=""
if ap_in_repo && ap_enabled; then gate_on=1
else
  case "$cmd" in
    *-C*|*--git-dir*|*--work-tree*|*GIT_DIR*|*GIT_WORK_TREE*) gate_on=1 ;;
    *cd*|*pushd*) cd_may_reach_repo "$cmd" && gate_on=1 ;;
  esac
fi
if [ -n "$gate_on" ] && why="$(unverifiable_construct "$cmd")"; then
  ap_deny "autopilot-git: command uses a shell construct the safety check can't verify ($why); rewrite it in plain form (plain git commands, no variables or quoting tricks as the command name)."
  exit 0
fi

# Emit triples of lines (ACTION, target_dir, args) for git push/reset/clean/commit/add invocations,
# resolving preceding `cd <dir>` and `git -C <dir>` and descending into `sh -c "..."`.
parse_git_actions() {
  printf '%s' "$1" | LC_ALL=C awk '
    function join_dir(base, d) {
      if (d == "" || d == ".") return base
      if (substr(d, 1, 1) == "/" || d == "~" || substr(d, 1, 2) == "~/") return d
      if (base == "" || base == ".") return d
      sub(/\/+$/, "", base)
      if (base == "") return "/" d
      return base "/" d
    }
    function emit(kind, dir, args) {
      printf "%s\n%s\n%s\n", kind, dir, args
    }
    function flush_word() {
      if (has_word) {
        nw++
        w[nw] = word
        word = ""
        has_word = 0
      }
    }
    # Find matching ) for $( or $(( starting at pos (index of opening paren).
    function find_subst_end(str, pos, len,   p, ch, sub_sq, sub_dq, paren_d, hd_pend, hd_d, hd_st, ls, line, arith) {
      arith = (substr(str, pos + 1, 1) == "(")
      p = pos + 1
      paren_d = 1
      sub_sq = 0
      sub_dq = 0
      hd_pend = 0
      while (p <= len && paren_d > 0) {
        ch = substr(str, p, 1)
        if (sub_sq) {
          if (ch == "\047") sub_sq = 0
        } else if (sub_dq) {
          if (ch == "\"") {
            sub_dq = 0
          } else if (ch == "\\") {
            p++
          } else if (substr(str, p, 2) == "$(") {
            p = find_subst_end(str, p + 1, len)
          } else if (ch == "`") {
            p = find_bt_end(str, p, len)
          }
        } else {
          if (ch == "\047") {
            sub_sq = 1
          } else if (ch == "\"") {
            sub_dq = 1
          } else if (ch == "\\") {
            p++
          } else if (ch == "`") {
            p = find_bt_end(str, p, len)
          } else if (ch == "#" && (p == pos + 1 || substr(str, p - 1, 1) ~ /[ \t\n;(|&]/)) {
            while (p <= len && substr(str, p, 1) != "\n") p++
          } else if (!arith && ch == "<" && substr(str, p + 1, 1) == "<" && substr(str, p + 2, 1) != "<") {
            # heredoc inside $( ): remember delimiter, skip its body at the next newline.
            p += 2
            hd_st = 0
            if (substr(str, p, 1) == "-") { hd_st = 1; p++ }
            while (p <= len && substr(str, p, 1) ~ /[ \t]/) p++
            hd_d = ""
            while (p <= len && substr(str, p, 1) !~ /[ \t\n;&|()<>]/) {
              ch = substr(str, p, 1)
              if (ch != "\047" && ch != "\"" && ch != "\\") hd_d = hd_d ch
              p++
            }
            hd_pend = (hd_d != "")
            p--
          } else if (ch == "\n" && hd_pend) {
            hd_pend = 0
            while (p < len) {
              p++
              ls = p
              while (p <= len && substr(str, p, 1) != "\n") p++
              line = substr(str, ls, p - ls)
              if (hd_st) sub(/^\t+/, "", line)
              if (line == hd_d) break
            }
          } else if (ch == "(") {
            paren_d++
          } else if (ch == ")") {
            paren_d--
            if (paren_d == 0) return p
          }
        }
        p++
      }
      return len
    }
    function find_bt_end(str, pos, len,   p, ch) {
      p = pos + 1
      while (p <= len) {
        ch = substr(str, p, 1)
        if (ch == "\\") {
          p += 2
          continue
        }
        if (ch == "`") return p
        p++
      }
      return len
    }
    # Queue $(...) or `...` command substitution for parsing while keeping raw text in word.
    function handle_subst(is_bt,   end_p, inner_len) {
      if (is_bt) {
        end_p = find_bt_end(s, i, n)
        inner_len = (substr(s, end_p, 1) == "`" ? end_p - i - 1 : end_p - i)
        if (inner_len > 0) {
          qtail++
          q_str[qtail] = substr(s, i + 1, inner_len)
          q_dir[qtail] = cur_dir
        }
      } else {
        end_p = find_subst_end(s, i + 1, n)
        if (substr(s, i + 2, 1) != "(") {
          inner_len = (substr(s, end_p, 1) == ")" ? end_p - i - 2 : end_p - i - 1)
          if (inner_len > 0) {
            qtail++
            q_str[qtail] = substr(s, i + 2, inner_len)
            q_dir[qtail] = cur_dir
          }
        }
      }
      word = word substr(s, i, end_p - i + 1)
      has_word = 1
      i = end_p
    }
    function handle_segment(   j, k, m, cmd_pos, base, subcmd, git_dir, saw_c, joined) {
      if (nw == 0) return

      cmd_pos = 1
      while (cmd_pos <= nw) {
        if (w[cmd_pos] == "!" || w[cmd_pos] == "if" || w[cmd_pos] == "then" || w[cmd_pos] == "elif" || w[cmd_pos] == "else" || w[cmd_pos] == "while" || w[cmd_pos] == "until" || w[cmd_pos] == "do" || w[cmd_pos] == "{" || w[cmd_pos] == "}" || w[cmd_pos] == "command" || w[cmd_pos] == "builtin" || w[cmd_pos] == "time" || w[cmd_pos] == "nohup" || w[cmd_pos] == "exec" || w[cmd_pos] ~ /^[A-Za-z_][A-Za-z0-9_]*=/) {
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
          } else if (subcmd == "add") {
            # args joined by \037 so the shell side can split them back
            joined = ""
            for (m = k + 1; m <= nw; m++) joined = joined (m > k + 1 ? "\037" : "") w[m]
            emit("ADD", git_dir, joined)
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
        hd_head = 1
        hd_tail = 0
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
            } else if (c == "$" && substr(s, i + 1, 1) == "(") {
              handle_subst(0)
            } else if (c == "`") {
              handle_subst(1)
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
            } else if (c == "$" && substr(s, i + 1, 1) == "(") {
              handle_subst(0)
            } else if (c == "`") {
              handle_subst(1)
            } else if (c == " " || c == "\t") {
              flush_word()
            } else if (c == "#" && !has_word) {
              while (i <= n && substr(s, i, 1) != "\n") i++
              if (i <= n) {
                i--
              } else {
                flush_word()
                handle_segment()
              }
            } else if ((c == "(" && substr(s, i + 1, 1) == "(") || (c == "$" && substr(s, i + 1, 1) == "[")) {
              # arithmetic: its << is a shift, not a heredoc; skip to the matching close.
              ar_o = (c == "(" ? "(" : "["); ar_c = (c == "(" ? ")" : "]"); ar_d = 0
              for (; i <= n; i++) {
                ar_ch = substr(s, i, 1)
                if (ar_ch == ar_o) ar_d++
                else if (ar_ch == ar_c && --ar_d <= 0) break
              }
              if (c == "(" ) { flush_word(); handle_segment() }
            } else if (c == "<" && substr(s, i + 1, 1) == "<" && substr(s, i + 2, 1) != "<") {
              flush_word()
              p = i + 2
              hd_st = 0
              if (substr(s, p, 1) == "-") {
                hd_st = 1
                p++
              }
              while (p <= n && (substr(s, p, 1) == " " || substr(s, p, 1) == "\t")) p++
              hd_d = ""
              hd_has = 0
              hd_sq = 0
              hd_dq = 0
              while (p <= n) {
                ch = substr(s, p, 1)
                if (hd_sq) {
                  if (ch == "\047") hd_sq = 0
                  else hd_d = hd_d ch
                } else if (hd_dq) {
                  if (ch == "\"") {
                    hd_dq = 0
                  } else if (ch == "\\") {
                    p++
                    if (p <= n) {
                      nc = substr(s, p, 1)
                      if (nc == "\"" || nc == "\\" || nc == "$" || nc == "`") hd_d = hd_d nc
                      else if (nc != "\n") hd_d = hd_d "\\" nc
                    }
                  } else {
                    hd_d = hd_d ch
                  }
                } else {
                  if (ch ~ /[ \t\n;&|()<>]/) break
                  if (ch == "\047") {
                    hd_sq = 1
                    hd_has = 1
                  } else if (ch == "\"") {
                    hd_dq = 1
                    hd_has = 1
                  } else if (ch == "\\") {
                    p++
                    if (p <= n && substr(s, p, 1) != "\n") {
                      hd_d = hd_d substr(s, p, 1)
                      hd_has = 1
                    }
                  } else {
                    hd_d = hd_d ch
                    hd_has = 1
                  }
                }
                p++
              }
              if (hd_has) {
                hd_tail++
                hd_q_delim[hd_tail] = hd_d
                hd_q_strip[hd_tail] = hd_st
              }
              i = p - 1
            } else if (c == "\n") {
              flush_word()
              handle_segment()
              # Skip queued heredoc bodies until closing delimiter line.
              while (hd_head <= hd_tail) {
                hd_d = hd_q_delim[hd_head]
                hd_st = hd_q_strip[hd_head]
                hd_head++
                while (i < n) {
                  i++
                  ls = i
                  while (i <= n && substr(s, i, 1) != "\n") i++
                  hd_line = substr(s, ls, i - ls)
                  if (hd_st) sub(/^\t+/, "", hd_line)
                  if (hd_line == hd_d) break
                }
              }
            } else if (c == ";") {
              flush_word()
              handle_segment()
            } else if (c == "(") {
              flush_word()
              handle_segment()
              paren_dir[depth++] = cur_dir
            } else if (c == ")") {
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

secret_ere='sk-ant-[A-Za-z0-9_-]{20,}|(^|[^A-Za-z0-9_])sk-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|ghp_[A-Za-z0-9_-]{20,}|github_pat_[A-Za-z0-9_-]{20,}|xox[bp]-[A-Za-z0-9_-]{20,}|-----BEGIN .*PRIVATE KEY'
hits=""

add_hit() {
  case ", $hits," in
    *", $1 ("*) return 0 ;;
  esac
  hits="${hits}${hits:+, }$1 ($2)"
}

emit_sensitive_name() {
  local f="$1" base="${1##*/}"
  case "$base" in
    .env.example) return 1 ;;
    .env*) printf 'ENV:%s\n' "$f" >&3; return 0 ;;
    *.pem|*.key|id_rsa*) printf 'KEY:%s\n' "$f" >&3; return 0 ;;
  esac
  return 1
}

is_deleted_staged() {
  [ -n "$deleted_staged" ] || return 1
  case "${nl}${deleted_staged}" in
    *"${nl}${1}${nl}"*) return 0 ;;
  esac
  return 1
}

consume_scan_hits() {
  local default_msg="$1" line
  while IFS= read -r line; do
    case "$line" in
      ENV:*) add_hit "${line#ENV:}" "sensitive environment file" ;;
      KEY:*) add_hit "${line#KEY:}" "sensitive key file" ;;
      ./*)   add_hit "${line#./}" "$default_msg" ;;
      *)     add_hit "$line" "$default_msg" ;;
    esac
  done
}

emit_worktree_targets() {
  local f
  exec 3>&1
  {
    while IFS= read -r -d '' f; do
      is_deleted_staged "$f" && continue
      emit_sensitive_name "$f" && continue
      if [ -f "$f" ] && [ ! -L "$f" ]; then
        printf './%s\0' "$f"
      fi
    done
  } | LC_ALL=C xargs -0 -r grep -alE -- "$secret_ere" 2>/dev/null
}

emit_staged_targets() {
  local f
  exec 3>&1
  {
    while IFS= read -r -d '' f; do
      emit_sensitive_name "$f" && continue
      printf '%s\0' "$f"
    done
  } | LC_ALL=C xargs -0 -r git --literal-pathspecs grep --cached -alE -e "$secret_ere" -- 2>/dev/null
}

check_commit() {
  local gd cur_branch def_branch head_ref f rc deleted_staged nl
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

  # Files staged for deletion (e.g. git rm --cached .env) remain on disk as untracked;
  # skip them in worktree/untracked scans so untracking a secret file can be committed.
  nl=$'\n'
  deleted_staged=""
  while IFS= read -r -d '' f; do
    deleted_staged="${deleted_staged}${f}${nl}"
  done < <(git diff --cached --name-only --diff-filter=D -z "$head_ref" 2>/dev/null)

  # Secret scan across worktree tracked modifications (excluding deleted) and untracked non-ignored files.
  consume_scan_hits "suspected secret in contents" < <(
    emit_worktree_targets < <(
      git diff --name-only --diff-filter=d -z "$head_ref" 2>/dev/null
      git ls-files --others --exclude-standard -z 2>/dev/null
      [ -z "$added_files" ] || printf '%s' "$added_files" | tr '\n' '\0'
    )
  )

  # Secret scan across staged blob contents.
  consume_scan_hits "suspected secret in staged contents" < <(
    emit_staged_targets < <(
      git diff --cached --name-only -z --diff-filter=ACMR "$head_ref" 2>/dev/null
    )
  )

  # shortcut: gitleaks gets diffs + untracked contents, so its hit cannot name the file; regex layer names files.
  if command -v gitleaks >/dev/null 2>&1; then
    rc=0
    {
      git diff --cached --diff-filter=d "$head_ref" 2>/dev/null
      git diff --diff-filter=d "$head_ref" 2>/dev/null
      git ls-files --others --exclude-standard -z 2>/dev/null | {
        while IFS= read -r -d '' f; do
          is_deleted_staged "$f" && continue
          if [ -f "$f" ] && [ ! -L "$f" ]; then
            printf './%s\0' "$f"
          fi
        done
      } | xargs -0 -r cat 2>/dev/null
    } 2>/dev/null | gitleaks stdin --no-banner --redact -l fatal --exit-code 99 >/dev/null 2>&1 || rc=$?
    if [ "$rc" -eq 99 ]; then
      add_hit "changed files" "secret found by gitleaks"
    elif [ "$rc" -ne 0 ]; then
      ap_deny "autopilot-git: gitleaks failed (exit ${rc}); fix gitleaks or disable the check with: git config autopilot.enabled false"
      exit 0
    fi
  fi

  if [ -n "$hits" ]; then
    ap_deny "Commit blocked by autopilot-git because potential secrets were detected in: ${hits}. Remove the secrets or ignore sensitive files in .gitignore before committing."
    exit 0
  fi
}

added_files=""
while IFS= read -r action && IFS= read -r target_dir && IFS= read -r action_args; do
  # Evaluate against HOOK_CWD and (if different) the resolved cd/-C dir; any deny wins.
  for tdir in . ${target_dir:+"$target_dir"}; do
    cd "$HOOK_CWD" || continue
    if [ -n "$tdir" ]; then
      case "$tdir" in
        *'$'*|*'`'*|?*~*)
          # Unresolved variable/substitution or non-leading tilde: keep HOOK_CWD.
          ;;
        '~')
          cd "${HOME:-$HOOK_CWD}" 2>/dev/null || cd "$HOOK_CWD" || continue
          ;;
        '~/'*)
          cd "${HOME:-$HOOK_CWD}/${tdir#~/}" 2>/dev/null || cd "$HOOK_CWD" || continue
          ;;
        *)
          cd "$tdir" 2>/dev/null || cd "$HOOK_CWD" || continue
          ;;
      esac
    fi
    ap_in_repo || continue
    ap_enabled || continue
    add_cwd="$PWD"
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
      ADD)
        # Remember what `git add` would stage (incl. ignored files with -f) so the next commit scans them.
        case "$cmd" in *commit*) ;; *) continue ;; esac
        for a in $(printf '%s' "$action_args" | tr '\037' ' '); do
          a_bad=""
          case "$a" in
            --edit|--patch|--interactive) a_bad=1 ;;
            --*|[!-]*) ;;
            -*[epi]*) a_bad=1 ;;
          esac
          if [ -n "$a_bad" ]; then
            ap_deny "autopilot-git: 'git add $a' is interactive and cannot be checked before the commit; stage files non-interactively (git add <files>) and then commit."
            exit 0
          fi
        done
        oldifs="$IFS"; IFS=$'\037'; set -f; add_argv=($action_args); set +f; IFS="$oldifs"
        added_files="${added_files}$(cd "$add_cwd" && git add --dry-run "${add_argv[@]}" 2>/dev/null </dev/null | sed -n "s/^add '\(.*\)'\$/\1/p")"$'\n'
        ;;
      COMMIT)
        check_commit
        ;;
    esac
  done
done < <(parse_git_actions "$cmd")

exit 0
