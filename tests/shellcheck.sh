#!/bin/bash
# Run shellcheck on every shell script in the repo (0 warnings expected):
# bash tests/shellcheck.sh
set -euo pipefail
cd "$(dirname "$0")/.."
scripts=(env.rc tests/shellcheck.sh tests/smoke.sh tests/test_env.sh)
shellcheck -x -s bash "${scripts[@]}"
echo "shellcheck: ${#scripts[@]} scripts clean"
