#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(
  cd "$(dirname "${BASH_SOURCE[0]}")/.." >/dev/null 2>&1
  pwd -P
)"

cd "$ROOT_DIR"

printf 'Running bash syntax checks...\n'
bash -n gitstatus
bash -n tests/smoke.sh

printf 'Running smoke tests...\n'
./tests/smoke.sh

printf 'All checks passed.\n'
