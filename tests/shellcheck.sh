#!/bin/bash
# Run shellcheck on every shell script in the repo (0 warnings expected):
# bash tests/shellcheck.sh
set -euo pipefail
cd "$(dirname "$0")/.."
scripts=(
    env.rc
    container/tls/env.rc
    container/mcpo/env.rc
    container/llama/env.rc
    container/searxng/env.rc
    tests/shellcheck.sh
    tests/smoke.sh
    tests/test_env.sh
)
shellcheck -x -s bash "${scripts[@]}"

declare -A registered=()
for s in "${scripts[@]}"; do
    registered[$s]=1
done
unregistered=0
while IFS= read -r f; do
    f=${f#./}
    [ -z "${registered[$f]:-}" ] || continue
    echo "shellcheck.sh: unregistered shell script: $f (add to scripts)" >&2
    unregistered=$((unregistered + 1))
done < <(find env.rc container tests -type f \( -name '*.sh' -o -name '*.rc' \) 2>/dev/null | sort)
[ "$unregistered" -eq 0 ]

echo "shellcheck: ${#scripts[@]} scripts clean"
