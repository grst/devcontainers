# devcontainers

A dev container for running coding agents (Claude Code, GitHub Copilot CLI) in auto
mode without giving them access to your machine. It works from a terminal and from
VS Code.

- **Your host stays out of reach.** The repository is the only host folder the
  container can write to. SSH keys, GPG keys, and your GitHub and Claude logins are
  never mounted, and the container refuses to start if any of them are.
- **Optional egress firewall.** Outbound traffic can be limited to an allowlist (the
  Anthropic API, PyPI, npm, GitHub, container registries, and a few more).
- **Ready to code.** zsh, uv + Python 3.14, ruff, prek, Claude Code, Copilot CLI,
  headless Chrome, and rootless podman for running containers inside the container.

The full details are in [AGENTS.md](AGENTS.md).

## Prerequisites

- Rootless [podman](https://podman.io/)
- The [`devcontainer` CLI](https://github.com/devcontainers/cli):
  `npm install -g @devcontainers/cli` (on Arch, `devcontainer-cli` from the AUR)
- The `overlay`, `tun` and `fuse` kernel modules:

  ```bash
  sudo modprobe overlay tun fuse
  printf 'overlay\ntun\nfuse\n' | sudo tee /etc/modules-load.d/devcontainer.conf
  ```

## Getting started

Run this from the root of the repository you want to work in:

```bash
devcontainer templates apply \
  -t ghcr.io/grst/devcontainer-templates/python:0.0 \
  -a '{"firewall":"on"}'

.devcontainer/up.sh   # build and start the container, then open a shell in it
claude                # starts in auto mode
```

On a host running **rootless podman without subordinate UID/GID mapping** (no entries
in `/etc/subuid` / `/etc/subgid`, so `podman info` shows a `size: 1` UID mapping), use
the `python-single-uid` template instead:

```bash
devcontainer templates apply \
  -t ghcr.io/grst/devcontainer-templates/python-single-uid:0.0 \
  -a '{"firewall":"on"}'
```

It uses the same image, stays 100% rootless on the host (container UID `0` maps
directly to your host UID), and keeps the same isolation check and egress firewall,
without nested podman. Pulling multi-UID images on such a host requires
`ignore_chown_errors = "true"` under `[storage.options.overlay]` in
`~/.config/containers/storage.conf`.

The first time you run `claude`, log in. The login is kept in a volume that belongs to
this one container, so it survives rebuilds.

To use it from **VS Code**, add these to your user settings, then run *Dev Containers:
Reopen in Container*:

```jsonc
"dev.containers.dockerPath": "podman",
"dev.containers.copyGitConfig": false
```

## Configuration

Pass options as JSON to `-a` when you apply the template. Re-applying the template
with new options is also how you update a repository to a newer version.

| Option | Values | Default | |
| --- | --- | --- | --- |
| `firewall` | `on`, `off` | **none, required** | Limits outbound traffic to an allowlist. The container won't start until you choose. |
| `claudeAuth` | `login`, `api-key` | `login` | `login`: sign in inside the container with your subscription. `api-key`: inject an Anthropic API key from the host. |
| `pythonVersion` | e.g. `3.14`, `3.13` | `3.14` | Default Python for uv. A project's `requires-python` or `.python-version` takes precedence. |
| `peonPing` | `on`, `off` | `off` | Plays sounds and shows desktop notifications on the host through a peon-ping relay. |
| `imageTag` | image tag | `latest` | Pins the image version. |

Pin the template to an explicit tag: `0.0` is the newest build of `main`, and `X.Y.Z`
is a release. Don't use `latest`.

### Secrets

`up.sh` reads credentials from environment variables, or from KeePassXC through its
Secret Service integration. If a credential can't be found, the container won't start.

| Variable | KeePassXC entry | When |
| --- | --- | --- |
| `GH_TOKEN` | `GitHub read-only token (devcontainer)` | Always. Use a **read-only** token. To push, run `gh auth login` inside the container. |
| `DEVCONTAINER_ANTHROPIC_API_KEY` | `Anthropic API key` | Only with `claudeAuth=api-key`. |

To start without any secrets, run `DEVCONTAINER_SKIP_SECRETS=1 .devcontainer/up.sh`.
VS Code can't fetch secrets itself, so launch `code` from a shell that has the
variables exported.

### Allowing more hosts through the firewall

Add a `.txt` file to `/etc/devcontainer/firewall-allowlist.d/` with one domain, CIDR
block or IP address per line. You can do this in a Dockerfile layer, for example.

### Sharing agent instructions and skills

Anything in `~/.config/agents/` on the host (`AGENTS.md`, `skills/<name>/SKILL.md`) is
mounted read-only into every container. Claude Code and Copilot CLI both pick it up.

## Everyday commands

Run these from the repository root on the host.

| | |
| --- | --- |
| Open another shell | `.devcontainer/up.sh` |
| Rebuild after changing the config | `.devcontainer/up.sh --remove-existing-container` |
| Run a single command | `devcontainer exec --workspace-folder . --docker-path podman uv run pytest` |
| Delete caches, venvs and logins | `podman volume ls -q --filter name=$(basename $PWD) \| xargs -r podman volume rm` |

## Troubleshooting

- **`devcontainer up` fails with a message about firewall, claudeAuth or isolation.**
  This is intentional. The message tells you which setting to fix. For isolation errors,
  the most common cause is a forwarded SSH agent. Stop the agent, or start the container
  with `up.sh` instead of VS Code.
- **`sd-bus call: … Input/output error`.** Add
  `export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"` to your shell rc.
- **`mounting an overlay … no such device`.** The `overlay` module isn't loaded. See
  [prerequisites](#prerequisites). If `modprobe` says the module can't be found, reboot
  after a kernel upgrade.
