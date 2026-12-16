# AGENTS.md — webuipod

Open WebUI and Open Terminal in a rootless podman pod (`--share net --userns=keep-id`),
optionally with a vnc-desktop-podman desktop in the same pod. Bash helpers in `env.rc`
(`w_*`, so the file can be sourced in the same shell as vnc-desktop-podman's `env.rc`,
whose functions are `d_*`); `container/keep-id/Containerfile` (generic run-as-you layer)
and optional sidecars (`container/{tls,mcpo,llama,searxng}/env.rc`);
`tests/` (`shellcheck.sh`, `test_env.sh` stubbed podman, `smoke.sh` live pod);
`README.md` (user guide). `WIP/` holds the early experiments: it is reference only,
gitignored, and never committed.

## Invariants
- **Rootless, as the user:** every container runs as the host user (`--user uid:gid` in
  the keep-id pod), so files under `w_data` belong to the user. A component that writes
  outside its data mounts gets the keep-id layer (`_w_comp`'s `_w_build=1` plus the dirs
  it writes), never a chown of the whole image and never root.
- **Secrets:** only in podman secrets, referenced by name (`--secret NAME,type=env|mount`).
  Never in `-e`, on command lines, in `podman inspect`, or printed (`w_terminal_key` only
  when asked). Never print `.env`.
- **Desktop:** with `w_desktop` set in `.env`, sourcing `env.rc` also sources
  vnc-desktop-podman's `env.rc` into the shell (`_w_vnc_load`: instance selected, `d_pod`,
  `d_pod_ports`, `d_target`, `d_bind` set), so its `d_*` commands act on the pod's desktop.
  `w_*` functions call `d_*` ones only through `_w_vnc` (a subshell), so per-command `w_*`
  settings apply without changing the shell's `d_*` state.
- **Pod ports are fixed at creation:** anything that publishes a port goes into
  `w_pod_create` (or, with `w_desktop`, vnc-desktop-podman's `d_pod_ports`).
- **No literal user:** UID, GID and name come from `id` at build time.
- **amd64 and arm64.** GPU through CDI only (`--device nvidia.com/gpu=all`).
- Settings have defaults in `env.rc` and are overridden in `.env`. A new setting needs a
  README row.

## Checks
`bash tests/shellcheck.sh` (0 warnings) and `bash tests/test_env.sh` must pass; CI
(`.github/workflows/tests.yml`) runs both with shellcheck 0.11.0. Without it (e.g. in the
Open Terminal container): `pip install --user shellcheck-py==0.11.0.1`. After a
change to how containers run, `w_up` plus `bash tests/smoke.sh` on a real pod (nested
in a vnc-desktop-podman instance works; GPU only on a GPU host).

## Upstream facts (checked 2026-12)
- Open WebUI image: `User 0:0`, `WORKDIR /app/backend`, all caches under
  `/app/backend/data`. At startup it writes only `/app/backend/open_webui/static`
  outside data (plus `.webui_secret_key` in `/app/backend` when `WEBUI_SECRET_KEY` is
  unset). `MACHINE_CONNECTIONS` (formerly `TERMINAL_SERVER_CONNECTIONS`) seeds Open
  Terminal connections: `[{id,name,enabled,url,path,key,auth_type,config}]`. It is
  persistent config, so it applies on the first start only.
- Open Terminal `openshift` image: `USER 1001`, home `/home/user`, entrypoint reads
  `OPEN_TERMINAL_API_KEY_FILE`; `open-terminal run --host --port --cwd`; `/execute`.
- Tether (desktop app) runs `open_terminal run --isolated --ipc <socket>`, with no TCP
  port, and connects outward to Open WebUI.

## Git
Commit only when asked, directly on `main`, never push. End commit messages with a
`Co-Authored-By:` trailer naming the agent and model.
