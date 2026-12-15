# E2E results (v0.1)

Status: NOT RUN.

- `claude -p` first returned "Credit balance is too low"; on a later retry (2026-12-15) the CLI reported `Not logged in` (`claude auth status`: loggedIn false). AC-1..8 were not run with `claude --plugin-dir .` in a temp project.
- Covered instead: `bash tests/run.sh` (hook-level AC-1..5, 9 plus review regressions): 102 passed, 0 failed (after two security-review fix rounds, 405473d), also under /bin/bash 3.2. `claude plugin validate .`: passed.
- To do: in a temp project, `claude --plugin-dir <repo>` and walk AC-1..8 from the design doc; record pass/fail per AC here.
