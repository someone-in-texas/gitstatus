#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(
  cd "$(dirname "${BASH_SOURCE[0]}")/.." >/dev/null 2>&1
  pwd -P
)"
SCRIPT="${ROOT_DIR}/gitstatus"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/gitstatus-smoke.XXXXXX")"
MOCK_SERVER_PID=""
MOCK_PORT=""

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

choose_port() {
  python3 - <<'PY'
import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
}

start_mock_server() {
  MOCK_PORT="$(choose_port)"
  python3 "${ROOT_DIR}/tests/mock_openai_server.py" "$MOCK_PORT" &
  MOCK_SERVER_PID="$!"
  sleep 1
}

create_remote_and_clone() {
  local name="$1"
  local remote_dir="${TMP_DIR}/${name}-remote.git"
  local work_dir="${TMP_DIR}/${name}"

  git init --bare "$remote_dir" >/dev/null
  git clone "$remote_dir" "$work_dir" >/dev/null
  setup_git_identity "$work_dir"
  printf 'base\n' > "${work_dir}/README.md"
  git -C "$work_dir" add README.md
  git -C "$work_dir" commit -m "Initial commit" >/dev/null
  git -C "$work_dir" push -u origin HEAD >/dev/null
  printf '%s\n' "$work_dir"
}

test_workspace_scan() {
  local scan_root="${TMP_DIR}/scan"
  local synced_repo dirty_repo output clean_output

  mkdir -p "$scan_root"
  synced_repo="$(create_remote_and_clone "scan-synced")"
  dirty_repo="$(create_remote_and_clone "scan-dirty")"

  mv "$synced_repo" "${scan_root}/synced-repo"
  mv "${TMP_DIR}/scan-synced-remote.git" "${scan_root}/synced-repo-remote.git"
  mv "$dirty_repo" "${scan_root}/dirty-repo"
  mv "${TMP_DIR}/scan-dirty-remote.git" "${scan_root}/dirty-repo-remote.git"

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

  mv "$synced_repo" "${scan_root}/synced-repo"
  mv "${TMP_DIR}/list-synced-remote.git" "${scan_root}/synced-repo-remote.git"
  mv "$dirty_repo" "${scan_root}/dirty-repo"
  mv "${TMP_DIR}/list-dirty-remote.git" "${scan_root}/dirty-repo-remote.git"

  printf 'dirty\n' >> "${scan_root}/dirty-repo/README.md"
  printf 'new file\n' > "${scan_root}/dirty-repo/new.txt"

  output="$(GITSTATUS_COLOR=always "$SCRIPT" --list "$scan_root")"
  clean_output="$(strip_ansi "$output")"
  line_count="$(printf '%s\n' "$clean_output" | awk 'NF { count += 1 } END { print count + 0 }')"

  assert_has_ansi "$output"
  assert_equals "2" "$line_count"
  assert_contains "$clean_output" "synced-repo | main | synced origin/main | clean"
  assert_contains "$clean_output" "dirty-repo | main | synced origin/main | dirty s:0 u:1 ?:1 !:0"
}

test_commit_flow() {
  local repo output clean_output status_line committed_message

  repo="$(create_remote_and_clone "commit-flow")"
  printf 'accepted change\n' >> "${repo}/README.md"
  printf 'skip me\n' > "${repo}/skip.txt"

  output="$(
    printf 'y\nn\n\nn\n' | \
      OPENAI_API_KEY="test-key" \
      GITSTATUS_OPENAI_API_BASE="http://127.0.0.1:${MOCK_PORT}/v1" \
      GITSTATUS_COLOR=always \
      "$SCRIPT" --commit "$repo"
  )"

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

  output="$(
    printf '\nn\n' | \
      OPENAI_API_KEY="test-key" \
      GITSTATUS_OPENAI_API_BASE="http://127.0.0.1:${MOCK_PORT}/v1" \
      GITSTATUS_COLOR=always \
      "$SCRIPT" --commit "$repo"
  )"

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
  local repo output clean_output message ahead_count

  repo="$(create_remote_and_clone "squash-flow")"
  printf 'one\n' >> "${repo}/README.md"
  git -C "$repo" commit -am "First local change" >/dev/null
  printf 'two\n' >> "${repo}/README.md"
  git -C "$repo" commit -am "Second local change" >/dev/null

  output="$(
    printf '\ny\nn\n' | \
      OPENAI_API_KEY="test-key" \
      GITSTATUS_OPENAI_API_BASE="http://127.0.0.1:${MOCK_PORT}/v1" \
      GITSTATUS_COLOR=always \
      "$SCRIPT" --squash "$repo"
  )"

  clean_output="$(strip_ansi "$output")"
  message="$(git -C "$repo" log -1 --pretty=%s)"
  ahead_count="$(git -C "$repo" rev-list --count '@{upstream}..HEAD')"
  assert_has_ansi "$output"
  assert_contains "$clean_output" "Squash complete."
  assert_equals "refactor: consolidate local commits" "$message"
  assert_equals "1" "$ahead_count"
}

main() {
  chmod +x "$SCRIPT"
  start_mock_server
  test_workspace_scan
  test_repo_detail
  test_list_mode
  test_commit_flow
  test_commit_flow_with_existing_staged_changes
  test_squash_flow
  printf 'Smoke tests passed.\n'
}

main "$@"
