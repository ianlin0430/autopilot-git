#!/usr/bin/env bash
# PreToolUse (Bash) hook for autopilot-git.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib.sh
. "$SCRIPT_DIR/lib.sh"

ap_read_stdin
ap_cd_cwd || exit 0
ap_in_repo || exit 0
ap_enabled || exit 0
ap_cd_toplevel || exit 0

cmd="$(ap_json_field command)"
[ -n "$cmd" ] || exit 0

# Split command on &&, ||, ;, |, and newlines outside single/double quotes.
split_cmd() {
  printf '%s' "$1" | awk '
    { buf = (NR == 1 ? $0 : buf "\n" $0) }
    END {
      n = length(buf)
      seg = ""
      in_sq = 0
      in_dq = 0
      for (i = 1; i <= n; i++) {
        c = substr(buf, i, 1)
        if (in_sq) {
          if (c == "\n") seg = seg " "
          else seg = seg c
          if (c == "\047") in_sq = 0
        } else if (in_dq) {
          if (c == "\n") seg = seg " "
          else seg = seg c
          if (c == "\\") {
            i++
            if (i <= n) seg = seg substr(buf, i, 1)
          } else if (c == "\"") {
            in_dq = 0
          }
        } else {
          if (c == "\\") {
            seg = seg c
            i++
            if (i <= n) seg = seg substr(buf, i, 1)
          } else if (c == "\047") {
            in_sq = 1
            seg = seg c
          } else if (c == "\"") {
            in_dq = 1
            seg = seg c
          } else if (c == ";" || c == "\n") {
            printf "%s\n", seg
            seg = ""
          } else if (c == "&" && substr(buf, i+1, 1) == "&") {
            printf "%s\n", seg
            seg = ""
            i++
          } else if (c == "|") {
            printf "%s\n", seg
            seg = ""
            if (substr(buf, i+1, 1) == "|") i++
          } else {
            seg = seg c
          }
        }
      }
      if (seg != "") printf "%s\n", seg
    }
  '
}

git_prefix='^([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*(command[[:space:]]+|sudo[[:space:]]+)?(/[^[:space:]]*/)?git([[:space:]]+(-[Cc][[:space:]]+[^[:space:]]+|--(git-dir|work-tree)[[:space:]]+[^[:space:]]+|-[^[:space:]]+))*[[:space:]]+'

is_commit=0

while IFS= read -r seg; do
  while :; do
    case "$seg" in
      ' '*|$'\t'*|'('*|'{'*|'!'*) seg="${seg#?}" ;;
      *) break ;;
    esac
  done
  [ -n "$seg" ] || continue

  if printf '%s' "$seg" | grep -Eq "${git_prefix}push([[:space:]]|$)"; then
    if printf '%s' "$seg" | grep -Eq '(^|[[:space:]])(--force|--force-with-lease|--force-if-includes|-[a-zA-Z]*f[a-zA-Z]*)([[:space:]=]|$)'; then
      ap_deny "Force pushing is blocked by autopilot-git to protect shared history. Use a normal 'git push' instead (or pull/merge first if rejected)."
      exit 0
    fi
  fi

  if printf '%s' "$seg" | grep -Eq "${git_prefix}reset([[:space:]].*)?[[:space:]]--hard([[:space:]]|$)"; then
    ap_deny "Destructive command 'git reset --hard' is blocked by autopilot-git so you do not lose work. Use the time-machine skill instead to restore safely."
    exit 0
  fi

  if printf '%s' "$seg" | grep -Eq "${git_prefix}clean([[:space:]].*)?[[:space:]](-[a-zA-Z]*f[a-zA-Z]*|--force)([[:space:]]|$)"; then
    ap_deny "Destructive command 'git clean -f' is blocked by autopilot-git so you do not lose untracked files. Use the time-machine skill instead to restore safely."
    exit 0
  fi

  if printf '%s' "$seg" | grep -Eq "${git_prefix}commit([[:space:]]|$)"; then
    is_commit=1
  fi
done < <(split_cmd "$cmd")

[ "$is_commit" -eq 1 ] || exit 0

gd="$(ap_git_dir_abs)" || exit 0

# Block committing directly on the default branch when HEAD exists and no merge is in progress.
if ap_has_head && [ ! -f "$gd/MERGE_HEAD" ]; then
  cur_branch="$(git symbolic-ref --short -q HEAD 2>/dev/null || true)"
  def_branch="$(ap_default_branch)"
  if [ -n "$cur_branch" ] && [ "$cur_branch" = "$def_branch" ]; then
    ap_deny "Do not commit directly on the default branch (${def_branch}). Create a feature branch first with: git switch -c <descriptive-branch-name>"
    exit 0
  fi
fi

# Secret scan across changed tracked files and untracked non-ignored files.
secret_ere='sk-ant-|(^|[^A-Za-z0-9_])sk-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|ghp_|github_pat_|xox[bp]-|-----BEGIN .*PRIVATE KEY'
hits=""

scan_file() {
  local f="$1"
  local base="${f##*/}"
  case "$base" in
    .env.example) ;;
    .env*)
      hits="${hits}${hits:+, }${f} (sensitive environment file)"
      return 0
      ;;
    *.pem|*.key|id_rsa*)
      hits="${hits}${hits:+, }${f} (sensitive key file)"
      return 0
      ;;
  esac

  [ -f "$f" ] && [ ! -L "$f" ] || return 0
  LC_ALL=C grep -Iq '' -- "$f" 2>/dev/null || return 0

  if LC_ALL=C grep -Eq -e "$secret_ere" -- "$f" 2>/dev/null; then
    hits="${hits}${hits:+, }${f} (suspected secret in contents)"
  fi
}

if ap_has_head; then
  while IFS= read -r -d '' f; do
    scan_file "$f"
  done < <(git diff --name-only -z HEAD 2>/dev/null)
else
  while IFS= read -r -d '' f; do
    scan_file "$f"
  done < <(git diff --name-only -z 4b825dc642cb6eb9a060e54bf8d69288fbee4904 2>/dev/null)
fi

while IFS= read -r -d '' f; do
  scan_file "$f"
done < <(git ls-files --others --exclude-standard -z 2>/dev/null)

if [ -n "$hits" ]; then
  ap_deny "Commit blocked by autopilot-git because potential secrets were detected in: ${hits}. Remove the secrets or ignore sensitive files in .gitignore before committing."
  exit 0
fi

exit 0
