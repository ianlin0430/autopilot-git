# autopilot-git

English | [繁體中文](README.zh-TW.md)

Git on autopilot for people who use Claude Code but don't know git. Install it and keep working. It saves your progress, checks your code before it goes into the main line, and lets you go back when something breaks. You don't need a GitHub account.

## What happens automatically

- **Safe branch.** The first time Claude saves your work in a project that already has history, it opens a branch with a descriptive name. Your main line stays clean.
- **Plain-language saves.** When a feature is finished, Claude commits it with a message you can read, in your language.
- **Gentle nudges.** After about 50 unsaved lines, Claude is asked to check whether the feature is done and save it if so. It won't ask again until another 50 lines pile up.
- **Secret blocking.** Before every commit, your changes are scanned for API keys and private files (`.env`, `*.pem`, `*.key`, `id_rsa*`). A match blocks the commit. The message names the file and the reason, never the key.
- **Review before merge.** A read-only reviewer checks the branch for bugs, secrets and data loss. Claude fixes serious problems itself (up to 2 rounds), then explains the result and asks you **one** question: merge now?
- **Conflicts handled.** If two versions clash, Claude resolves them, runs your tests if there are any, and tells you which side it kept. If it isn't sure, it cancels the merge and explains. No files are lost.
- **Time machine.** Go back to an earlier save point without deleting anything. Your unsaved work is stashed first, and Claude tells you how to get it back.
- **No GitHub needed.** Everything works locally. If a remote exists, the same question also covers uploading.
- **New folder, no git yet?** Claude asks once whether to start saving your progress, then sets it up.

## Things you can say

| To do this | Say |
|---|---|
| Finish and merge | "done", "ship it", "wrap up" |
| Go back | "go back to before", "undo", "the previous version was better" |

Claude can also decide on its own that a feature is finished.

## Install

```
/plugin marketplace add <owner>/autopilot-git
/plugin install autopilot-git@autopilot-git
```

TODO: replace `<owner>` once the repo is published. You can also use a local path: `/plugin marketplace add /path/to/autopilot-git`.

To try it without installing:

```
claude --plugin-dir /path/to/autopilot-git
```

## Turn it off

For one repo:

```
git config autopilot.enabled false
```

All hooks go quiet in that repo. Set it back to `true` (or unset it) to turn it on again.

## Safety guarantees

- Never force push (`--force`, `-f`, `--force-with-lease` are blocked).
- Never `git reset --hard` or `git clean -f` (blocked; the time machine is used instead).
- Unsaved work is stashed (including new files) before any restore.
- Blocked secrets are never printed.
- Merged branches are deleted with `git branch -d` only, which refuses to delete unmerged work.

## Threat model

The safety hook guards against Claude **making a mistake**, not against a malicious prompt injection. It reads the shell command with a small parser. If the command mentions `push`, `commit`, `reset` or `clean` and uses a form the parser cannot verify, it is **denied** (fail-closed) and Claude is told to rewrite it in plain form. Forms that are denied:

- ANSI-C quotes `$'...'`, arithmetic `((` and `$[`
- a variable as the command name (`$g push`, `${g}t push`)
- `--git-dir`, `--work-tree`, `GIT_DIR=`, `GIT_WORK_TREE=`
- `git -c alias.x=...`

Known limits of this approach:

- Dynamic constructs in a command that contains none of those four words (for example `eval` with a string built from pieces) are not checked.
- A file that is created by another command earlier in the same command line and then committed is not scanned. Only `git add` before `git commit` is followed.
- Every git action is checked against both the current directory and the directory it `cd`s to. If the current repo is on the default branch, `cd ~/other-repo && git commit` is blocked even when the other repo is fine.
- The `git add` look-ahead and the `gitleaks` check ignore file names with unusual quoting.
- Aliases defined earlier with `git config alias.x` are not followed.
- If `gitleaks` is installed but exits with an error, the commit is blocked until you fix it or run `git config autopilot.enabled false`.

## Known limits

- Windows is untested. The hooks are bash scripts and need Git Bash.
- Claude Code's built-in checkpoints don't cover edits made through Bash commands.
- Skills don't always trigger by themselves. If nothing happens, just ask ("wrap up", "go back").
- The secret scan uses a regex list and is not exhaustive. If `gitleaks` is installed, it also runs as a second check.
- Tested with English and Chinese only.

## Development

```
bash tests/run.sh          # hook test suite
claude plugin validate .   # check the plugin manifests
```

## License

MIT. See [LICENSE](LICENSE).
