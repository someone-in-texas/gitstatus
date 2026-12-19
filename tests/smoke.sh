#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(
  cd "$(dirname "${BASH_SOURCE[0]}")/.." >/dev/null 2>&1
  pwd -P
)"
SCRIPT="${ROOT_DIR}/gitstatus"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/gitstatus-smoke.XXXXXX")"
MOCK_SERVER_PID=""
REQUEST_LOG="${TMP_DIR}/requests.jsonl"
DEFAULT_MODEL="$(sed -n 's/^DEFAULT_OPENAI_MODEL="\(.*\)"$/\1/p' "$SCRIPT")"

cleanup() {
  if [[ -n "$MOCK_SERVER_PID" ]] && kill -0 "$MOCK_SERVER_PID" >/dev/null 2>&1; then
    kill "$MOCK_SERVER_PID" >/dev/null 2>&1 || true
    wait "$MOCK_SERVER_PID" 2>/dev/null || true
  fi
  rm -rf "$TMP_DIR"
}

trap cleanup EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

strip_ansi() {
  printf '%s' "$1" | sed $'s/\x1b\\[[0-9;]*m//g'
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  [[ "$haystack" == *"$needle"* ]] || fail "Expected output to contain: $needle"
}

assert_excludes() {
  [[ "$1" != *"$2"* ]] || fail "Unexpected output: $2"
}

assert_fails() {
  local expected="$1" output
  shift
  if output="$("$@" 2>&1)"; then
    fail "Expected failure: $*"
  fi
  assert_contains "$output" "$expected"
}

assert_requests() {
  local count="$1" model="$2"
  jq -es --argjson count "$count" --arg model "$model" \
    'length == $count and all(.[]; .model == $model)' "$REQUEST_LOG" >/dev/null \
    || fail "Expected $count requests using $model"
}

assert_has_ansi() {
  local haystack="$1"
  [[ "$haystack" == *$'\033['* ]] || fail "Expected ANSI formatting in output"
}

assert_equals() {
  local expected="$1"
  local actual="$2"
  [[ "$expected" == "$actual" ]] || fail "Expected [$expected] but got [$actual]"
}

setup_git_identity() {
  git -C "$1" config user.name "Smoke Test"
  git -C "$1" config user.email "smoke@example.com"
}

start_mock_server() {
  local port_file="${TMP_DIR}/port" port tries=0
  : > "$REQUEST_LOG"
  python3 "${ROOT_DIR}/tests/mock_openai_server.py" 0 "$REQUEST_LOG" > "$port_file" &
  MOCK_SERVER_PID="$!"
  until [[ -s "$port_file" ]]; do
    tries=$((tries + 1))
    if [[ "$tries" -ge 100 ]] || ! kill -0 "$MOCK_SERVER_PID"; then
      fail "Mock server failed to start"
    fi
    sleep 0.05
  done
  read -r port < "$port_file"
  export OPENAI_API_KEY="test-key"
  export GITSTATUS_OPENAI_API_BASE="http://127.0.0.1:${port}/v1"
  export NO_PROXY=127.0.0.1 no_proxy=127.0.0.1
}

create_remote_and_clone() {
  local name="$1"
  local remote_dir="${TMP_DIR}/${name}-remote.git"
  local work_dir="${TMP_DIR}/${name}"

  git -c init.defaultBranch=main init --bare "$remote_dir" >/dev/null
  git clone "$remote_dir" "$work_dir" >/dev/null
  setup_git_identity "$work_dir"
  printf 'base\n' > "${work_dir}/README.md"
  git -C "$work_dir" add README.md
  git -C "$work_dir" commit -m "Initial commit" >/dev/null
  git -C "$work_dir" push -u origin HEAD >/dev/null
  printf '%s\n' "$work_dir"
}

move_scan_repo() {
  local source="$1" target="$2"
  mv "$source" "$target"
  mv "$source-remote.git" "$target-remote.git"
  git -C "$target" remote set-url origin "$target-remote.git"
}

test_workspace_scan() {
  local scan_root="${TMP_DIR}/scan"
  local synced_repo dirty_repo output clean_output

  mkdir -p "$scan_root"
  synced_repo="$(create_remote_and_clone "scan-synced")"
  dirty_repo="$(create_remote_and_clone "scan-dirty")"

  move_scan_repo "$synced_repo" "$scan_root/synced-repo"
  move_scan_repo "$dirty_repo" "$scan_root/dirty-repo"

  printf 'dirty\n' >> "${scan_root}/dirty-repo/README.md"
  printf 'new file\n' > "${scan_root}/dirty-repo/new.txt"

  output="$(GITSTATUS_COLOR=always "$SCRIPT" "$scan_root")"
  clean_output="$(strip_ansi "$output")"
  assert_has_ansi "$output"
  assert_contains "$clean_output" "synced-repo"
  assert_contains "$clean_output" "clean and synced with origin/"
  assert_contains "$clean_output" "dirty-repo"
  assert_contains "$clean_output" "unstaged"
  assert_contains "$clean_output" "untracked"
}

test_repo_detail() {
  local repo output clean_output

  repo="$(create_remote_and_clone "detail")"
  printf 'change one\n' >> "${repo}/README.md"
  printf 'tracked staged\n' > "${repo}/tracked.txt"
  git -C "$repo" add tracked.txt
  printf 'untracked\n' > "${repo}/untracked.txt"
  git -C "$repo" commit -m "Add tracked file" >/dev/null

  output="$(GITSTATUS_COLOR=always "$SCRIPT" "$repo")"
  clean_output="$(strip_ansi "$output")"
  assert_has_ansi "$output"
  assert_contains "$clean_output" "Repository: detail"
  assert_contains "$clean_output" "Unstaged files:"
  assert_contains "$clean_output" "Untracked files:"
  assert_contains "$clean_output" "Unpushed commits:"
}

test_list_mode() {
  local scan_root="${TMP_DIR}/list-scan"
  local synced_repo dirty_repo output clean_output line_count

  mkdir -p "$scan_root"
  synced_repo="$(create_remote_and_clone "list-synced")"
  dirty_repo="$(create_remote_and_clone "list-dirty")"

  move_scan_repo "$synced_repo" "$scan_root/synced-repo"
  move_scan_repo "$dirty_repo" "$scan_root/dirty-repo"

  printf 'dirty\n' >> "${scan_root}/dirty-repo/README.md"
  printf 'new file\n' > "${scan_root}/dirty-repo/new.txt"

  output="$(GITSTATUS_COLOR=always "$SCRIPT" --list "$scan_root")"
  clean_output="$(strip_ansi "$output")"
  line_count="$(printf '%s\n' "$clean_output" | awk 'NF { count += 1 } END { print count + 0 }')"

  assert_has_ansi "$output"
  assert_equals "2" "$line_count"
  assert_contains "$clean_output" "synced-repo | main | synced origin/main | clean"
  assert_contains "$clean_output" "dirty-repo | main | synced origin/main | dirty s:0 u:1 ?:1 !:0"

  local unusual="$scan_root/"$'line\nbreak\n'
  git -c init.defaultBranch=main init -q "$unusual"
  output="$("$SCRIPT" --list "$scan_root")"
  assert_equals "3" "$(printf '%s\n' "$output" | awk 'END {print NR}')"
  assert_contains "$output" 'line\nbreak\n | main'
  assert_equals 'line\nbreak\n | main | no-upstream | clean' "$("$SCRIPT" --list "$unusual")"
}

test_list_tracked_workspace() {
  local parent="$TMP_DIR/console" workspace child output plain
  local parent_line="console (parent) | main | no-upstream | clean"
  local child_line="child repo | main | no-upstream | dirty s:0 u:0 ?:1 !:0"
  workspace="$parent/my projects"
  child="$workspace/child repo"
  git -c init.defaultBranch=main init -q "$parent"
  setup_git_identity "$parent"
  mkdir -p "$workspace"
  printf '/my projects/*\n!/my projects/.gitkeep\n/other/\n' > "$parent/.gitignore"
  : > "$workspace/.gitkeep"
  git -C "$parent" add .gitignore 'my projects/.gitkeep'
  git -C "$parent" commit -qm "Track the workspace placeholder"

  # A repo root and a subdirectory without immediate repos each list just the repo.
  git -c init.defaultBranch=main init -q "$parent/other"
  git -c init.defaultBranch=main init -q "$workspace/ordinary/deeper"
  assert_equals "console | main | no-upstream | clean" "$("$SCRIPT" --list "$parent")"
  assert_equals "console | main | no-upstream | clean" "$("$SCRIPT" --list "$workspace")"

  : > "$REQUEST_LOG"
  git -c init.defaultBranch=main init -q "$child"
  : > "$child/new.txt"
  output="$("$SCRIPT" --list "$workspace")"
  assert_equals "$parent_line"$'\n'"$child_line" "$output"

  git -C "$parent" worktree add -q -b feature "$workspace/linked"
  output="$(cd "$workspace" && GITSTATUS_COLOR=always "$SCRIPT" --list)"
  assert_has_ansi "$output"
  plain="$(strip_ansi "$output")"
  assert_equals "3" "$(printf '%s\n' "$plain" | awk 'END {print NR}')"
  assert_equals "$parent_line" "${plain%%$'\n'*}"
  assert_contains "$plain" "$child_line"
  assert_contains "$plain" "linked | feature | no-upstream | clean"

  # Only listing expands the target to include the children.
  assert_contains "$("$SCRIPT" "$workspace")" "Repository: console"
  assert_fails "Nothing is staged for commit" "$SCRIPT" --commit "$workspace" </dev/null
  assert_fails "requires an upstream branch" "$SCRIPT" --squash "$workspace" </dev/null
  assert_requests 0 ""
}

test_live_sync() {
  local workspace="$TMP_DIR/remote scan" writer="$TMP_DIR/writer"
  local repo remote base tip output log="$TMP_DIR/git-trace"
  mkdir "$workspace"
  repo="$workspace/reader"
  remote="$repo-remote.git"
  move_scan_repo "$(create_remote_and_clone live)" "$repo"
  git -C "$repo" remote rename origin team
  git -C "$repo" branch -m local-work
  base="$(git -C "$repo" rev-parse HEAD)"
  git clone -q "$remote" "$writer"
  setup_git_identity "$writer"
  printf 'from another clone\n' >> "$writer/README.md"
  git -C "$writer" commit -qam "Remote change"
  git -C "$writer" push -q origin main
  tip="$(git -C "$writer" rev-parse HEAD)"

  # The server has advanced. The cached upstream and working tree must stay put.
  : > "$REQUEST_LOG"
  assert_equals "reader | local-work | +0/-1 team/main | clean" "$("$SCRIPT" --list "$workspace")"
  assert_contains "$("$SCRIPT" "$repo")" "ahead 0, behind 1 relative to team/main"
  assert_contains "$("$SCRIPT" "$workspace")" "ahead 0, behind 1 relative to team/main"
  assert_equals "$base" "$(git -C "$repo" rev-parse HEAD)"
  assert_equals "$base" "$(git -C "$repo" rev-parse '@{upstream}')"
  [[ ! -e "$repo/.git/FETCH_HEAD" ]] || fail "Status wrote FETCH_HEAD"
  if git -C "$repo" cat-file -e "$tip" 2>/dev/null; then
    fail "Status stored remote commits in the checked repo"
  fi

  output="$(GIT_TRACE="$log" "$SCRIPT" --offline --list "$workspace")"
  assert_equals "reader | local-work | synced team/main | clean" "$output"
  assert_contains "$(GIT_TRACE="$log" "$SCRIPT" --offline "$repo")" "synced with team/main"
  assert_excludes "$(cat "$log")" "ls-remote"
  assert_excludes "$(cat "$log")" "git fetch"

  # The linked checkout has a remote that exists only in its own configuration.
  local linked="$TMP_DIR/linked-reader"
  git -C "$repo" worktree add -q -b preview "$linked"
  git -C "$repo" config extensions.worktreeConfig true
  git -C "$linked" config --worktree remote.preview.url "$remote"
  git -C "$linked" config --worktree remote.preview.fetch '+refs/heads/*:refs/remotes/preview/*'
  git -C "$linked" config --worktree branch.preview.remote preview
  git -C "$linked" config --worktree branch.preview.merge refs/heads/main
  assert_contains "$("$SCRIPT" --list "$linked")" "+0/-1 preview/main"

  printf 'local change\n' > "$repo/local"
  git -C "$repo" add local
  git -C "$repo" commit -qm "Local change"
  assert_equals "reader | local-work | +1/-1 team/main | clean" "$("$SCRIPT" --list "$repo")"
  output="$("$SCRIPT" "$repo")"
  assert_contains "$output" "ahead 1, behind 1 relative to team/main"
  assert_contains "$output" "Local change"
  assert_excludes "$output" "Remote change"
  assert_fails "team/main changed on the remote" "$SCRIPT" --squash "$repo" </dev/null
  assert_requests 0 ""

  # Go beyond the initial history window on a server supporting commit filters.
  local tree i
  git -C "$remote" config uploadpack.allowFilter true
  tree="$(git -C "$writer" rev-parse 'HEAD^{tree}')"
  for i in {1..35}; do
    tip="$(git -C "$writer" commit-tree "$tree" -p "$tip" -m "Update $i")"
  done
  git -C "$writer" push -q origin "$tip:refs/heads/main"
  assert_contains "$("$SCRIPT" --list "$repo")" "+1/-36 team/main"
  assert_equals "$base" "$(git -C "$repo" rev-parse '@{upstream}')"
}

test_remote_errors() {
  local workspace="$TMP_DIR/unavailable" repo output err="$TMP_DIR/remote-error"
  mkdir "$workspace"
  repo="$workspace/broken"
  move_scan_repo "$(create_remote_and_clone missing)" "$repo"
  move_scan_repo "$(create_remote_and_clone reachable)" "$workspace/healthy"
  git -C "$repo" remote set-url origin "$TMP_DIR/missing-remote"
  printf 'still report local changes\n' >> "$repo/README.md"
  : > "$REQUEST_LOG"

  if output="$("$SCRIPT" --list "$workspace" 2>"$err")"; then
    fail "An unreachable remote must fail the scan"
  fi
  assert_equals "2" "$(printf '%s\n' "$output" | awk 'END {print NR}')"
  assert_contains "$output" "broken | main | remote error origin/main | dirty s:0 u:1 ?:0 !:0"
  assert_contains "$output" "healthy | main | synced origin/main | clean"
  assert_contains "$(cat "$err")" "Error:"
  assert_contains "$(cat "$err")" "broken"
  assert_contains "$(cat "$err")" "Fix the connection"
  assert_contains "$(cat "$err")" "--offline"
  assert_fails "--offline" "$SCRIPT" "$repo"
  assert_fails "--offline" "$SCRIPT" "$workspace"
  assert_fails "--offline" "$SCRIPT" --commit "$repo" </dev/null
  assert_fails "--offline" "$SCRIPT" --squash "$repo" </dev/null
  assert_requests 0 ""
  assert_contains "$("$SCRIPT" --list "$repo" --offline)" "synced origin/main | dirty"

  # Offline workflows may still use the mock API, but never check or push to Git.
  local trace="$TMP_DIR/offline-workflows"
  output="$(printf 'y\n\ny\n' | GIT_TRACE="$trace" "$SCRIPT" --commit --offline "$repo")"
  assert_contains "$output" "Commit complete."
  assert_contains "$output" "pushed: no"
  assert_requests 3 "$DEFAULT_MODEL"
  printf 'another change\n' >> "$repo/README.md"
  git -C "$repo" commit -qam "Another change"
  : > "$REQUEST_LOG"
  output="$(printf '\ny\ny\n' | GIT_TRACE="$trace" "$SCRIPT" --offline --squash "$repo")"
  assert_contains "$output" "Squash complete."
  assert_contains "$output" "pushed: no"
  assert_requests 1 "$DEFAULT_MODEL"
  assert_excludes "$(cat "$trace")" "ls-remote"
  assert_excludes "$(cat "$trace")" "git fetch"
  assert_excludes "$(cat "$trace")" "git push"

  # A missing branch is different from a branch with no upstream.
  git -C "$repo" remote set-url origin "$workspace/healthy-remote.git"
  git -C "$repo" config branch.main.merge refs/heads/deleted
  assert_fails "origin/deleted" "$SCRIPT" --list "$repo"
}

test_commit_flow() {
  local repo output clean_output status_line committed_message

  repo="$(create_remote_and_clone "commit-flow")"
  printf 'accepted change\n' >> "${repo}/README.md"
  printf 'skip me\n' > "${repo}/skip.txt"

  : > "$REQUEST_LOG"
  output="$(
    printf 'y\nn\n\nn\n' | \
      GITSTATUS_COLOR=always \
      "$SCRIPT" --commit "$repo"
  )"

  assert_requests 4 "$DEFAULT_MODEL"
  jq -es 'all(.[]; .reasoning.effort == "low" and .max_output_tokens > 300
           and (.input[1].content[0].text | contains("\n\nRepository: ")))' "$REQUEST_LOG" >/dev/null \
    || fail "Unexpected GPT-6 request settings or prompt formatting"
  clean_output="$(strip_ansi "$output")"
  committed_message="$(git -C "$repo" log -1 --pretty=%s)"
  status_line="$(git -C "$repo" status --short)"
  assert_has_ansi "$output"
  assert_contains "$clean_output" "Commit complete."
  assert_equals "feat: update selected files" "$committed_message"
  assert_contains "$status_line" "?? skip.txt"
}

test_commit_flow_with_existing_staged_changes() {
  local repo output clean_output committed_message status_line

  repo="$(create_remote_and_clone "commit-staged-only")"
  printf 'staged only\n' >> "${repo}/README.md"
  git -C "$repo" add README.md

  : > "$REQUEST_LOG"
  output="$(
    printf '\nn\n' | \
      GITSTATUS_OPENAI_MODEL="custom-model" \
      GITSTATUS_COLOR=always \
      "$SCRIPT" --commit "$repo"
  )"

  assert_requests 2 "custom-model"
  jq -es 'all(.[]; .max_output_tokens == 300 and (has("reasoning") | not))' "$REQUEST_LOG" >/dev/null \
    || fail "Unexpected request settings for a custom model"
  clean_output="$(strip_ansi "$output")"
  committed_message="$(git -C "$repo" log -1 --pretty=%s)"
  status_line="$(git -C "$repo" status --short)"
  assert_has_ansi "$output"
  assert_contains "$clean_output" "No unstaged or untracked files to review."
  assert_contains "$clean_output" "Commit complete."
  assert_equals "feat: update selected files" "$committed_message"
  assert_equals "" "$status_line"
}

test_squash_flow() {
  local repo output clean_output message ahead_count head hook

  repo="$(create_remote_and_clone "squash-flow")"
  printf 'one\n' >> "${repo}/README.md"
  git -C "$repo" commit -am "First local change" >/dev/null
  printf 'two\n' >> "${repo}/README.md"
  git -C "$repo" commit -am "Second local change" >/dev/null

  head="$(git -C "$repo" rev-parse HEAD)"
  hook="$repo/.git/hooks/pre-commit"
  mkdir -p "$repo/.git/hooks"
  printf '#!/bin/sh\nexit 1\n' > "$hook"
  chmod +x "$hook"
  assert_fails "Restored the original commits" "$SCRIPT" --squash "$repo" <<< $'\ny\nn'
  assert_equals "$head" "$(git -C "$repo" rev-parse HEAD)"
  assert_equals "" "$(git -C "$repo" status --short)"
  rm "$hook"

  : > "$REQUEST_LOG"
  output="$(
    printf '\ny\nn\n' | \
      GITSTATUS_COLOR=always \
      "$SCRIPT" --squash "$repo"
  )"

  assert_requests 1 "$DEFAULT_MODEL"
  clean_output="$(strip_ansi "$output")"
  message="$(git -C "$repo" log -1 --pretty=%s)"
  ahead_count="$(git -C "$repo" rev-list --count '@{upstream}..HEAD')"
  assert_has_ansi "$output"
  assert_contains "$clean_output" "Squash complete."
  assert_equals "refactor: consolidate local commits" "$message"
  assert_equals "1" "$ahead_count"

  git -C "$repo" revert --no-edit HEAD >/dev/null
  head="$(git -C "$repo" rev-parse HEAD)"
  : > "$REQUEST_LOG"
  assert_fails "no net changes" "$SCRIPT" --squash "$repo" <<< $'\ny\nn'
  assert_equals "$head" "$(git -C "$repo" rev-parse HEAD)"
  assert_requests 0 ""
}

write_model_cache() {
  cat > "$1" <<'JSON'
{"models": [
  {"slug":"mock-large","visibility":"list","priority":8,"supported_in_api":true,"display_name":"Large"},
  {"slug":"hidden","visibility":"hide","priority":0},
  {"slug":"not-api","supported_in_api":false,"visibility":"list"},
  {"slug":"mock-fast","visibility":"list","priority":1,"description":"Fast\nand simple"},
  {"slug":"mock-large","priority":9,"description":"duplicate"},
  {"slug":"malformed\nmodel"}, {"slug":null}, {}, 4
]}
JSON
}

test_model_options() {
  local cache="${CODEX_HOME}/models_cache.json" output menu="${TMP_DIR}/menu" bad
  local standalone="${TMP_DIR}/standalone"
  cp "$SCRIPT" "$standalone"
  [[ "$DEFAULT_MODEL" == gpt-6.* ]] || fail "Expected a GPT-6.x default model"
  : > "$REQUEST_LOG"

  # The standalone copy works without an API key, a Codex installation or a cache.
  output="$(OPENAI_API_KEY='' "$standalone" --models)"
  assert_contains "$output" "$DEFAULT_MODEL [default] [current]"
  assert_equals "$DEFAULT_MODEL" "$(printf '\n' | "$standalone" --pick-model 2>"$menu")"
  assert_equals "local-model" "$(printf 'local-model\n' | "$standalone" --pick-model 2>"$menu")"
  for bad in '{bad json' '{"models":[]}' '{"models":[{"slug":"none","visibility":"hide"}]}' '{"models":{}}'; do
    printf '%s\n' "$bad" > "$cache"
    output="$(GITSTATUS_OPENAI_MODEL=my-model "$standalone" --models)"
    assert_contains "$output" "$DEFAULT_MODEL [default]"
    assert_contains "$output" "my-model [current]"
  done

  write_model_cache "$cache"
  mkdir "$TMP_DIR/no-jq"
  ln -s "$(command -v bash)" "$TMP_DIR/no-jq/bash"
  ln -s "$(command -v basename)" "$TMP_DIR/no-jq/basename"
  output="$(PATH="$TMP_DIR/no-jq" "$standalone" --models)"
  assert_contains "$output" "$DEFAULT_MODEL [default]"
  assert_excludes "$output" "mock-fast"
  output="$(OPENAI_API_KEY='' GITSTATUS_OPENAI_MODEL=mock-large "$standalone" --list-models)"
  assert_equals " 1) mock-fast  Fast and simple
 2) mock-large [current]  Large" "$output"
  output="$(printf '99\n2\n' | GITSTATUS_COLOR=always "$standalone" --pick-model 2>"$menu")"
  assert_equals "mock-large" "$output"
  assert_contains "$(cat "$menu")" "Enter a listed number"
  assert_has_ansi "$(cat "$menu")"
  output="$(printf '\n' | GITSTATUS_OPENAI_MODEL=my-model "$standalone" --pick-model 2>"$menu")"
  assert_equals "my-model" "$output"
  assert_fails "cancelled" "$standalone" --pick-model </dev/null
  assert_fails "requires a model ID" "$standalone" --commit --model
  assert_fails "requires a model ID" "$standalone" --model --squash
  assert_fails "only one" "$standalone" --commit -m manual --pick-model
  assert_fails "require --commit" "$standalone" --list --pick-model
  assert_fails "on its own" "$standalone" --models .

  mkdir -p "$HOME/.codex"
  mv "$cache" "$HOME/.codex/models_cache.json"
  assert_contains "$(CODEX_HOME='' "$standalone" --models)" "mock-fast"
  assert_contains "$(GITSTATUS_CODEX_MODELS_FILE="$HOME/.codex/models_cache.json" "$standalone" --models)" "mock-fast"
  assert_requests 0 ""
}

test_ignored_workspace() {
  local parent workspace child linked output parent_head parent_index head
  local odd_name=$'report\t1.md'
  parent="$(create_remote_and_clone outer)"
  workspace="$parent/my workspace"
  child="$workspace/inner repo"
  linked="$workspace/linked"
  mkdir -p "$workspace/ordinary" "$parent/src" "$parent/empty"
  printf '/my workspace/\n/empty/*\n' > "$parent/.gitignore"
  git -C "$parent" add .gitignore
  git -C "$parent" commit -m "Ignore local workspaces" >/dev/null
  printf 'Leave staged in parent\n' >> "$parent/README.md"
  git -C "$parent" add README.md
  parent_head="$(git -C "$parent" rev-parse HEAD)"
  parent_index="$(git -C "$parent" write-tree)"

  : > "$REQUEST_LOG"
  assert_contains "$("$SCRIPT" "$parent/src")" "Repository: outer"
  assert_contains "$("$SCRIPT" "$parent/empty")" "No git repositories found"
  assert_equals "" "$("$SCRIPT" --list "$workspace" 2>/dev/null)"
  assert_fails "does not resolve" "$SCRIPT" --commit "$workspace" </dev/null
  assert_fails "does not resolve" "$SCRIPT" --squash "$workspace" </dev/null

  mv "$(create_remote_and_clone inner)" "$child"
  mkdir "$child/src"
  git -C "$child" worktree add -q -b feature "$linked"
  git -c init.defaultBranch=main init -q --bare "$workspace/bare.git"
  git -c init.defaultBranch=main init -q "$workspace/ordinary/deeper"
  ln -s "$workspace" "$TMP_DIR/workspace-link"

  output="$(cd "$workspace" && NO_COLOR=1 GITSTATUS_COLOR=auto "$SCRIPT" --list)"
  assert_equals "2" "$(printf '%s\n' "$output" | awk 'END {print NR}')"
  assert_contains "$output" "inner repo | main | synced origin/main | clean"
  assert_contains "$output" "linked | feature | no-upstream | clean"
  assert_excludes "$output" $'\033['
  assert_excludes "$output" "outer"
  output="$("$SCRIPT" "$TMP_DIR/workspace-link")"
  assert_contains "$output" "inner repo"
  assert_contains "$output" "linked"
  assert_excludes "$output" "Repository: outer"
  assert_contains "$("$SCRIPT" "$child/src")" "Repository: inner repo"
  assert_contains "$("$SCRIPT" "$linked")" "Repository: linked"
  assert_fails "multiple repositories" "$SCRIPT" --commit --pick-model "$workspace" </dev/null
  assert_fails "multiple repositories" "$SCRIPT" --squash "$workspace" </dev/null
  git -C "$child" worktree remove "$linked"

  # One remaining child is the only permissible commit/squash target.
  write_model_cache "$CODEX_HOME/models_cache.json"
  head="$(git -C "$child" rev-parse HEAD)"
  printf 'Keep the wildcard literal\n' > "$child/note*.txt"
  printf 'Do not stage this file\n' > "$child/note2.txt"
  printf 'Keep this tab\n' > "$child/$odd_name"
  assert_fails "cancelled" "$SCRIPT" --pick-model --commit "$workspace" <<< q
  assert_requests 0 ""
  assert_equals "$head" "$(git -C "$child" rev-parse HEAD)"

  output="$(printf '2\ny\nn\ny\n  fix:   include   selected files  \nn\n' | \
    GITSTATUS_OPENAI_MODEL=env-model "$SCRIPT" --commit --pick-model "$workspace" 2>"$TMP_DIR/menu")"
  assert_contains "$output" "Commit complete."
  assert_requests 5 "mock-large"
  assert_equals "fix: include selected files" "$(git -C "$child" log -1 --pretty=%s)"
  assert_equals "?? note2.txt" "$(git -C "$child" status --short)"
  assert_equals "Keep this tab" "$(git -C "$child" show "HEAD:$odd_name")"
  jq -es '.[0].input[1].content[0].text | contains("Keep the wildcard literal")' "$REQUEST_LOG" >/dev/null \
    || fail "Missing diff for a file containing a wildcard"

  git -C "$child" add note2.txt
  git -C "$child" commit -qm "Second change"
  head="$(git -C "$child" rev-parse HEAD)"
  : > "$REQUEST_LOG"
  assert_fails "Incomplete response" "$SCRIPT" --squash --model=mock-incomplete "$workspace" </dev/null
  assert_requests 1 "mock-incomplete"
  assert_equals "$head" "$(git -C "$child" rev-parse HEAD)"
  : > "$REQUEST_LOG"
  output="$(printf '1\n\nn\n' | "$SCRIPT" --squash --pick-model "$workspace" 2>"$TMP_DIR/menu")"
  assert_contains "$output" "Aborted."
  assert_requests 1 "mock-fast"
  assert_equals "$head" "$(git -C "$child" rev-parse HEAD)"

  : > "$REQUEST_LOG"
  output="$(printf '\ny\nn\n' | GITSTATUS_OPENAI_MODEL=env-model \
    "$SCRIPT" --model custom/uncached --squash "$workspace")"
  assert_contains "$output" "Squash complete."
  assert_requests 1 "custom/uncached"
  assert_equals "1" "$(git -C "$child" rev-list --count '@{upstream}..HEAD')"
  assert_equals "$parent_head" "$(git -C "$parent" rev-parse HEAD)"
  assert_equals "$parent_index" "$(git -C "$parent" write-tree)"
}

main() {
  export HOME="${TMP_DIR}/home" CODEX_HOME="${TMP_DIR}/codex home"
  export GIT_CONFIG_GLOBAL=/dev/null GITSTATUS_COLOR=never
  unset GITSTATUS_OPENAI_MODEL GITSTATUS_CODEX_MODELS_FILE
  unset GITSTATUS_OPENAI_TIMEOUT_SECONDS GITSTATUS_OPENAI_MAX_INPUT_CHARS
  mkdir -p "$HOME" "$CODEX_HOME"
  start_mock_server
  test_workspace_scan
  test_repo_detail
  test_list_mode
  test_list_tracked_workspace
  test_live_sync
  test_remote_errors
  test_commit_flow
  test_commit_flow_with_existing_staged_changes
  test_squash_flow
  test_model_options
  test_ignored_workspace
  printf 'Smoke tests passed.\n'
}

main "$@"
