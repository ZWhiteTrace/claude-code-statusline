# CLAUDE.md — claude-code-statusline

This repo is **public**: everything committed here is published. How the scripts
work and how the tests are built is in `README.md`; this file only holds the rules
for changing them.

## Before committing

- **Fixtures must be synthetic or de-identified.** A real payload carries the
  session id, local paths, session name, and real cost and quota figures. Replace
  them before the file enters `tests/`; never commit a raw capture.
- **Run what CI runs**: `shellcheck -S warning $(git ls-files '*.sh')`. CI scans the
  whole tree, `tests/` included, so passing the tests is not enough.
- **Run the three suites with `/bin/bash`** (macOS bash 3.2, the shell users run):
  `tests/run_tests.sh`, `tests/test_subagent.sh`, `tests/test_usage_refresh.sh`.

## Hard rules

- **Never call `agy`** from a script or a test. Its terms forbid access from Claude
  Code; agy figures are only read from the payload agy's own status line saves.
  Both suites put a fake `agy` on `PATH` and fail if it is called. Keep that check.
- `usage-refresh.sh` sends `codex app-server` only the methods on its allow-list.
  `account/rateLimitResetCredit/consume` spends a reset credit and must stay rejected.
- Bash 3.2: no `mapfile`, no `wait -n`. Write `${var}` when a non-ASCII character
  follows a variable name, or `set -u` reads it as part of the name.
- Tests pin `STATUSLINE_USAGE_FILE`, `STATUSLINE_CODEX_FILE` and `STATUSLINE_AGY_FILE`.
  A new data source needs the same override, or the tests read the real files on
  the machine running them.

## Deploying

The installed copies are `~/.claude/statusline.sh`, `~/.claude/subagent-statusline.sh`
and `~/.claude/usage-refresh.sh`. Change the repo first, then copy; don't edit an
installed copy in place.
