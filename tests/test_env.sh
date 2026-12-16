#!/bin/bash
# Unit tests for env.rc with a stubbed podman (no container runtime or network needed):
# bash tests/test_env.sh
# shellcheck disable=SC2015,SC2016  # pass never fails; single-quoted snippets expand in run_env
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fails=0
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1: $2" >&2; fails=$((fails + 1)); }

# run_env SCRIPT [DOTENV]: SCRIPT with env.rc sourced in a clean environment (w_dotenv:
# DOTENV, default an empty file), a stubbed podman that echoes its arguments (pod/secret/image
# exists: per STUB_PODS, STUB_SECRETS, STUB_IMAGES), and a stubbed openssl.
run_env() {
    : > "$tmp/empty.env"
    local dotenv=${2:-$tmp/empty.env}
    # shellcheck disable=SC2016  # expands in the inner bash
    env -i PATH="$PATH" HOME="$tmp/home" USER=tester w_dotenv="$dotenv" bash -c '
        set -euo pipefail
        podman() {
            case "$1 ${2:-}" in
                "pod exists") [[ " ${STUB_PODS:-} " == *" $3 "* ]]; return ;;
                "pod ps") return 0 ;;
                "pod rm") [ -n "${STUB_RM_FAIL:-}" ] && { STUB_RM_FAIL=; return 1; }; STUB_PODS=; return 0 ;;
                "container exists") [[ " ${STUB_CONTAINERS:-} " == *" $3 "* ]]; return ;;
                "ps -a") [ -n "${STUB_PS:-}" ] && printf '%b' "$STUB_PS"; return 0 ;;
                "secret exists") [[ " ${STUB_SECRETS:-} " == *" $3 "* ]]; return ;;
                "image exists") [[ " ${STUB_IMAGES:-} " == *" $3 "* ]]; return ;;
                "secret create") echo "[podman secret create $3 <$(wc -c)>]" >&2; return ;;
                "secret rm") return 0 ;;
                "secret inspect") printf %s TERMKEY; return ;;
            esac
            echo "[podman $*]" >&2
        }
        openssl() { printf "%s\n" SECRET; }
        export -f podman openssl
        source "'"$repo"'/env.rc"
        w_data='"$tmp"'/data
        '"$1" 2>&1
}

# 1. w_pod_create: keep-id, net only, Open WebUI's port on w_bind (+ terminal host port)
out=$(run_env 'w_bind=127.0.0.1 w_terminal_host_port=3800 w_pod_create')
if grep -Fq '[podman pod create --name webui --share net --userns=keep-id -p 127.0.0.1:3000:8080 -p 127.0.0.1:3800:8000]' <<< "$out" \
   && grep -Fq 'podman pod create --name webui' <<< "$(grep -v '^\[' <<< "$out")"; then
    pass "w_pod_create: keep-id, --share net, ports on w_bind"
else
    fail "w_pod_create" "$out"
fi
out=$(run_env 'w_pod_ports=(7474 7471:7471 10.0.0.1:7681:7681); w_bind=127.0.0.1; w_pod_create')
if grep -Fq '[podman pod create --name webui --share net --userns=keep-id -p 127.0.0.1:3000:8080 -p 127.0.0.1::7474 -p 127.0.0.1:7471:7471 -p 10.0.0.1:7681:7681]' <<< "$out"; then
    pass "w_pod_create publishes w_pod_ports (bare, HOST:CONTAINER, IP-prefixed on w_bind)"
else
    fail "w_pod_create w_pod_ports" "$out"
fi
out=$(run_env 'export STUB_PODS=webui; w_pod_create')
[ -z "$out" ] && pass "w_pod_create leaves an existing pod alone" || fail "w_pod_create existing" "$out"

# 2. w_secrets: three secrets, values never on the command line or the output
out=$(run_env 'w_secrets')
if grep -Fq '[podman secret create webui-webui-key <6>]' <<< "$out" \
   && grep -Fq '[podman secret create webui-terminal-key <6>]' <<< "$out" \
   && grep -Fq '[podman secret create webui-machines <' <<< "$out" \
   && ! grep -q 'SECRET\|TERMKEY' <<< "$out"; then
    pass "w_secrets creates webui-key, terminal-key, machines without printing values"
else
    fail "w_secrets" "$out"
fi
out=$(run_env 'export STUB_SECRETS="webui-webui-key webui-terminal-key webui-machines"; w_secrets')
[ -z "$out" ] && pass "w_secrets keeps existing secrets" || fail "w_secrets existing" "$out"
# the machines secret is JSON with the terminal's URL and key
out=$(run_env 'podman() { case "$1 ${2:-}" in "secret create") if [ "$3" = webui-machines ]; then cat >&2; else cat >/dev/null; fi; return 0;; "secret inspect") printf %s TERMKEY; return 0;; esac; return 1; }; w_secrets')
if python3 -c 'import json,sys; c=json.loads(sys.argv[1])[0]; assert c["url"]=="http://localhost:8000" and c["key"]=="TERMKEY" and c["auth_type"]=="bearer"' \
       "$(grep -o '^\[{.*}\]' <<< "$out")"; then
    pass "w_secrets: MACHINE_CONNECTIONS JSON points at localhost:8000 with the terminal key"
else
    fail "w_secrets machines JSON" "$out"
fi

# 3. w_run: in the pod, as the user, secrets by reference, data mounts; refuses without image
out=$(run_env 'export STUB_PODS=webui STUB_IMAGES="localhost/webuipod-open-webui:cuda ghcr.io/open-webui/open-terminal:openshift"
    w_gpu=0 w_openai_url=http://spark2:8000/v1 w_run open-webui; w_run open-terminal')
if grep -Fq -- "--pod webui --replace --name webui-open-webui" <<< "$out" \
   && grep -Fq -- "--user $(id -u):$(id -g)" <<< "$out" \
   && grep -Fq -- '--secret webui-webui-key,type=env,target=WEBUI_SECRET_KEY' <<< "$out" \
   && grep -Fq -- '--secret webui-machines,type=env,target=MACHINE_CONNECTIONS' <<< "$out" \
   && grep -Fq -- '-e OPENAI_API_BASE_URL=http://spark2:8000/v1' <<< "$out" \
   && grep -Fq -- "-v $tmp/data/open-webui:/app/backend/data" <<< "$out" \
   && ! grep -Fq -- 'nvidia.com/gpu' <<< "$out" \
   && grep -Fq -- '--secret webui-terminal-key,type=mount,target=/run/secrets/terminal-key' <<< "$out" \
   && grep -Fq -- 'ghcr.io/open-webui/open-terminal:openshift run --host 0.0.0.0 --port 8000 --cwd /workspace' <<< "$out" \
   && [ -d "$tmp/data/open-webui" ] && [ -d "$tmp/data/open-webui/home" ] && [ -d "$tmp/data/workspace" ]; then
    pass "w_run: pod, user, secrets by reference, data mounts, home dir, terminal command"
else
    fail "w_run" "$out"
fi
out=$(run_env 'w_comps=(open-webui); export STUB_PODS=webui STUB_IMAGES=localhost/webuipod-open-webui:cuda; w_gpu=1 w_run open-webui')
if grep -Fq -- '--device nvidia.com/gpu=all' <<< "$out" && ! grep -Fq MACHINE_CONNECTIONS <<< "$out"; then
    pass "w_run open-webui: GPU with w_gpu=1, no terminal connection without open-terminal"
else
    fail "w_run gpu" "$out"
fi
out=$(run_env 'export STUB_PODS=webui STUB_IMAGES=ghcr.io/open-webui/open-terminal:cuda; w_terminal_tag=cuda w_gpu=1 w_run open-terminal')
if grep -Fq -- '--device nvidia.com/gpu=all' <<< "$out"; then
    pass "w_run open-terminal: GPU attached for cuda tag"
else
    fail "w_run open-terminal cuda" "$out"
fi
out=$(run_env 'export STUB_PODS=webui; w_run open-webui || echo rc=$?')
grep -Fq 'no image localhost/webuipod-open-webui:cuda (run w_build open-webui)' <<< "$out" \
    && pass "w_run refuses a missing image" || fail "w_run missing image" "$out"
out=$(run_env 'w_run bogus || echo rc=$?')
grep -Fq "unknown component 'bogus'" <<< "$out" && pass "w_run refuses an unknown component" || fail "w_run bogus" "$out"

# 4. w_build: keep-id layer for open-webui only, with your UID/GID
out=$(run_env 'w_webui_tag=main w_build')
if grep -Fq '[podman pull ghcr.io/open-webui/open-webui:main]' <<< "$out" \
   && grep -Fq -- "-t localhost/webuipod-open-webui:main --build-arg BASE=ghcr.io/open-webui/open-webui:main" <<< "$out" \
   && grep -Fq -- "--build-arg USER_UID=$(id -u) --build-arg USER_GID=$(id -g)" <<< "$out" \
   && grep -Fq -- '--build-arg COMPONENT_DIRS=/app/backend/open_webui/static' <<< "$out" \
   && grep -Fq '[podman pull ghcr.io/open-webui/open-terminal:openshift]' <<< "$out" \
   && [ "$(grep -c '\[podman build' <<< "$out")" = 1 ]; then
    pass "w_build: pulls both, builds the keep-id layer for open-webui only"
else
    fail "w_build" "$out"
fi

# 5. w_desktop: the pod is created by vnc-desktop-podman's d_pod_create, with the webui ports
mkdir -p "$tmp/vnc"
cat > "$tmp/vnc/env.rc" <<'EOF'
d_select() { echo "d_select $1"; d_instance=$1; _d_image=vnc-desktop-ubuntu _d_tag=desktops-2604 d_commit_image=vnc-desktop-ubuntu:desktops-2604-690$1; }
d_build() { echo "d_build target=${d_target:-}" >&2; }
d_run() { echo "d_run pod=$d_pod" >&2; }
d_vnc() { echo "d_vnc instance=$d_instance pod=$d_pod"; }
d_pod_create() { echo "d_pod_create pod=$d_pod ports=${d_pod_ports[*]} bind=${d_bind:-} target=${d_target:-}"; }
EOF
out=$(run_env "w_vnc_rc=$tmp/vnc/env.rc w_desktop=2 w_desktop_target=desktops w_bind=127.0.0.1 w_pod_create")
if grep -Fq 'd_pod_create pod=webui ports=127.0.0.1:3000:8080 bind=127.0.0.1 target=desktops' <<< "$out"; then
    pass "w_desktop: d_pod_create with the webui ports, d_bind and d_target"
else
    fail "w_desktop" "$out"
fi
out=$(run_env "w_vnc_rc=$tmp/none w_desktop=2 w_pod_create || echo rc=\$?")
grep -Fq 'w_desktop needs vnc-desktop-podman' <<< "$out" && pass "w_desktop without vnc-desktop-podman fails clearly" \
    || fail "w_desktop missing rc" "$out"

# 6. w_desktop in .env: env.rc loads vnc-desktop-podman into the shell, set up for the
# pod's desktop (d_vnc etc. work), once; without vnc-desktop-podman it warns, still loads
printf 'w_desktop=2\nw_desktop_target=desktops\nw_vnc_rc=%s\n' "$tmp/vnc/env.rc" > "$tmp/desk.env"
out=$(run_env 'echo "pod=$d_pod ports=${d_pod_ports[*]} target=$d_target"; d_vnc; source "$_w_rcdir/env.rc"; d_vnc' "$tmp/desk.env")
if grep -Fq 'pod=webui ports=3000:8080 target=desktops' <<< "$out" \
   && [ "$(grep -c 'd_vnc instance=2 pod=webui' <<< "$out")" = 2 ]; then
    pass "w_desktop in .env: d_vnc works after source env.rc (instance, pod, ports, target), and on re-source"
else
    fail "w_desktop load" "$out"
fi
printf 'w_desktop=2\nw_vnc_rc=%s\n' "$tmp/none" > "$tmp/desk2.env"
out=$(run_env 'echo loaded' "$tmp/desk2.env")
if grep -Fq "vnc-desktop-podman not loaded; w_desktop=2 won't work" <<< "$out" && grep -Fq loaded <<< "$out"; then
    pass "w_desktop in .env without vnc-desktop-podman: warns, env.rc still loads"
else
    fail "w_desktop load missing" "$out"
fi

# 7. w_up builds what's missing: a component without its image (w_build), the desktop
# without a built or committed image (d_build); nothing when all exist
imgs='localhost/webuipod-open-webui:cuda ghcr.io/open-webui/open-terminal:openshift'
out=$(run_env "w_gpu=0 w_up || true")
if grep -Fq '[podman pull ghcr.io/open-webui/open-webui:cuda]' <<< "$out" \
   && grep -Fq '[podman pull ghcr.io/open-webui/open-terminal:openshift]' <<< "$out" \
   && [ "$(grep -c '\[podman build' <<< "$out")" = 1 ]; then
    pass "w_up pulls and builds missing component images"
else
    fail "w_up builds missing components" "$out"
fi
out=$(run_env "export STUB_PODS=webui STUB_SECRETS='webui-webui-key webui-terminal-key webui-machines' STUB_IMAGES='$imgs'; w_gpu=0 w_up" "$tmp/desk.env")
if ! grep -Fq 'podman pull' <<< "$out" \
   && grep -Fq 'building it (w_build desktop)' <<< "$out" \
   && grep -Fq 'd_build target=desktops' <<< "$out" \
   && grep -Fq 'd_run pod=webui' <<< "$out" \
   && [ "$(grep -n 'd_build' <<< "$out" | head -1 | cut -d: -f1)" -lt "$(grep -n 'd_run pod' <<< "$out" | cut -d: -f1)" ]; then
    pass "w_up builds the missing desktop image (d_build of its target) before running it"
else
    fail "w_up builds missing desktop" "$out"
fi
out=$(run_env "export STUB_PODS=webui STUB_SECRETS='webui-webui-key webui-terminal-key webui-machines' STUB_IMAGES='$imgs vnc-desktop-ubuntu:desktops-2604-6902'; w_gpu=0 w_up" "$tmp/desk.env")
if ! grep -Fq -e 'podman pull' -e 'podman build' -e 'd_build' <<< "$out" && grep -Fq 'd_run pod=webui' <<< "$out"; then
    pass "w_up builds nothing when the images exist (a committed desktop image counts)"
else
    fail "w_up no builds" "$out"
fi
out=$(run_env "w_build desktop; w_desktop= w_build desktop || echo rc=\$?" "$tmp/desk.env")
if grep -Fq 'd_build target=desktops' <<< "$out" && grep -Fq 'w_build: desktop needs w_desktop=N' <<< "$out"; then
    pass "w_build desktop runs d_build for the desktop's target; refused without w_desktop"
else
    fail "w_build desktop" "$out"
fi

# 8. w_logs: the component is optional, also before options, which go to podman logs
out=$(run_env 'w_logs; w_logs -f; w_logs open-terminal -f; w_logs open-terminal --tail 50')
if [ "$out" = '[podman logs webui-open-webui]
[podman logs -f webui-open-webui]
[podman logs -f webui-open-terminal]
[podman logs --tail 50 webui-open-terminal]' ]; then
    pass "w_logs [COMP] [OPTIONS]: defaults to open-webui, also with only options"
else
    fail "w_logs" "$out"
fi

# 9. w_secrets validation, empty-key guard, container check on -f; w_info; w_rm; w_exec
out_sec_arg=$(run_env 'w_secrets --force || echo rc=$?')
out_sec_inuse=$(run_env 'export STUB_CONTAINERS=webui-open-webui; w_secrets -f || echo rc=$?')
out_sec_ok=$(run_env 'export STUB_SECRETS="webui-webui-key webui-terminal-key webui-machines"; w_secrets -f && echo rc=0 || echo rc=$?')
out_sec_empty=$(run_env 'openssl() { true; }; export -f openssl; w_secrets || echo rc=$?')
if grep -Fq 'usage: w_secrets [-f]' <<< "$out_sec_arg" && grep -Fq 'rc=1' <<< "$out_sec_arg" \
   && grep -Fq 'container webui-open-webui still uses the secrets: run w_rm first' <<< "$out_sec_inuse" && grep -Fq 'rc=1' <<< "$out_sec_inuse" \
   && grep -Fq 'w_secrets: created webui-webui-key' <<< "$out_sec_ok" && grep -Fq 'rc=0' <<< "$out_sec_ok" \
   && grep -Fq 'empty key generated' <<< "$out_sec_empty" && ! grep -Fq 'podman secret create' <<< "$out_sec_empty"; then
    pass "w_secrets: rejects unknown args, refuses -f while containers exist, rotates when clean, rejects empty keys"
else
    fail "w_secrets edge cases" "arg=$out_sec_arg | inuse=$out_sec_inuse | ok=$out_sec_ok | empty=$out_sec_empty"
fi

out_info=$(run_env 'export STUB_PODS=my-infra STUB_PS="  my-infra-infra\tUp\n  my-infra-open-webui\tUp\n"; w_pod=my-infra w_bind=127.0.0.1: w_info')
out_rm_bad=$(run_env 'w_rm --force || echo rc=$?')
out_rm_retry=$(run_env 'export STUB_PODS=webui STUB_RM_FAIL=1; w_rm -f && echo rc=0 || echo rc=$?')
out_exec=$(run_env 'w_exec open-terminal echo hi </dev/null')
if grep -Fq 'my-infra-open-webui' <<< "$out_info" && ! grep -Fq 'my-infra-infra' <<< "$out_info" \
   && grep -Fq 'open:     http://127.0.0.1:3000' <<< "$out_info" \
   && grep -Fq 'usage: w_rm [-f]' <<< "$out_rm_bad" && grep -Fq 'rc=1' <<< "$out_rm_bad" \
   && grep -Fq 'removed pod webui' <<< "$out_rm_retry" && grep -Fq 'rc=0' <<< "$out_rm_retry" \
   && grep -Fq '[podman exec -i webui-open-terminal echo hi]' <<< "$out_exec"; then
    pass "w_info (-infra\$ anchor, trailing :), w_rm (usage, retry under set -e), w_exec (non-tty -i)"
else
    fail "w_info/w_rm/w_exec" "info=$out_info | bad=$out_rm_bad | retry=$out_rm_retry | exec=$out_exec"
fi

echo "$fails failed"
[ "$fails" -eq 0 ]
