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
                "pod inspect") echo "${STUB_POD_PORTS:-3000 8000}"; return 0 ;;
                "pod ps") return 0 ;;
                "pod rm") [ -n "${STUB_RM_FAIL:-}" ] && { STUB_RM_FAIL=; return 1; }; STUB_PODS=; return 0 ;;
                "container exists") [[ " ${STUB_CONTAINERS:-} " == *" $3 "* ]]; return ;;
                "inspect "*) [[ " ${STUB_RUNNING:-} " == *" ${!#} "* ]] && echo true || echo false; return 0 ;;
                "ps -a") [ -n "${STUB_PS:-}" ] && printf '%b' "$STUB_PS"; return 0 ;;
                "secret exists") [[ " ${STUB_SECRETS:-} " == *" $3 "* ]]; return ;;
                "image exists") [[ " ${STUB_IMAGES:-} " == *" $3 "* ]]; return ;;
                "image inspect") echo "${STUB_IMG_ID:-id1}"; return 0 ;;
                "secret create") echo "[podman secret create $3 <$(wc -c)>]" >&2; return ;;
                "secret rm") echo "[podman secret rm $3]" >&2; return 0 ;;
                "secret inspect") printf %s TERMKEY; return ;;
                "rmi "*) echo "[podman rmi ${*:2}]" >&2; return 0 ;;
            esac
            echo "[podman $*]" >&2
        }
        openssl() {
            if [ "${1:-}" = req ]; then
                while [ $# -gt 0 ]; do
                    case $1 in -keyout|-out) printf x > "$2"; shift ;; esac
                    shift
                done
                return 0
            fi
            printf "%s\n" SECRET
        }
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
has_ipv6=0
[ -n "$(cat /proc/net/if_inet6 2>/dev/null)" ] && has_ipv6=1
out=$(run_env 'export STUB_PODS=webui STUB_IMAGES="localhost/webuipod-open-webui:cuda ghcr.io/open-webui/open-terminal:openshift"
    w_gpu=0 w_openai_url=http://spark2:8000/v1 w_run open-webui; w_run open-terminal')
if grep -Fq -- "--pod webui --replace --name webui-open-webui" <<< "$out" \
   && grep -Fq -- "--user $(id -u):$(id -g)" <<< "$out" \
   && ! grep -Fq -- '-e HOST=::' <<< "$out" \
   && { [ "$has_ipv6" -eq 0 ] || grep -Fq -- 'localhost/webuipod-open-webui:cuda bash start.sh --workers 1 --ws-per-message-deflate true --host ' <<< "$out"; } \
   && grep -Fq -- '--secret webui-webui-key,type=env,target=WEBUI_SECRET_KEY' <<< "$out" \
   && grep -Fq -- '--secret webui-machines,type=env,target=MACHINE_CONNECTIONS' <<< "$out" \
   && grep -Fq -- '-e OPENAI_API_BASE_URL=http://spark2:8000/v1' <<< "$out" \
   && grep -Fq -- "-v $tmp/data/open-webui:/app/backend/data" <<< "$out" \
   && ! grep -Fq -- 'nvidia.com/gpu' <<< "$out" \
   && grep -Fq -- '--secret webui-terminal-key,type=mount,target=/run/secrets/terminal-key' <<< "$out" \
   && grep -Fq -- 'ghcr.io/open-webui/open-terminal:openshift run --host 0.0.0.0 --port 8000 --cwd /workspace' <<< "$out" \
   && [ -d "$tmp/data/open-webui" ] && [ -d "$tmp/data/open-webui/home" ] && [ -d "$tmp/data/workspace" ]; then
    pass "w_run: pod, user, dual-stack uvicorn (ipv6=$has_ipv6), secrets by reference, data mounts, home dir, terminal command"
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
   && grep -Fq 'usage: w_rm [-f] [--secrets]' <<< "$out_rm_bad" && grep -Fq 'rc=1' <<< "$out_rm_bad" \
   && grep -Fq 'removed pod webui' <<< "$out_rm_retry" && grep -Fq 'rc=0' <<< "$out_rm_retry" \
   && grep -Fq '[podman exec -i webui-open-terminal echo hi]' <<< "$out_exec"; then
    pass "w_info (-infra\$ anchor, trailing :), w_rm (usage, retry under set -e), w_exec (non-tty -i)"
else
    fail "w_info/w_rm/w_exec" "info=$out_info | bad=$out_rm_bad | retry=$out_rm_retry | exec=$out_exec"
fi

# 10. Port-drift check on w_pod_create
out_drift=$(run_env 'export STUB_PODS=webui STUB_POD_PORTS=3000; w_pod_ports=(7474:7474); w_pod_create || echo rc=$?')
out_drift_ok=$(run_env 'export STUB_PODS=webui STUB_POD_PORTS="3000 7474"; w_pod_ports=(7474:7474); w_pod_create')
if grep -Fq "doesn't publish port(s) 7474" <<< "$out_drift" && grep -Fq 'rc=1' <<< "$out_drift" \
   && [ -z "$out_drift_ok" ]; then
    pass "w_pod_create detects port drift on existing pod and passes when ports match"
else
    fail "w_pod_create port drift" "drift=$out_drift | ok=$out_drift_ok"
fi

# 11. w_secret_set + authenticated w_openai_url
out_ss=$(run_env 'printf "my-api-secret\n" | w_secret_set openai-key')
out_oa=$(run_env 'export STUB_PODS=webui STUB_IMAGES=localhost/webuipod-open-webui:cuda STUB_SECRETS=webui-openai-key
    w_gpu=0 w_openai_url=https://api.example/v1 w_run open-webui')
if grep -Fq '[podman secret create webui-openai-key <13>]' <<< "$out_ss" \
   && ! grep -Fq 'my-api-secret' <<< "$out_ss" \
   && grep -Fq -- '--secret webui-openai-key,type=env,target=OPENAI_API_KEY' <<< "$out_oa" \
   && ! grep -Fq 'OPENAI_API_KEY=NONE' <<< "$out_oa"; then
    pass "w_secret_set stores openai-key without echoing and w_run wires it instead of NONE"
else
    fail "w_secret_set/openai-key" "ss=$out_ss | oa=$out_oa"
fi

# 12. w_backup and w_restore
mkdir -p "$tmp/bk/data/open-webui/uploads" "$tmp/bk/data/open-webui/cache"
python3 -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute("create table t(x)"); c.execute("insert into t values(42)"); c.commit(); c.close()' "$tmp/bk/data/open-webui/webui.db"
echo hello > "$tmp/bk/data/open-webui/uploads/a.txt"
echo big > "$tmp/bk/data/open-webui/cache/big.bin"
out_bk=$(run_env "w_data='$tmp/bk/data'; w_backup '$tmp/bk/out.tar.gz'")
bk_list=$(tar -tzf "$tmp/bk/out.tar.gz")
out_rs_run=$(run_env "export STUB_RUNNING=webui-open-webui; w_data='$tmp/bk/data'; w_restore '$tmp/bk/out.tar.gz' || echo rc=\$?")
out_rs_ok=$(run_env "w_data='$tmp/bk/data'; w_restore '$tmp/bk/out.tar.gz'")
if grep -Fq 'w_backup: wrote' <<< "$out_bk" \
   && [ "$(stat -c '%a' "$tmp/bk/out.tar.gz")" = 600 ] \
   && grep -qxE '(\./)?webui\.db' <<< "$bk_list" \
   && grep -qxE '(\./)?uploads/a\.txt' <<< "$bk_list" \
   && ! grep -Fq 'cache/big.bin' <<< "$bk_list" \
   && grep -Fq 'is running (run w_down first)' <<< "$out_rs_run" && grep -Fq 'rc=1' <<< "$out_rs_run" \
   && grep -Fq 'w_restore: restored' <<< "$out_rs_ok" && [ -f "$tmp/bk/data/open-webui/webui.db.pre-restore" ]; then
    pass "w_backup snapshots db+uploads (mode 600, skips cache) and w_restore refuses running then restores"
else
    fail "w_backup/w_restore" "bk=$out_bk | list=$bk_list | rs_run=$out_rs_run | rs_ok=$out_rs_ok"
fi

# 13. w_update prunes superseded built images
out_up=$(run_env '
    export STUB_PODS=webui STUB_SECRETS="webui-webui-key webui-terminal-key webui-machines" STUB_IMAGES="localhost/webuipod-open-webui:cuda ghcr.io/open-webui/open-terminal:openshift"
    id_file="'"$tmp"'/img_id"; echo oldid > "$id_file"
    podman() {
        case "$1 ${2:-}" in
            "image inspect") cat "'"$tmp"'/img_id"; return 0 ;;
            "build "*) echo newid > "'"$tmp"'/img_id"; echo "[podman $*]" >&2; return 0 ;;
            "pod exists") return 0 ;;
            "pod inspect") echo "3000 8000"; return 0 ;;
            "secret exists") return 0 ;;
            "image exists") return 0 ;;
            "rmi "*) echo "$2" > "'"$tmp"'/rmi_id"; return 0 ;;
        esac
        echo "[podman $*]" >&2
    }
    export -f podman
    w_gpu=0 w_update open-webui')
if [ "$(cat "$tmp/rmi_id" 2>/dev/null || true)" = oldid ] \
   && grep -Fq 'w_update: pruned old open-webui image oldid' <<< "$out_up"; then
    pass "w_update rebuilds, runs w_up, and prunes superseded built image IDs"
else
    fail "w_update" "$out_up"
fi

# 14. w_doctor (passing and failing)
out_doc_ok=$(run_env '
    export STUB_PODS=webui STUB_RUNNING="webui-open-webui webui-open-terminal"
    curl() { return 0; }
    podman() {
        case "$1 ${2:-}" in
            "pod exists") return 0 ;;
            "inspect "*) echo true; return 0 ;;
            "exec "*)
                if [[ "$*" == *torch* ]]; then echo "NVIDIA RTX"; return 0; fi
                return 0 ;;
        esac
        echo "[podman $*]" >&2
    }
    export -f curl podman
    w_ollama_url=http://127.0.0.1:11434 w_openai_url=http://127.0.0.1:8000/v1 w_gpu=1 w_doctor')
out_doc_bad=$(run_env 'curl() { return 1; }; export -f curl; w_gpu=0 w_doctor || echo rc=$?')
if grep -Fq 'ok   open-webui CUDA available (NVIDIA RTX)' <<< "$out_doc_ok" \
   && grep -Fq 'ok   ollama reachable' <<< "$out_doc_ok" \
   && grep -Fq 'ok   openai backend reachable' <<< "$out_doc_ok" \
   && grep -Fq 'FAIL pod webui missing' <<< "$out_doc_bad" && grep -Fq 'rc=1' <<< "$out_doc_bad"; then
    pass "w_doctor verifies pod, containers, backends, and CUDA (pass and fail)"
else
    fail "w_doctor" "ok=$out_doc_ok | bad=$out_doc_bad"
fi

# 15. w_desktop_terminal=1 seeds desktop-terminal into MACHINE_CONNECTIONS
mkdir -p "$tmp/desk_home/.config/open-terminal"
cat > "$tmp/desk_home/.config/open-terminal/config.toml" <<'EOF'
port = 8001 # desktop port
api_key = "DESKKEY123"
EOF
cat > "$tmp/vnc/env_dt.rc" <<EOF
d_select() { d_instance=\$1; d_home='$tmp/desk_home'; _d_image=vnc-desktop-ubuntu _d_tag=desktops-2604 d_commit_image=vnc-desktop-ubuntu:desktops-2604-690\$1; }
d_pod_create() { :; }
EOF
out_dt=$(run_env "
    podman() { case \"\$1 \${2:-}\" in \"secret create\") if [ \"\$3\" = webui-machines ]; then cat >&2; else cat >/dev/null; fi; return 0;; \"secret inspect\") printf %s TERMKEY; return 0;; \"secret exists\") return 1;; \"secret rm\") return 0;; esac; return 1; }
    w_vnc_rc='$tmp/vnc/env_dt.rc' w_desktop=1 w_desktop_terminal=1
    w_secrets
    w_desktop_terminal" )
if python3 -c 'import json,sys; a=json.loads(sys.argv[1]); assert len(a)==2 and a[0]["id"]=="open-terminal" and a[1]["id"]=="desktop-terminal" and a[1]["url"]=="http://localhost:8001" and a[1]["key"]=="DESKKEY123"' \
       "$(grep -o '^\[{.*}\]' <<< "$out_dt")" \
   && grep -Fq 'desktop-terminal: http://localhost:8001' <<< "$out_dt" \
   && ! grep -Fq 'DESKKEY123' <<< "$(grep -v '^\[{' <<< "$out_dt")"; then
    pass "w_desktop_terminal=1 seeds desktop-terminal into MACHINE_CONNECTIONS and hides key in status"
else
    fail "w_desktop_terminal" "$out_dt"
fi

# 16. Sidecars (w_tls, w_mcpo, w_llama, w_searxng) + re-source idempotency
mkdir -p "$tmp/models"; : > "$tmp/models/test.gguf"
out_side=$(run_env "
    export STUB_PODS=webui STUB_POD_PORTS='3000 3443' STUB_SECRETS='webui-mcpo-key'
    export STUB_IMAGES='localhost/webuipod-open-webui:cuda ghcr.io/open-webui/open-terminal:openshift docker.io/library/caddy:2-alpine ghcr.io/open-webui/mcpo:main ghcr.io/ggml-org/llama.cpp:server-cuda docker.io/searxng/searxng:latest'
    w_tls=1 w_mcpo=1 w_llama=1 w_llama_model=test.gguf w_llama_models_dir='$tmp/models' w_searxng=1
    source '$repo/env.rc'
    w_gpu=1
    w_data='$tmp/side_data'
    w_bind=127.0.0.1
    _w_ports; echo \"ports=\${_w_ports[*]}\"
    w_run open-webui; w_run tls; w_run mcpo; w_run llama-server; w_run searxng
    w_info")
if grep -Fq 'ports=127.0.0.1:3000:8080 127.0.0.1:3443:8443' <<< "$out_side" \
   && [ -f "$tmp/side_data/tls/Caddyfile" ] && [ -s "$tmp/side_data/tls/cert.pem" ] \
   && [ -f "$tmp/side_data/mcpo/config.json" ] \
   && grep -Fq 'mcp-server-time' "$tmp/side_data/mcpo/config.json" \
   && grep -Fq -- '--secret webui-mcpo-key,type=env,target=MCPO_API_KEY' <<< "$out_side" \
   && grep -Fq -- 'OPENAI_API_BASE_URL=http://localhost:8003/v1' <<< "$out_side" \
   && grep -Fq -- '--device nvidia.com/gpu=all' <<< "$out_side" \
   && grep -Fq -- 'RAG_WEB_SEARCH_ENGINE=searxng' <<< "$out_side" \
   && [ -f "$tmp/side_data/searxng/settings.yml" ] \
   && [ "$(stat -c '%a' "$tmp/side_data/searxng/settings.yml")" = 600 ] \
   && grep -Fq 'https:    https://127.0.0.1:3443' <<< "$out_side" \
   && grep -Fq 'mcpo:     http://localhost:8002' <<< "$out_side" \
   && grep -Fq 'llama:    http://localhost:8003/v1' <<< "$out_side" \
   && grep -Fq 'searxng:  http://localhost:8081' <<< "$out_side"; then
    pass "sidecars (tls, mcpo, llama, searxng) wire into open-webui, prep configs, and survive re-source"
else
    fail "sidecars" "$out_side"
fi

# 16b. mcpo config validation (empty mcpServers and invalid w_mcpo_config)
mkdir -p "$tmp/mcpo_empty/mcpo" "$tmp/mcpo_keep/mcpo"
printf '{"mcpServers":{}}\n' > "$tmp/mcpo_empty/mcpo/config.json"
printf '{"mcpServers":{"time":{"command":"uvx","args":["mcp-server-time"]}}}\n' > "$tmp/mcpo_keep/mcpo/config.json"
printf '{bad json\n' > "$tmp/bad_mcpo.json"
out_mcpo_empty=$(run_env "
    export STUB_PODS=webui STUB_IMAGES='ghcr.io/open-webui/mcpo:main'
    w_mcpo=1
    source '$repo/env.rc'
    w_data='$tmp/mcpo_empty'
    if w_run mcpo; then echo UNEXPECTED_OK; else echo RC=\$?; fi")
out_mcpo_bad=$(run_env "
    export STUB_PODS=webui STUB_IMAGES='ghcr.io/open-webui/mcpo:main'
    w_mcpo=1 w_mcpo_config='$tmp/bad_mcpo.json'
    source '$repo/env.rc'
    w_data='$tmp/mcpo_keep'
    if w_run mcpo; then echo UNEXPECTED_OK; else echo RC=\$?; fi")
if grep -Fq 'RC=1' <<< "$out_mcpo_empty" \
   && grep -Fq 'must define at least one entry in mcpServers' <<< "$out_mcpo_empty" \
   && ! grep -Fq '[podman run ' <<< "$out_mcpo_empty" \
   && grep -Fq 'RC=1' <<< "$out_mcpo_bad" \
   && grep -Fq 'invalid JSON' <<< "$out_mcpo_bad" \
   && grep -Fq 'mcp-server-time' "$tmp/mcpo_keep/mcpo/config.json"; then
    pass "mcpo validation rejects empty mcpServers and invalid w_mcpo_config without overwriting existing config"
else
    fail "mcpo validation" "empty=$out_mcpo_empty | bad=$out_mcpo_bad"
fi

# 17. w_systemd and w_pods / w_rm --secrets
out_sys=$(run_env "
    export XDG_CONFIG_HOME='$tmp/cfg'
    systemctl() { echo \"[systemctl \$*]\"; }
    loginctl() { echo 'Linger=no'; }
    export -f systemctl loginctl
    w_systemd --print
    w_systemd --install
    test -f '$tmp/cfg/systemd/user/webuipod-webui.service' && echo unit_exists=1
    w_systemd --uninstall
    test ! -e '$tmp/cfg/systemd/user/webuipod-webui.service' && echo unit_removed=1")
out_multi=$(run_env '
    export STUB_PODS=webui STUB_SECRETS="webui-webui-key webui-terminal-key webui-openai-key" STUB_PS="webui\twebui-infra\tUp\nwebui\twebui-open-webui\tUp\n"
    w_pods
    w_rm -f --secrets')
if grep -Fq 'ExecStart=' <<< "$out_sys" && grep -Fq 'podman pod start webui' <<< "$out_sys" \
   && grep -Fq '[systemctl --user enable webuipod-webui.service]' <<< "$out_sys" \
   && grep -Fq "enable-linger $(id -un)" <<< "$out_sys" \
   && grep -Fq 'unit_exists=1' <<< "$out_sys" && grep -Fq 'unit_removed=1' <<< "$out_sys" \
   && grep -Fq 'webui-open-webui' <<< "$out_multi" && ! grep -Fq 'webui-infra' <<< "$out_multi" \
   && grep -Fq '[podman secret rm webui-openai-key]' <<< "$out_multi" \
   && grep -Fq 'removed secret(s) webui-webui-key webui-terminal-key webui-openai-key' <<< "$out_multi"; then
    pass "w_systemd (--print/--install/--uninstall), w_pods, and w_rm -f --secrets"
else
    fail "w_systemd/w_pods/w_rm --secrets" "sys=$out_sys | multi=$out_multi"
fi

# 18. w_info with empty w_bind shows localhost locally, plus remote hint only on host
out_info_host=$(run_env 'export STUB_PODS=webui container=; w_info')
out_info_nest=$(run_env 'export STUB_PODS=webui container=podman; w_info')
if grep -Fq "open:     http://localhost:3000  (from another machine: http://$(hostname):3000)" <<< "$out_info_host" \
   && grep -Fxq 'open:     http://localhost:3000' <<< "$out_info_nest"; then
    pass "w_info shows http://localhost:3000 (and remote hostname only when not nested)"
else
    fail "w_info localhost/nested" "host=$out_info_host | nest=$out_info_nest"
fi

echo "$fails failed"
[ "$fails" -eq 0 ]
