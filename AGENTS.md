# AGENTS

## Project rules

- Keep `gitstatus` standalone and executable-location agnostic.
- Target Bash 3.2 compatibility. Do not introduce associative arrays, namerefs, `mapfile`, or Bash 4+ features.
- The default OpenAI model alias must stay centralized in exactly one constant: `DEFAULT_OPENAI_MODEL`.
- `--commit` and `--squash` should remain testable against the local mock server through `GITSTATUS_OPENAI_API_BASE`.
- Preserve color support through `GITSTATUS_COLOR` and `NO_COLOR`, and keep `--list` output to exactly one line per repo.

## Verification

- Run `./scripts/check.sh` after changes.
- Smoke tests must not hit the live OpenAI API.
- Prefer extending the existing smoke tests with temporary repos over adding brittle fixture repos.
