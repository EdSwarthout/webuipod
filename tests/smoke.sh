#!/bin/bash
# Smoke test of a running pod (after w_up): bash tests/smoke.sh
# Uses env.rc's settings (and .env). Checks Open WebUI's health on the host port, Open
# Terminal's API key (401 without, 200 with, from inside the pod), the seeded
# MACHINE_CONNECTIONS, that no secret is in the containers' configured env, that data
# files belong to you, and, with w_desktop, that the desktop reaches both on localhost.
# Prints ok/FAIL per check; never prints a secret.
# shellcheck disable=SC2016  # single-quoted snippets run in the containers
set -uo pipefail
cd "$(dirname "$0")/.." || exit
# shellcheck source=env.rc
source ./env.rc
fails=0
check() {   # check NAME CMD...
    local name=$1; shift
    if "$@" >/dev/null 2>&1; then echo "ok   $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi
}
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }

host=${w_bind%:}
host=${host:-127.0.0.1}
for _ in $(seq 90); do [ "$(code "http://$host:$w_webui_port/health")" = 200 ] && break; sleep 2; done
check "open-webui health on $host:$w_webui_port" test "$(code "http://$host:$w_webui_port/health")" = 200
web=$w_pod-open-webui term=$w_pod-open-terminal

if [[ " ${w_comps[*]} " == *" open-terminal "* ]]; then
    key=$(_w_secret "$w_pod-terminal-key") || key=
    wkey=$(_w_secret "$w_pod-webui-key") || wkey=
    url=http://localhost:$w_terminal_port
    # shellcheck disable=SC2329  # passed to check
    _term_auth_ok() {
        local c
        [ -n "$key" ] || return 1
        c=$(printf 'header = "Authorization: Bearer %s"\n' "$key" \
            | podman exec -i "$web" curl -s -o /dev/null -w '%{http_code}' -K - "$url/files/list")
        [ "$c" = 200 ]
    }
    # shellcheck disable=SC2329  # passed to check
    _no_secret_in_env() {
        local env_out
        [ -n "$key" ] && [ -n "$wkey" ] || return 1
        env_out=$(podman inspect "$web" "$term" --format '{{range .Config.Env}}{{println .}}{{end}}') || return 1
        [[ $env_out != *"$key"* ]] && [[ $env_out != *"$wkey"* ]]
    }
    check "open-terminal refuses requests without the key" \
        test "$(podman exec "$web" curl -s -o /dev/null -w '%{http_code}' "$url/files/list")" = 401
    check "open-terminal answers open-webui with the key" _term_auth_ok
    check "open-webui has the terminal connection (MACHINE_CONNECTIONS)" \
        podman exec "$web" sh -c 'case $MACHINE_CONNECTIONS in *localhost*) exit 0;; esac; exit 1'
    check "no secret in the containers' configured env" _no_secret_in_env
    check "open-terminal runs as you" test "$(podman exec "$term" id -u)" = "$(id -u)"
fi
check "open-webui runs as you" test "$(podman exec "$web" id -u)" = "$(id -u)"
check "data files belong to you" test -z "$(find "$w_data" -maxdepth 2 ! -user "$(id -u)" 2>/dev/null | head -1)"

if [ -n "$w_desktop" ]; then
    desk=$(podman ps --filter pod="$w_pod" --format '{{.Names}}' | grep -v -e '-infra$' -e "^$w_pod-" | head -1)
    check "desktop container running in pod $w_pod" test -n "$desk"
    if [ -n "$desk" ]; then
        check "desktop $desk reaches open-webui on localhost:8080" \
            test "$(podman exec "$desk" curl -s -o /dev/null -w '%{http_code}' http://localhost:8080/health)" = 200
        if [[ " ${w_comps[*]} " == *" open-terminal "* ]]; then
            check "desktop $desk reaches open-terminal on localhost:$w_terminal_port" \
                test "$(podman exec "$desk" curl -s -o /dev/null -w '%{http_code}' "http://localhost:$w_terminal_port/health")" = 200
        fi
    fi
fi
echo "$fails failed"
[ "$fails" -eq 0 ]
