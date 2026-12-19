# gitstatus

`gitstatus` is a standalone Bash script for checking Git repositories and reviewing changes before a commit or squash.

```bash
gitstatus                         # Detailed status of this repo, or a workspace scan
gitstatus --list ~/Workspace      # One line per repository
gitstatus --list --offline .      # Use cached Git refs without contacting remotes
gitstatus --commit .              # Review files, stage, commit and optionally push
gitstatus --squash .              # Combine unpushed commits and optionally push
gitstatus --models                # List local model choices
gitstatus --commit --pick-model . # Choose a model for this run
```

## Install

Copy or symlink the executable anywhere on your `PATH`. It has no runtime dependency on the other files in this repository.

```bash
chmod +x ./gitstatus
ln -sf "$(pwd)/gitstatus" /usr/local/bin/gitstatus
```

- Status and `--list` need Bash 3.2+ and Git.
- `--commit` and `--squash` also need `curl`, `jq` and `OPENAI_API_KEY`.
- `--models` and standalone `--pick-model` work offline without an API key. They use `jq` to read optional Codex metadata. You can use `gitstatus` without installing Codex.

## Choose a repository

The path defaults to `.`. A repository root selects just that repository. In an ordinary subdirectory, detailed status, `--commit` and `--squash` use the nearest repository. Detailed status includes the branch, upstream, staged, unstaged, untracked and conflicted files, unpushed commits and diffstats.

`--list` prints one line per repository. If an ordinary subdirectory contains immediate child repositories or linked worktrees, it lists the enclosing repo first with `(parent)` after its name, then each child. This works even when the parent tracks only a file like `projects/.gitkeep` and ignores the child repos.

If the path is outside a repository or the enclosing repository ignores the directory itself, `gitstatus` scans **only the immediate children** for repository roots and linked worktrees. All scans skip bare repositories and do not recurse.

For example, suppose `parent/.gitignore` contains `/projects/` and `projects/` holds two independent clones named `api` and `web`.

```bash
gitstatus parent                    # Details for parent
gitstatus --list parent/projects    # One line each for api and web
gitstatus parent/projects/web/src   # Details for web
gitstatus --commit parent/projects/api
```

You can also run `gitstatus` from inside `projects/`. Both `--commit` and `--squash` accept a workspace only when it contains exactly one immediate repo. With zero or multiple repos they stop before making an API request or changing Git state. A gitignored workspace never falls back to the parent repo.

## Live and offline status

Both `gitstatus` and `gitstatus --list` check the current branch's configured upstream on the Git remote by default. Each checks the repositories it displays. For example, if `console` tracks `games/.gitkeep` and `games/` contains two clones, `gitstatus console/games` checks only `console`. The same command with `--list` checks all three.

In a line like `game | main | +0/-1 origin/main | clean`, the local branch is zero commits ahead and one behind. `clean` describes the working tree. A branch without an upstream or a detached checkout shows `no-upstream`. An upstream that is another local branch is compared locally.

`gitstatus` reads the advertised branch tip with `git ls-remote`. If the commit is missing locally, it requests commit history in a temporary bare repository and removes it after comparison. Servers that ignore Git's object filter may transfer file contents too. Status checks leave your branches, remote-tracking refs, index and `FETCH_HEAD` unchanged.

If a remote is unreachable or the upstream branch is missing, the affected row shows `remote error`. The command reports the problem on stderr, finishes the remaining repositories and exits with a nonzero status. Check your connection, credentials and upstream settings, or use `--offline`.

```bash
gitstatus --offline
gitstatus --list --offline ~/Workspace
```

`--offline` uses cached Git refs, which may be stale. For example, an offline run can still say `synced` after a live check finds a newer commit. Run `git fetch` in that repo when you want to update the cache.

## Choose a model

The default is [GPT-6.2 Sol](https://developers.openai.com/api/docs/models/gpt-6.2-sol) (`gpt-6.2-sol`), defined by `DEFAULT_OPENAI_MODEL` in the script. The picker is opt-in. Existing commit and squash commands keep their usual prompts.

```bash
gitstatus --models                          # Also available as --list-models
gitstatus --pick-model                      # Print the chosen ID to stdout
gitstatus --commit --pick-model .
gitstatus --squash --model gpt-6-luna .
gitstatus --commit -m gpt-6.1-terra .
```

- `--model ID`, `--model=ID` or `-m ID` uses the specified ID for this run. Custom IDs work even if absent from the list.
- `--pick-model` accepts a number or a model ID. Enter keeps the current model. Type `q` or send EOF to cancel. The menu goes to stderr, so a standalone selection can be captured in a shell variable.
- Without a selection, `GITSTATUS_OPENAI_MODEL` overrides the default. Every request in the same run uses the same model. No choice is saved to disk.

You can reuse a selection for the rest of your shell session.

```bash
model="$(gitstatus --pick-model)" && export GITSTATUS_OPENAI_MODEL="$model"
```

### Where the list comes from

The picker reads [Codex's local model cache](https://github.com/openai/codex/blob/main/codex-rs/models-manager/src/manager.rs) at `$CODEX_HOME/models_cache.json`, normally `~/.codex/models_cache.json`. Set `GITSTATUS_CODEX_MODELS_FILE` to use a specific cache or compatible JSON file. The menu uses the entries in `models`, orders them by priority, removes duplicate IDs and skips hidden or API-ineligible entries.

If the file is missing, unreadable, malformed or has no usable entries, or if `jq` is unavailable, the menu offers the built-in default and any environment override. You can still type a model ID. Listing and picking never refresh the cache, read Codex credentials or contact a service. Cached entries may be stale and do not guarantee access with your API key.

## Commit and squash

Both workflows check the Git upstream before review. If the check fails, they stop before sending an API request or changing files or commits. `--offline` skips Git remote checks and push prompts. **These workflows still call the configured Responses API** for AI summaries and commit messages.

### `gitstatus --commit [--offline] [path]`

1. Sends each unstaged tracked file's diff and each untracked file's content to the configured Responses API for a short summary, **before** asking whether to stage it.
2. Stages only the files you accept. Previously staged changes are included. If nothing is staged, the command stops.
3. Sends the staged diff for a summary and a suggested one-line commit message.
4. Lets you accept or edit the message, creates the commit and offers to push if there is an upstream.

### `gitstatus --squash [--offline] [path]`

1. Requires a clean working tree and a branch ahead of its upstream with no commits behind it. If the live upstream differs from the cached ref, fetch and review the changes first. If the unpushed commits cancel each other out, the command stops before sending a request.
2. Shows the unpushed commits and sends their log and diffstat to the configured Responses API for a suggested message.
3. Lets you edit the message and asks for confirmation before replacing the local unpushed commits with one commit.
4. Rechecks the branch, upstream and working tree before rewriting history. If a hook rejects the new commit, the script restores the original branch tip provided nothing else has moved it.
5. Offers to push the new commit to the upstream branch.

Both workflows include the repository path in prompts. Check the files and endpoint before starting. Status and `--list` never contact the Responses API.

## Configuration

| Variable | Effect |
| --- | --- |
| `OPENAI_API_KEY` | API key for commit and squash requests |
| `GITSTATUS_OPENAI_MODEL` | Model ID for runs without an explicit selection |
| `GITSTATUS_CODEX_MODELS_FILE` | Path to optional Codex model metadata |
| `GITSTATUS_OPENAI_API_BASE` | API base, defaults to `https://api.openai.com/v1`. The script appends `/responses` |
| `GITSTATUS_OPENAI_TIMEOUT_SECONDS` | Request timeout, defaults to 90 seconds |
| `GITSTATUS_OPENAI_MAX_INPUT_CHARS` | Limit on each diff or squash summary input, defaults to 18,000 characters |
| `GITSTATUS_COLOR` | `auto` for terminals, `always` to force ANSI styling, or `never` to disable it |
| `NO_COLOR` | Any nonempty value disables color unless `GITSTATUS_COLOR=always` |

## Checks

Run `./scripts/check.sh` with Bash, Git, Python 3, `curl` and `jq`. It checks shell syntax and runs smoke tests with temporary repositories, local Git remotes, worktrees, model caches and a loopback mock Responses server. Tests cover live and offline comparisons, remote failures and the model sent on each request. They never contact the live OpenAI API.
