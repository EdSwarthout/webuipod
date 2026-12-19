# webuipod: Open WebUI in a rootless podman pod

**webuipod** runs [Open WebUI](https://github.com/open-webui/open-webui) and
[Open Terminal](https://github.com/open-webui/open-terminal) together in one rootless
podman pod. A [vnc-desktop-podman](../vnc-desktop-podman) desktop can join the same pod.

**Documentation:** browse on [GitHub Pages](https://edswarthout.github.io/webuipod/).

- **One network namespace.** Open WebUI reaches the terminal at `http://localhost:8000`.
  A desktop in the pod opens Open WebUI at `http://localhost:8080`. Only Open WebUI's
  port is published on the host, unless you publish more.
- **Your files stay yours.** The pod uses `--userns=keep-id` and every container runs as
  your UID, so the data directories hold plain files you own. You don't need `podman
  unshare` to read or back them up.
- **Secrets stay out of sight.** Keys are generated into podman secrets. They never
  appear on a command line, in `podman inspect` or on the screen. Open WebUI is
  configured to use Open Terminal (URL and key) on its first start.
- **GPU if you have one.** The `cuda` Open WebUI image gets the NVIDIA GPU through CDI
  when the host has a spec (`w_gpu=auto`).

## Quick start

Needs a Linux host with rootless podman 5 (amd64 or arm64), and `openssl`.

```bash
cd webuipod
cat > .env <<'EOF'                  # optional; see "Settings"
w_data=/mnt/data/openwebui          # default: ~/.local/share/webuipod
w_openai_url=http://spark2:8000/v1  # an OpenAI-compatible server (vLLM, llama.cpp, …)
EOF
chmod 600 .env
source env.rc
w_up             # build what's missing (w_build), then pod, secrets, containers
bash tests/smoke.sh
```

Then open `http://<host>:3000` and create the admin account. The first account becomes
the admin. Open Terminal shows up in the chat's machine menu as **Open Terminal**.

## Using Open Terminal

Open Terminal is an API server, not a web page: `http://localhost:8000/` answers
`{"detail":"Not Found"}`, and everything except `/health` and `/docs` needs its API key.
Port 8000 is reachable only inside the pod (Open WebUI and the desktop), unless
`w_terminal_host_port` publishes it. Its commands run as you, in `/workspace`
(`w_data/workspace`), with home `/home/user` (`w_data/open-terminal/home`).

- **From Open WebUI** (the normal way): `w_up` connects it on Open WebUI's first start,
  as the machine **Open Terminal** (Admin Settings › Integrations › Machines, where it
  can be renamed). In a chat, pick it in the machine menu next to the model; the model
  can then run commands and read and write files there.
- **API docs:** `http://localhost:8000/docs` in the desktop's browser. Click
  **Authorize** and paste the key that `w_terminal_key` prints.
- **curl,** from anywhere in the pod:

  ```bash
  k=$(w_terminal_key)   # prints the secret: only in your own shell
  curl -s -H "Authorization: Bearer $k" -H 'Content-Type: application/json' \
       -d '{"command":"id; pwd"}' 'http://localhost:8000/execute?wait=5'
  ```

- **A shell in the container:** `w_exec open-terminal bash` (`podman exec`; no key).

With [Tether](#with-a-desktop-in-the-pod) signed in, the machine menu lists two kinds:
**Machines** (connections Open WebUI makes itself, such as the Open Terminal container)
and **Your devices** (Tether on the desktop, with its own Open Terminal on a Unix
socket). A device works with the desktop's home, files and tools, and you pick a folder
in it; the container works in its own `/workspace`.
Don't also add `http://localhost:8000` to Tether's "Open Terminal servers running
elsewhere": that setting relays terminals only the desktop can reach, so the container
would then show up a second time, under Your devices.

**Open Terminal and Terminals.** webuipod runs Open Terminal: one environment (plus
Tether's on the desktop) that Open WebUI connects to directly, for one user, with one
shared `/workspace`. It doesn't run [Terminals](https://github.com/open-webui/terminals),
Open WebUI's orchestrator that starts Open Terminal containers on demand (Docker or
Kubernetes), separate per user, chat or model, or shared. Terminals is free for personal,
non-commercial use and for development and testing; commercial or organizational
production use needs an Open WebUI Enterprise License (Open Terminal itself is MIT). For a
few trusted people on one pod, Open Terminal's own multi-user mode
(`OPEN_TERMINAL_MULTI_USER=true`, a Linux account each) separates workspaces, but its docs
say it does not isolate users. See
[Open Terminal & Terminals](https://docs.openwebui.com/ecosystem/open-terminal).

## With a desktop in the pod

The desktop is the [vnc-desktop-podman](../vnc-desktop-podman) project, set up and
built as its README says. That project should sit next to this one, or `w_vnc_rc` should
point at its `env.rc`. In `.env`:

```bash
w_desktop=1                # vnc-desktop-podman instance number
w_desktop_target=desktops  # optional: the desktop image (default: that project's d_target)
```

`w_up` then creates the pod through vnc-desktop-podman (`d_pod_create`), so the pod
publishes the desktop's VNC and noVNC ports (and SSH with `d_ssh=1` in that project's
`.env`) besides Open WebUI's. After that, `w_up` starts the desktop in the pod
(`d_pod=webui d_run`).

With `w_desktop` set in `.env`, `source env.rc` also loads vnc-desktop-podman's `env.rc`
into your shell and points it at the pod's desktop: that instance is selected, with
`d_target`, `d_bind` and `d_pod` set to match. So its commands work straight away: `d_novnc` or `d_vnc` to open
the desktop, `d_ssh`, `d_exec`, `d_logs`, `d_info`. Every `d_run` in that shell goes to
the pod; set `d_pod=` first (or re-source vnc-desktop-podman's `env.rc`) to start some other instance outside it. Inside the desktop:

- Chrome opens Open WebUI at `http://localhost:8080`.
- `install_app_tether` installs [Open WebUI Tether](https://github.com/open-webui/tether),
  the desktop companion. Connect it to `http://localhost:8080` and sign in. The desktop
  then becomes one of Open WebUI's machines, with its own Open Terminal, next to the
  Open Terminal container. Tether runs its terminal on a Unix socket, so nothing clashes
  on port 8000.

A pod's ports are fixed when it is created. To add a desktop to a pod that was created
without one, recreate the pod: `w_rm`, then `w_up`. Data and homes are kept.

## Commands

| Command | What it does |
|---------|--------------|
| `w_build [COMP...]` | Pull the component images. For Open WebUI, also build `localhost/webuipod-open-webui:<tag>`, which adds the keep-id layer (`container/keep-id/Containerfile`). With `w_desktop`, also build the desktop (`desktop`: vnc-desktop-podman's `d_build` of its target and the layers it needs). Run it to update images |
| `w_secrets [-f]` | Create the pod's secrets if missing (`-f`: replace them after `w_rm`) |
| `w_secret_set NAME` | Store or replace `<pod>-NAME` (e.g. `openai-key`, `mcpo-key`) from TTY or stdin without printing it |
| `w_up` | Build any image that is missing (desktop included), create the pod (or check existing ports) and secrets if missing, then (re)start every active component and the desktop. Run it again after `w_build` or a settings change; data is kept |
| `w_update [COMP...]` | Pull/rebuild images, restart via `w_up`, and prune superseded `localhost/webuipod-*` image IDs |
| `w_run COMP` | (Re)start one component (`open-webui`, `open-terminal`, or an enabled sidecar) |
| `w_info` / `w_ps` / `w_pods` | Settings and status / this pod's containers / all pods and their containers |
| `w_doctor` | Verify pod/containers, Open WebUI health, `$w_ollama_url`/`$w_openai_url` reachability from inside the pod, and CUDA |
| `w_backup [FILE]` / `w_restore FILE` | Snapshot `webui.db` (via SQLite online backup), `uploads/`, and `vector_db/` skipping caches / restore while stopped |
| `w_desktop_terminal` | Show status and live health of the desktop's bare-metal `install_server_openterminal` |
| `w_systemd [--print\|--install\|--uninstall]` | Print, install, or remove a rootless systemd user unit for `$w_pod` |
| `w_logs [COMP] [OPTIONS]` | `podman logs` of a component (default `open-webui`), with its options, e.g. `-f`, `--tail 50` |
| `w_exec COMP CMD...` | Run a command in a component (`-it` on a TTY, `-i` when piped) |
| `w_terminal_key` | Print Open Terminal's API key, to connect another client yourself |
| `w_down` / `w_start` | Stop / start the whole pod, desktop included |
| `w_rm [-f] [--secrets]` | Remove the pod and its containers (`--secrets` also deletes `<pod>-*` secrets); data and homes are kept |

## Settings

Put these in `.env` (mode 600, gitignored), or in a file named by `$w_dotenv`.
See [`.env.example`](.env.example) for a template with all defaults commented out (`cp .env.example .env && chmod 600 .env`).

| Setting | Default | Purpose |
|---------|---------|---------|
| `w_pod` | `webui` | Pod name. Containers are named `<pod>-<component>` and secrets `<pod>-…`, so several pods can coexist |
| `w_data` | `~/.local/share/webuipod` | Data: `open-webui/` (database, uploads, model caches, HOME), `open-terminal/home/`, `workspace/` (Open Terminal's working directory) |
| `w_bind` | *(all interfaces)* | Host address for the published ports, e.g. `127.0.0.1`. Also applies to a desktop's ports |
| `w_comps` | `(open-webui open-terminal)` | Components `w_up` runs |
| `w_webui_tag` / `w_webui_port` | `cuda` / `3000` | Open WebUI image tag (`main`: CPU only, smaller) and host port |
| `w_ollama_url` / `w_openai_url` | *(none)* | Model backends: `OLLAMA_BASE_URL`, `OPENAI_API_BASE_URL` |
| `w_gpu` | `auto` | NVIDIA GPU for `cuda` images (`open-webui` and `open-terminal`): `auto` (when the host has a CDI spec), `1`, `0` |
| `w_terminal_tag` | `openshift` | Open Terminal image: `openshift` (minimal, non-root), `slim`, `alpine`, `latest` (full toolkit), `cuda`, `agents` |
| `w_terminal_port` / `w_terminal_host_port` | `8000` / *(none)* | Open Terminal's port in the pod, and an optional host port for it |
| `w_pod_ports` | `()` | More ports the pod publishes (on `w_bind`), for containers that join it, e.g. the neo4jpod project's databases: `(7474:7474 7687:7687)`. Fixed when the pod is created |
| `w_desktop` / `w_desktop_target` / `w_vnc_rc` | *(none)* / *(none)* / `../vnc-desktop-podman/env.rc` | Desktop in the pod; with `w_desktop` set, `source env.rc` also loads vnc-desktop-podman's `d_*` commands for it (see above) |
| `w_desktop_terminal` | `0` | Set `1` (with `w_desktop`) to seed the desktop's bare-metal `install_server_openterminal` into `MACHINE_CONNECTIONS` |
| `w_tls` / `w_tls_port` / `w_tls_image` / `w_tls_cert` / `w_tls_key` | `0` / `3443` / `caddy:2-alpine` / *(auto)* / *(auto)* | HTTPS reverse proxy sidecar in front of Open WebUI (`https://<host>:$w_tls_port`) |
| `w_mcpo` / `w_mcpo_port` / `w_mcpo_image` / `w_mcpo_config` / `w_run_opts_mcpo` | `0` / `8002` / `mcpo:main` / *(seeds `time`)* / `()` | MCP-to-OpenAPI proxy sidecar (`http://localhost:$w_mcpo_port`, optional `<pod>-mcpo-key` secret) |
| `w_llama` / `w_llama_port` / `w_llama_image` / `w_llama_model` / `w_llama_models_dir` / `w_llama_args` / `w_run_opts_llama` | `0` / `8003` / `llama.cpp:server-cuda` / *(none)* / `~/.cache/llama.cpp` / `()` / `()` | Local `llama-server` sidecar, auto-wired as Open WebUI's OpenAI backend when `w_openai_url` is empty |
| `w_searxng` / `w_searxng_port` / `w_searxng_image` / `w_run_opts_searxng` | `0` / `8081` / `searxng:latest` / `()` | Private SearXNG web-search sidecar, auto-wired into Open WebUI RAG web search |
| `w_run_opts_open_webui` / `w_run_opts_open_terminal` | `()` | Extra `podman run` options per component |

## Optional sidecars

- **HTTPS (`w_tls=1`):** runs a rootless Caddy container (`container/tls/env.rc`) terminating TLS on `w_tls_port` (`3443` -> `:8443`), so microphone/voice input and Web Crypto work over LAN (`w_bind=""`). Generates a self-signed cert under `w_data/tls/` unless `w_tls_cert`/`w_tls_key` are provided.
- **MCP proxy (`w_mcpo=1`):** runs `mcpo` (`container/mcpo/env.rc`) on `127.0.0.1:8002` from `w_data/mcpo/config.json` (or `w_mcpo_config`); when `w_mcpo_config` is unset and `w_data/mcpo/config.json` does not exist, it seeds a working `time` (`mcp-server-time`) server because `mcpo` requires at least one entry in `mcpServers`, and `w_run mcpo` validates that `mcpServers` is non-empty before starting the container. Store an optional API key with `w_secret_set mcpo-key`.
- **Local `llama-server` (`w_llama=1`):** mounts `w_llama_models_dir` read-only (`container/llama/env.rc`), serves `w_llama_model` on `127.0.0.1:8003/v1` with CDI GPU when using a `*cuda*` image, and wires `OPENAI_API_BASE_URL` automatically if `w_openai_url` is unset.
- **Private web search (`w_searxng=1`):** runs SearXNG (`container/searxng/env.rc`) on `127.0.0.1:8081` with a generated `settings.yml` (mode 600) and enables `RAG_WEB_SEARCH_ENGINE=searxng` in Open WebUI.

## How it works

- **Pod:** `podman pod create --share net --userns=keep-id -p <bind>:3000:8080`. The
  containers share only the network, and each keeps its own hostname and IPC. With
  keep-id, your UID is the same inside the pod as on the host.
- **Open WebUI** starts as root in its upstream image. In a keep-id pod, root's files would
  belong to a subordinate UID on the host. `w_build` therefore adds a small layer that makes your
  user the image's user and gives it the one directory Open WebUI writes outside its data
  directory (`/app/backend/open_webui/static`, 2.7 MB). `w_run` also passes `--user
  <uid>:<gid>`. All caches (Hugging Face, Whisper, tiktoken) and HOME are under
  `w_data/open-webui`.
- **Open Terminal** (upstream image, unchanged) runs as you, with its home in
  `w_data/open-terminal/home` and its working directory in `w_data/workspace`. Anything
  that runs in it can use the network and those directories: it is a shell for the
  model, so give it only data you would give a shell.
- **Secrets:** `w_secrets` creates three podman secrets: `<pod>-webui-key`
  (`WEBUI_SECRET_KEY`, signs sessions), `<pod>-terminal-key` (Open Terminal's API key,
  mounted as a file, `OPEN_TERMINAL_API_KEY_FILE`) and `<pod>-machines` (Open WebUI's
  `MACHINE_CONNECTIONS`: the terminal at `http://localhost:8000` with that key). Open
  WebUI stores the connection in its database on its first start. If you change the key
  later (`w_rm` first if containers exist, then `w_secrets -f`), update the connection under Admin Settings › Integrations.
  `-f` also replaces `<pod>-webui-key`, which signs every Open WebUI user out.

## Tests

```bash
bash tests/shellcheck.sh    # 0 warnings
bash tests/test_env.sh      # env.rc with a stubbed podman
bash tests/smoke.sh         # a running pod (after w_up)
```

`WIP/` (gitignored) holds the early experiments this project grew from.

## License

Apache 2.0 ([LICENSE](LICENSE)).
