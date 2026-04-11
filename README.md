# gitstatus

`gitstatus` is a standalone Bash script for checking repository health across a workspace and for driving two interactive workflows:

- `gitstatus [path]` reports git state for a single repo or all first-level repos under a directory.
- `gitstatus --list [path]` prints a compact one-line-per-repo summary.
- `gitstatus --commit [path]` reviews unstaged files with OpenAI summaries, stages selected files, suggests a commit message, commits, and optionally pushes.
- `gitstatus --squash [path]` summarizes unpushed commits, squashes them into one commit, and optionally pushes.

The script is self-contained and does not rely on its install location. You can symlink or copy it anywhere on your `PATH`.

## Requirements

- `bash` 3.2+
- `git`
- `curl` and `jq` for `--commit` and `--squash`
- `OPENAI_API_KEY` for `--commit` and `--squash`

## Install

```bash
chmod +x ./gitstatus
ln -sf "$(pwd)/gitstatus" /usr/local/bin/gitstatus
```

Any location on `PATH` works because the script does not use relative runtime paths.

## Usage

```bash
gitstatus
gitstatus .
gitstatus --list
gitstatus ~/Workspace/ai/openmd
gitstatus --commit .
gitstatus --squash ~/Workspace/ai/openmd
```

## Output behavior

- If the target path is inside a git repo, `gitstatus` reports detailed state for that repo.
- If the target path is not a repo, `gitstatus` scans first-level directories and prints compact summaries for directories that are repo roots.
- `--list` renders the same scan in a denser one-line format.
- Sync state is computed against the current local upstream reference. If you need the latest remote status, run `git fetch` first.
- Output is colorized by default when writing to a terminal.

Detailed repo mode lists:

- upstream sync state
- staged, unstaged, untracked, and conflicted file counts
- outstanding file lists
- unpushed commits
- staged and unstaged diffstat sections when present

## OpenAI configuration

`--commit` and `--squash` use the Responses API with a single model alias defined in one place in the script:

- `DEFAULT_OPENAI_MODEL="gpt-5.4-mini"`

Maintainers can change that constant without touching the rest of the integration. Optional overrides:

```bash
export OPENAI_API_KEY=...
export GITSTATUS_OPENAI_MODEL=gpt-5.4-mini
export GITSTATUS_OPENAI_API_BASE=https://api.openai.com/v1
export GITSTATUS_OPENAI_TIMEOUT_SECONDS=90
export GITSTATUS_OPENAI_MAX_INPUT_CHARS=18000
export GITSTATUS_COLOR=auto
```

Color control:

- `GITSTATUS_COLOR=auto` enables ANSI styling only on terminals.
- `GITSTATUS_COLOR=always` forces ANSI styling.
- `GITSTATUS_COLOR=never` or `NO_COLOR=1` disables ANSI styling.
- `GITSTATUS_COLOR=always` takes precedence over `NO_COLOR`.

## Commit flow

`gitstatus --commit [path]`

1. Finds unstaged tracked files plus untracked files.
2. Summarizes each file diff with OpenAI and prompts whether to stage it.
3. Stages all accepted files.
4. Summarizes the full staged diff in up to five bullets.
5. Suggests a one-line commit message.
6. Commits the staged changes.
7. Prompts to push to the configured upstream branch, when one exists.

Notes:

- Existing staged changes are preserved and included in the final commit.
- If nothing is staged after review, the command exits without committing.

## Squash flow

`gitstatus --squash [path]`

1. Requires a clean working tree and an upstream branch.
2. Lists unpushed commits with timestamps and subjects.
3. Uses OpenAI to suggest a single commit message.
4. Prompts for confirmation before rewriting the local unpushed commits into one commit.
5. Optionally pushes the new squashed commit to the upstream branch.

## Checks

Run the local check script:

```bash
./scripts/check.sh
```

It runs:

- `bash -n` syntax checks
- smoke tests that create temporary git repos and exercise `status`, `--list`, `--commit`, and `--squash`

The smoke tests use a local mock OpenAI server and do not call the real API.
