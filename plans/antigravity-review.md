# Review: `webuipod` (`599379c`, excluding `WIP/`)

Reviewer: Antigravity (Gemini 4 Neon), 2026-12-16.

The review covers all 11 tracked files in `webuipod` (ignoring `WIP/`).

## Checks

- `bash tests/shellcheck.sh`: 4 scripts clean (`env.rc`, `tests/shellcheck.sh`, `tests/smoke.sh`, `tests/test_env.sh`), 0 warnings.
- `bash tests/test_env.sh`: 0 failed.

## Findings

### 1. `_w_ports` corrupted IP-prefixed and bare `w_pod_ports` entries when `w_bind` was set (bug)

File: `env.rc` (`_w_ports`).

`_w_ports` prepended `${bind}` unconditionally to every `w_pod_ports` entry. With `w_bind=127.0.0.1`, `10.0.0.1:7474:7474` became `127.0.0.1:10.0.0.1:7474:7474` and a bare container port `7474` became `127.0.0.1:7474` instead of `127.0.0.1::7474` (ephemeral host port on loopback).

**Fix:** split `w_pod_ports` handling into bare container port (`${bind:+${bind}:}${p}`), `HOST:CONTAINER` (`${bind}${p}`), and IP-prefixed/other (`$p`).

### 2. `tests/smoke.sh` checked auth on two different endpoints and passed secrets in argv (bug)

File: `tests/smoke.sh`.

- The 401 check hit `/files/list`, whereas the 200 check hit `/openapi.json` (which FastAPI serves unauthenticated), so it didn't verify bearer-token acceptance.
- `$key` was passed in `podman exec ... curl -H ...` and `sh -c ... "$key"` argv, and `Config.Env` was only checked for `terminal-key` (not `webui-key`).
- `host=${w_bind:-127.0.0.1}` didn't strip a trailing colon, and the `w_desktop` block didn't check for an empty `$desk` or test `open-terminal` reachability from the desktop.

**Fix:** test `/files/list` for both 401 and 200, feed the `Authorization` header to `curl -K -` via stdin, check both `terminal-key` and `webui-key` against `Config.Env` in pure bash, strip any trailing `:` from `w_bind`, and verify `desk` is non-empty plus desktop -> `open-terminal` health when enabled.

### 3. `w_info` filtered `-infra` anywhere in container names and kept trailing `:` on `w_bind` (bug)

File: `env.rc` (`w_info`).

`grep -v -- '-infra'` lacked a `$` anchor, so a pod named e.g. `my-infra` hid all of its own containers (`my-infra-open-webui`, `my-infra-open-terminal`). Also `w_bind=127.0.0.1:` printed `http://127.0.0.1::3000`.

**Fix:** filter with `awk -F'\t' '$1 !~ /-infra$/'` and strip trailing `:` from `w_bind`.

### 4. `w_secrets` could store an empty secret and `w_secrets -f` failed mid-way when containers existed (bug)

File: `env.rc` (`w_secrets`), `README.md`.

Without `pipefail`, a failed `openssl` in a pipeline could pipe empty stdin to `podman secret create`. Also, `w_secrets -f` failed at `podman secret rm` ("secret is in use") if containers still existed, potentially rotating `webui-key` while leaving `terminal-key` / `machines` unrotated.

**Fix:** capture `openssl` output into a variable and require it to be non-empty before `podman secret create`, reject unknown flags (`usage: w_secrets [-f]`), and fail up front in `w_secrets -f` if any `$w_pod-$c` container exists (`run w_rm first, then w_secrets -f`).

### 5. `container/keep-id/Containerfile` failed when `$USERID` name collided with another UID/GID (bug)

File: `container/keep-id/Containerfile`.

If the base image lacked `$USER_UID` or `$USER_GID` but already had a user/group named `$USERID` with a different numeric ID, `groupadd`/`useradd` failed.

**Fix:** fall back to synthetic names `u${USER_GID}` / `u${USER_UID}` when `$USERID` is already taken by another ID.

### 6. `w_terminal_tag=cuda` never received the NVIDIA GPU (bug)

File: `env.rc` (`_w_comp`), `README.md`.

Both `env.rc` and `README.md` advertised `w_terminal_tag=cuda`, but `_w_comp open-terminal` omitted `_w_gpu`.

**Fix:** attach `_w_gpu` in `_w_comp open-terminal` when `[[ $w_terminal_tag == cuda* ]]` and clarify the `w_gpu` docs.

### 7. Minor cleanups and intentional design choices

- **`w_run` `open-webui` `$HOME` directory (`env.rc`):** `w_run open-webui` now also creates `$w_data/open-webui/home` so `HOME=/app/backend/data/home` exists at container startup.
- **`w_rm` retry and arg validation (`env.rc`):** added `|| true` to `podman pod rm` inside the retry loop (so `set -e` callers don't abort before retrying) and rejected unknown arguments (`usage: w_rm [-f]`).
- **`w_exec` non-TTY support (`env.rc`):** uses `-it` only when `[ -t 0 ] && [ -t 1 ]`, falling back to `-i` when piped.
- **Kept as designed:** `w_pod_create` leaves an existing pod untouched (port changes are documented as `w_rm` then `w_up`), and `_w_vnc_load` preserves `vnc-desktop-podman`'s `d_bind` when `w_bind` is empty.
