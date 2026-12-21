# AGENTS.md

Instructions and reference for coding agents working **on** this repository — and for
agents running **inside** a container built from it that need to know how their
environment behaves. The human-facing quick start is `README.md`; this file is the
complete reference.

## What this repo is

A personal dev container image plus a devcontainer Template that drops the setup into
any repository. Built for running Claude Code in auto mode with the host out of reach,
equally usable from a terminal and from VS Code.

| Artifact | Source | Contents |
| --- | --- | --- |
| `ghcr.io/grst/devcontainers/python` | `python/` | zsh + dotfiles, CLI tools, Claude Code, GitHub Copilot CLI, the firewall and isolation checks, uv + hatch, Python 3.14, ruff, prek, headless Chrome, rootless podman. |
| `ghcr.io/grst/devcontainer-templates/python` | `src/python/` | The Template for multi-UID rootless podman (`--userns=keep-id`, `vscode`, nested podman). |
| `ghcr.io/grst/devcontainer-templates/python-single-uid` | `src/python-single-uid/` | The Template for single-UID rootless podman hosts without `/etc/subuid` mapping (container `root` mapped directly to the host user; no nested podman). |

## Where to look

| To change… | Edit | Then also |
| --- | --- | --- |
| A tool or pinned download in the image | `python/Dockerfile` | Keep the `# renovate:` comment above the `ARG` (see [repository layout](#repository-layout)); add a check to `test/python/smoke.sh`. |
| Egress allowlist | `python/etc/firewall-allowlist.txt` | Logic lives in `python/bin/devcontainer-firewall`. |
| Allowed mounts | `python/etc/mount-allowlist.txt` | Logic lives in `python/bin/devcontainer-isolation`; add a negative case to `test/cases.sh`. |
| Claude auth gate | `python/bin/devcontainer-claude-auth` | Add a case to `test/cases.sh`. |
| Shell behaviour | `python/dotfiles/*` (undotted; dotted by the Dockerfile) | `smoke.sh` checks they parse and that `^R` is bound. |
| Generated `.devcontainer/` | `src/python/.devcontainer/*` and `src/python-single-uid/.devcontainer/*` | New `${templateOption:…}` must be declared in both `devcontainer-template.json` files; scripts must stay mode `100755`, and `up.sh`, `host-secrets.sh`, `post-create.sh` must stay byte-identical across both templates (CI enforces both). |
| Template options | `src/python/devcontainer-template.json`, `src/python-single-uid/devcontainer-template.json` | Document the option in this file and in `README.md`. |
| Publishing / tags | `.github/workflows/publish.yaml`, `.github/scripts/stamp-templates.sh` | See [publishing](#publishing). |
| Status line | `python/bin/statusline.sh` | One copy, installed into the image. |

## Rules that must not be broken

These are enforced by tests or by runtime gates; a change that needs to violate one is
a design change to discuss with the user, not something to work around.

1. **Security-relevant options have no default and hard-fail when unset.** `firewall`
   has no `default` in the template (CI asserts it), and `devcontainer-firewall` fails
   `devcontainer up` on anything but `on`/`off`. `claudeAuth` is validated the same way
   at runtime. Do not add a fallback value anywhere — not in the template, the scripts,
   or `devcontainer.json`.
2. **`/workspace` is the only writable host path.** Every other mount is a named volume
   or read-only. A new mount goes into `mount-allowlist.txt` (or
   `DEVCONTAINER_EXTRA_MOUNTS`) and must be `ro` unless it is a named volume.
3. **No host secret reaches the container except those deliberately passed.** Never
   mount `~/.ssh`, `~/.gnupg`, `~/.config/gh`, the host `~/.claude` root, or a container
   runtime socket; never forward `SSH_AUTH_SOCK`. `GH_TOKEN` stays read-only.
4. **No default `ANTHROPIC_API_KEY` passthrough.** `remoteEnv` reads only
   `DEVCONTAINER_ANTHROPIC_API_KEY`, which only `up.sh` sets, and only in `api-key` mode.
5. **Every pinned download carries a `# renovate:` comment**, or Renovate never bumps
   it. `PYTHON_VERSIONS` is the one hand-bumped exception.
6. **No interactive prompts in scripts.** `cp`/`mv`/`rm`/`ln` stay unaliased, and
   `post-create.sh` must stay idempotent and non-interactive (a prompt in
   `postCreateCommand` is a hang).
7. **Every "why" lives once, at the code it explains.** Put rationale in a comment next
   to the line it justifies; this file describes usage and contracts and points there.

## Verifying a change

```bash
shellcheck --severity=warning $(git ls-files '*.sh' 'python/bin/devcontainer-*')
for f in python/dotfiles/*.zsh python/dotfiles/zshrc; do zsh -n "$f"; done

docker build -t dc-python:test python/
bash test/cases.sh dc-python:test          # negative cases: gates and isolation
```

The full smoke test, including nested podman, needs rootless podman on a host — see
[tests](#tests). CI (`test.yaml`) runs the lint, template-source validation,
`cases.sh` and the docker-compatible part of `smoke.sh` on every pull request.

## Reference

The rest of this file is the complete reference. For the reasoning behind a particular
line, read the file it is in — `python/Dockerfile`, `python/bin/devcontainer-firewall`,
`python/bin/devcontainer-isolation`, `src/python/.devcontainer/*`.

## Use it in a repository

```bash
cd ~/projects/grst/some-repo

devcontainer templates apply \
  -t ghcr.io/grst/devcontainer-templates/python:0.0 \
  -a '{"firewall":"on"}'

.devcontainer/up.sh      # build/start under rootless podman, drop into zsh
claude                   # starts in auto mode; shift+tab reaches bypass
```

Template tags are explicit; `latest` is not reliable for these artifacts — `0.0` tracks
the newest build of `main`, and a release is an exact `X.Y.Z`. See
[publishing](#publishing).

`firewall` has no default, and the container refuses to start until it is set — see
[the firewall](#the-firewall-is-a-mandatory-choice). A non-interactive apply does not
itself refuse; it leaves the value empty and the runtime gate catches it. The other
options (`claudeAuth`, `pythonVersion`, `peonPing`, `imageTag`) all have defaults.

`claudeAuth` decides how Claude Code pays for itself in this repo, and defaults to
`login` — no API key enters the container at all. See
[how Claude Code authenticates](#how-claude-code-authenticates).

Re-applying the template over an existing `.devcontainer/` is how you upgrade a repo.
`post-create.sh` is idempotent and safe to re-run by hand, which is what you want after
adding a `pyproject.toml` to a repo that did not have one.

| Task | Command, from the repo root |
| --- | --- |
| One-off command in the container | `devcontainer exec --workspace-folder . --docker-path podman uv run pytest` |
| Rebuild after editing the config | `.devcontainer/up.sh --remove-existing-container` |
| Rebuild ignoring the layer cache | `.devcontainer/up.sh --remove-existing-container --build-no-cache` |
| Find the container | `podman ps -a --filter label=devcontainer.local_folder=$PWD` |
| Throw away caches, venvs and the Claude login | `podman volume ls -q --filter name=$(basename $PWD) \| xargs -r podman volume rm` |

A shell function worth having on the host, since `--docker-path` has to be repeated on
every invocation:

```bash
dcx() { devcontainer exec --workspace-folder . --docker-path podman "$@"; }
# dcx claude -p 'run the test suite and fix what fails'
```

## The isolation contract

Two goals. Everything in the setup follows from them, and anything that served neither
was left out.

**1. The agent cannot modify anything on the host.** `/workspace` is the only writable
window onto host files. Everything else is a podman *named volume* — which lives in
podman's own storage, not at a host path — or is mounted read-only.

**2. No host secret reaches the agent** beyond the ones deliberately handed to it.
Never mounted at any permission: `~/.ssh`, `~/.gnupg`, `~/.config/gh`, and the host
`~/.claude` **root**. (The peon-ping mount targets the `hooks/peon-ping`
subdirectory, which exposes none of those.)

`devcontainer-isolation` runs first in `postStartCommand` and **fails `devcontainer
up`** if any of that is violated: it compares `/proc/self/mountinfo` against
`/etc/devcontainer/mount-allowlist.txt`, and separately rejects a mounted container
runtime socket, a set `SSH_AUTH_SOCK`, and a non-empty `~/.ssh` / `~/.gnupg` /
`~/.config/gh`. The runtime socket and the forwarded agent are the two that matter most
— the script's header explains why each is worse than it looks.

It runs *inside* the container because VS Code's Dev Containers extension
[forwards your host SSH agent and copies your host `~/.gitconfig`](https://code.visualstudio.com/remote/advancedcontainers/sharing-git-credentials)
on its own, and those are application-scoped *user* settings that a repository cannot
turn off. Checking from inside means the guarantee holds however the container was
started. (The copied gitconfig is not a security problem, only a functional one: it
carries `commit.gpgSign = true` while no signing key is mounted. The `GIT_CONFIG_*`
override in `devcontainer.json` neutralises it.)

A legitimate extra mount is declared rather than exempted:

```jsonc
"mounts": ["source=${localEnv:HOME}/models,target=/opt/models,type=bind,readonly"],
"containerEnv": { "DEVCONTAINER_EXTRA_MOUNTS": "/opt/models:ro" }
```

**Nested containers do not weaken either goal.** The image ships rootless podman
(see [containers inside the container](#containers-inside-the-container)) rather than
mounting a host runtime socket, which `devcontainer-isolation` rejects and will keep
rejecting — it is the one thing in this setup that would hand an agent the whole host.
Making the nested case work costs `CAP_SYS_ADMIN` and `unmask=/proc/*`, and both are
confined to the container's rootless user namespace: `smoke.sh` asserts that a
read-only bind still cannot be remounted read-write and that a non-namespaced host
sysctl still cannot be written. A nested container also inherits the egress
allowlist, because pasta forwards its traffic through sockets in this container's
network namespace — also asserted, since otherwise `podman run` would be a
one-command way around `firewall=on`.

**What this does not protect against.** The container user has passwordless `sudo`,
which every devcontainer image provides and which normal development depends on. So an
agent that *decides* to disable the firewall or edit the allowlist can. The firewall
stops a prompt-injected or careless agent from reaching the internet; it is not a
boundary against one that sets out to escape. The container itself is that boundary.

## The firewall is a mandatory choice

There is no default anywhere, and the gate is implemented at two independent layers so
that hand-editing the generated config cannot silently disable it.

**Layer 1, the template.** `options.firewall` declares `enum: ["on", "off"]` with no
`default`, so there is no value to fall back to and the VS Code template picker has to
ask. CI asserts that no default ever gets added.

Do not rely on layer 1 alone: a non-interactive `devcontainer templates apply` with the
option omitted **does not refuse**. It substitutes an empty string and exits 0, leaving
`"DEVCONTAINER_FIREWALL": ""` in the generated config — measured, and pinned by a test
so a change in CLI behaviour shows up. That is exactly why layer 2 exists.

**Layer 2, the runtime.** `devcontainer-firewall` runs as `postStartCommand`, and:

| `DEVCONTAINER_FIREWALL` | |
| --- | --- |
| unset, or anything other than `on`/`off` | prints what to set and why, exits non-zero → **`devcontainer up` fails** |
| `on` | asserts `NET_ADMIN` really is present, builds the ipset, default-DROPs egress over **both** families, then **verifies** by probing an allowed and a blocked host per family |
| `off` | warns that egress is unrestricted, succeeds |

The verification exists because installing rules is not the same as rules taking
effect; it has already caught a real IPv4-only hole that `iptables -S` showed as
perfectly correct. The script's header has the postmortem. If any probe disagrees with
the intent, the container fails rather than reporting a firewall it does not have.

The active state is written to `/run/devcontainer/firewall.state`, which the shell
prompt and the Claude Code status line both display, so an unattended session never
leaves you guessing.

### Extending the allowlist

Drop a `.txt` file into `/etc/devcontainer/firewall-allowlist.d/`, numbered above `00`,
rather than editing the shipped list — that way your additions survive an image
rebuild:

```dockerfile
RUN echo 'my-registry.example.com' \
    > /etc/devcontainer/firewall-allowlist.d/50-project.txt
```

One entry per line: a domain (every A and AAAA record it resolves to is allowed), a
CIDR block, a bare address, or `+github-meta` to expand GitHub's published ranges. The
last one matters because `github.com` and friends sit behind large rotating pools, so a
resolved A record goes stale within minutes.

## Claude Code

Sessions start in **auto mode**: a classifier reviews each action before it runs, rather
than nothing reviewing it. `post-create.sh` writes `permissions.defaultMode = "auto"`
into `$CLAUDE_CONFIG_DIR/settings.json` on the config volume — it has to go to user
scope, because Claude Code deliberately ignores `auto` from a repo's settings so a
repository cannot grant itself auto mode.

`bypassPermissions` is available but not active: the container's `claude()` shell
function passes `--allow-dangerously-skip-permissions`, which adds bypass to the
shift+tab cycle without turning it on. Reach for it when auto mode's fallback gets in
the way — after 3 consecutive or 20 total classifier blocks auto mode pauses and starts
prompting, and in headless `claude -p` runs repeated blocks abort the session.

The status line (context usage, session tokens, elapsed time, rate limits, cost) lives
at `/usr/local/share/devcontainer/statusline.sh` in the image, so there is one copy to
maintain rather than one vendored per repo.

### How Claude Code authenticates

Per repo, via the `claudeAuth` template option. Both values are real choices; the
default is the one that carries no host credential.

| `claudeAuth` | What happens |
| --- | --- |
| `login` *(default)* | No API key is passed in. Run `claude` in the container and log in once. |
| `api-key` | `up.sh` resolves an Anthropic API key on the host and injects it, billing the API. |

```bash
devcontainer templates apply \
  -t ghcr.io/grst/devcontainer-templates/python:0.0 \
  -a '{"firewall":"on","claudeAuth":"login"}'
```

`devcontainer-claude-auth` runs from `postStartCommand` and fails the container on any
other value, including the empty one a hand-edited `devcontainer.json` can produce. It
is the one check that does *not* run through `sudo`: it reads an environment variable
and changes nothing.

**Upgrading a repo applied before this option existed** will therefore fail on the next
start, with a message naming the two values — re-apply the template, or add
`"DEVCONTAINER_CLAUDE_AUTH"` to `containerEnv` by hand. A repo staying on `api-key` also
has to rename its host export to `DEVCONTAINER_ANTHROPIC_API_KEY`; `up.sh` does that for
you, VS Code does not.

**The login is per container and persists.** Claude Code writes it to
`$CLAUDE_CONFIG_DIR/.credentials.json`, which is on the `claude-config-${devcontainerId}`
volume — so it survives `up.sh --remove-existing-container`, two repos never share one,
and nothing about it exists on the host. The volume-teardown recipe
[above](#use-it-in-a-repository) is what clears it. With `firewall=on` the OAuth flow
works unchanged: `claude.ai` and `console.anthropic.com` are in the base allowlist. If
`claude` tries to open a browser the container has no display for, take the URL it
prints and finish the exchange on the host.

**`login` mode is enforced structurally, not by asking nicely.** `remoteEnv` reads
`${localEnv:DEVCONTAINER_ANTHROPIC_API_KEY}` — a devcontainer-specific name that only
`up.sh` sets, and only in `api-key` mode — rather than `${localEnv:ANTHROPIC_API_KEY}`.
An `ANTHROPIC_API_KEY` exported in the shell you launch `code` from therefore cannot
reach a login-mode container and silently bill the API instead of your subscription.
The variable is still `ANTHROPIC_API_KEY` on the inside, which is what Claude Code
reads. In `api-key` mode from VS Code, export **`DEVCONTAINER_ANTHROPIC_API_KEY`**.

## GitHub Copilot CLI

`copilot` is in the image next to `claude`, pinned in `python/Dockerfile` like every
other download and free to update itself inside a running container.

**It authenticates on its own.** Run `copilot login` once in the container; the login
lands in `$HOME/.copilot`, which is a named volume, so it survives a rebuild the way a
Claude Code login does. There is no host-side secret for it — the `GH_TOKEN` that
arrives from KeePassXC is read-only by design and cannot reach the Copilot API.

That last point has a sharp edge: `GH_TOKEN` and `GITHUB_TOKEN` take precedence over a
stored login, so the read-only token would break `copilot` even after a successful
`copilot login`. The container's `copilot()` shell function drops both for the call.
Export `COPILOT_GITHUB_TOKEN` if you would rather a token won.

With the firewall on, `api.githubcopilot.com` is in the base allowlist and
`+github-meta` now also expands GitHub's published `copilot` ranges — the endpoint sits
behind a rotating pool, so those ranges are what actually keep it reachable, and they
cover the feature-flag endpoint too.

## Shared agent instructions and skills

The host's `~/.config/agents` is bind-mounted **read-only** at `~/.agents` in every
container. It holds one harness-agnostic copy of your personal agent config:

```
~/.config/agents/
  AGENTS.md                  # personal instructions, loaded in every repo
  skills/<name>/SKILL.md     # Agent Skills format
```

| | Claude Code | Copilot CLI |
| --- | --- | --- |
| `AGENTS.md` | `~/.claude/CLAUDE.md` → `~/.agents/AGENTS.md` (symlink, `post-create.sh`) | `COPILOT_CUSTOM_INSTRUCTIONS_DIRS=~/.agents` (`devcontainer.json`) |
| `skills/` | `~/.claude/skills` → `~/.agents/skills` (symlink, `post-create.sh`) | read natively from `~/.agents/skills` |

It is read-only so an agent cannot rewrite instructions that every later session,
in any container and on the host, will follow. Edit on the host; a new session
picks the change up without a rebuild. `initializeCommand` creates the directory
if it is missing, and an empty one is fine.

A `CLAUDE.md` or `skills/` you created by hand in the container's config volume is
left alone rather than replaced by the link; `post-create.sh` says so when that
happens.

## Secrets: KeePassXC on the host, environment variables into the container

Nothing sensitive is mounted, so credentials arrive as environment variables that
`up.sh` resolves on the host via `host-secrets.sh`: already exported → Secret Service
(KeePassXC's FdoSecrets integration, which needs no master password while the database
is unlocked).

**A secret that cannot be resolved is fatal**: `up.sh` prints what was unavailable and
refuses to create the container. To start one anyway, say so:

```bash
DEVCONTAINER_SKIP_SECRETS=1 .devcontainer/up.sh
```

| Variable | KeePassXC entry title | Notes |
| --- | --- | --- |
| `DEVCONTAINER_ANTHROPIC_API_KEY` | `Anthropic API key` | Fetched **only** when `claudeAuth=api-key`; arrives in the container as `ANTHROPIC_API_KEY`. |
| `GH_TOKEN` | `GitHub read-only token (devcontainer)` | Must be **read-only**. |

With `claudeAuth=login`, `host-secrets.sh` skips the Anthropic lookup entirely, so a
locked KeePassXC no longer stops the container from starting. It reads the mode back out
of the applied `.devcontainer/devcontainer.json`.

Override a title per machine: `export ANTHROPIC_KEY_ENTRY=…`, `export
GH_TOKEN_ENTRY=…`.

**`GH_TOKEN` being read-only is the design, not a limitation.** It covers what an agent
needs constantly — clone, `gh api`, reading issues, PRs and CI logs — with no host
credential mounted, and an agent in auto mode holding it cannot push or change anything
on GitHub. When you actually want to push, run **`gh auth login` inside the
container**: that credential lands in the container's own volume and disappears with
it, so write access is an explicit act per container rather than an ambient capability.

Two things that will bite you otherwise:

- `up.sh` fetches secrets **before** repointing `DBUS_SESSION_BUS_ADDRESS` for podman,
  and that order is load-bearing — the script says why.
- **The VS Code path cannot fetch anything itself.** `up.sh` never runs there and
  `initializeCommand` cannot export variables back to the CLI, so Reopen-in-Container
  depends entirely on the variables already being in VS Code's environment. Start
  `code` from a shell that has them — and note the Anthropic one is
  `DEVCONTAINER_ANTHROPIC_API_KEY`, not `ANTHROPIC_API_KEY` — or use the default
  `claudeAuth=login` and log in inside the container instead, which needs nothing from
  the host at all.

KeePassXC one-time setup: *Settings → Secret Service Integration → Enable*, then
*Manage exposed database groups* and tick only the group holding these entries.
Exposing one group rather than the whole database keeps the blast radius small, since
every app on your session bus can read what is exposed. Verify without revealing
anything: `secret-tool lookup Title "Anthropic API key" | wc -c`.

## Shell

A curated subset of the host config, baked into the image. Source files live undotted
in `python/dotfiles/` and get their dots in the Dockerfile.

- **vi mode** with `KEYTIMEOUT=1` and a `-- NORMAL --` indicator on the right.
- **fzf**: `^R` history, `^T` files, `M-c` cd, all fd-backed.
- **History** on the `/commandhistory` volume, shared between shells, surviving
  rebuilds.
- Case-insensitive menu completion, `extendedglob`, `zmv`, `zargs`, `^x^e` to edit the
  current line in `$EDITOR`.
- A prompt that leads with the image flavour and firewall state, then the git branch
  and dirty marker.
- Aliases: `ll`/`la`/`l`, `st`/`co`/`ga`/`pu`/`pull`/`rcm`, `json`, mlr-backed
  `csv`/`tsv`, `vim`→`nvim`. Functions: `c`, `reload`, `rga-fzf`, `escape`.

`cp`, `mv`, `rm` and `ln` are deliberately **unaliased**: the usual `-i` flags block on
stdin, which stalls scripts and hangs an agent on what looks like a finished tool call.
The smoke test asserts it.

## Python

**uv is the default; hatch is available** for repos whose `pyproject.toml` expects it,
with its state on a named volume so environments and managed interpreters survive a
rebuild.

`UV_PYTHON=3.14` makes a bare `uv venv` / `uv sync` resolve to 3.14, while a project's
own `requires-python` or `.python-version` still wins. 3.14 and 3.13 are baked in;
anything else is downloaded on first use. `uv python install 3.12` works at runtime but
lands in an image layer rather than a volume, so add the version to `python/Dockerfile`
if you want it to stick.

Globally available via `uv tool`, each isolated from any project venv and from each
other: `ruff`, `prek`, `pre-commit`, `hatch`, `ipython`, `zizmor`, `cruft`.

`post-create.sh` sets the project environment up: `uv sync --all-groups` when there is a
`pyproject.toml`, `uv venv --allow-existing` plus `uv pip install` for a
`requirements.txt`, and otherwise a bare venv — reusing `.venv` if one is already there.
It reuses rather than replaces because `.venv` lives in the bind-mounted workspace and
so outlives every rebuild, and a bare `uv venv` would stop to ask whether to replace it,
which in `postCreateCommand` is a hang rather than a question. `UV_VENV_CLEAR=1` forces
a rebuild from scratch.

A headless browser is installed so an agent can look at rendered HTML — Google Chrome,
with `chromium` as a symlink to it (the Dockerfile explains why not `apt install
chromium`):

```bash
chromium --headless --no-sandbox --disable-gpu --hide-scrollbars \
  --virtual-time-budget=3000 --window-size=1280,900 \
  --screenshot=/tmp/render.png file:///workspace/report.html
chromium --headless --no-sandbox --dump-dom file:///workspace/report.html
```

`--no-sandbox` is required: the browser's own sandbox needs privileges the container
does not have, and the container is already the isolation boundary.

## Containers inside the container

`podman` works in here, rootless, nested inside the container's own rootless user
namespace. No host runtime socket is mounted, and none ever will be — that is the one
thing `devcontainer-isolation` treats as a container escape.

```bash
podman run --rm docker.io/library/alpine:3.22 echo hello
podman build -t mine:dev .
podman run --rm -v /workspace:/src:ro mine:dev pytest
```

Pulled images live on a named volume (`containers-${devcontainerId}`), so they survive
a rebuild and stay out of the container's own filesystem — the kernel will not stack
overlay on overlay, and a graph root left inside the container forces the slower
fuse-overlayfs path.

With `firewall=on`, the base allowlist covers Docker Hub, ghcr.io, quay.io and
mcr.microsoft.com. Registries need both an API host and a blob CDN, and those CDN
names sit behind rotating pools resolved once at container start, so a pull that
worked an hour ago can stop working in a long-running container; restarting it
re-resolves everything. Add your own registry the usual way, with a `.txt` in
`/etc/devcontainer/firewall-allowlist.d/`.

**Four runArgs make this work**, each documented at the line in `devcontainer.json`,
and none of them reaching past the container:

| | |
| --- | --- |
| `--cap-add=SYS_ADMIN` | `newuidmap` maps the nested subuid range, and the kernel wants `CAP_SYS_ADMIN` over the new namespace because the setuid binary's euid is not that namespace's owner. Scoped to a rootless user namespace, so it is not host privilege — see [the isolation contract](#the-isolation-contract). |
| `--security-opt=unmask=/proc/*` | A nested container must mount a fresh `procfs`, and the kernel refuses while podman's masked `/proc` paths would be hidden by it. |
| `--device=/dev/net/tun` | pasta builds the nested container's network on a tap device. |
| `--device=/dev/fuse` | The fuse-overlayfs storage path, for kernels that will not mount overlay unprivileged. |

The other half is inside the image: `/etc/subuid` is rewritten to ranges that exist
in the outer `--userns=keep-id` mapping. The base image's `vscode:100000:65536` does
not, and the failure is unrecognisable — `cannot set up namespace using
/usr/bin/newuidmap` on every podman command. `python/Dockerfile` has the arithmetic.

No Docker-compatible socket is running, because nothing should have one it did not
ask for. Tools that insist on one (testcontainers, for example) get it by starting
the service themselves — podman answers the Docker API on it:

```bash
podman system service --time 0 unix:///tmp/podman.sock &
export DOCKER_HOST=unix:///tmp/podman.sock
```

That socket talks to the container's own rootless podman, so it is not what
`devcontainer-isolation` refuses — which is a socket from *outside*, reaching the
host's runtime. The check tells the two apart by which filesystem the socket is on.

## Single-UID rootless podman (`python-single-uid`)

On hosts that run rootless podman without subordinate UID/GID mapping (empty
`/etc/subuid` and `/etc/subgid`, so `podman info --format '{{json .Host.IDMappings}}'`
reports `size: 1`), only container UID `0` exists and `--userns=keep-id` cannot be used.
Apply `ghcr.io/grst/devcontainer-templates/python-single-uid` instead of `python`:

```bash
devcontainer templates apply \
  -t ghcr.io/grst/devcontainer-templates/python-single-uid:0.0 \
  -a '{"firewall":"on"}'
```

It uses the same `ghcr.io/grst/devcontainers/python` image and keeps the same isolation
contract and egress firewall:

- **Still 100% rootless on the host.** Container UID `0` maps directly to your
  unprivileged host UID/GID, so `/workspace` files keep your ownership, read-only binds
  stay locked `ro`, and non-namespaced host sysctls remain unwritable.
- **No nested podman.** Subordinate UIDs are required for nested user namespaces, so
  `--cap-add=SYS_ADMIN`, `--security-opt=unmask=/proc/*`, `--device=/dev/net/tun`,
  `--device=/dev/fuse`, and the `containers` volume are omitted.
- **No `sudo`.** A single-UID user namespace sets `/proc/self/setgroups` to `deny`, so
  `sudo` fails with `EPERM` on `setgroups()`. `postStartCommand` and `post-create.sh`
  invoke commands directly as UID `0`. If you ever install apt packages at runtime,
  pass `-o APT::Sandbox::User=root` so apt does not attempt to drop to `_apt`.
- **Host storage prerequisite.** Extracting multi-UID image layers with a single mapped
  UID requires `ignore_chown_errors = "true"` under `[storage.options.overlay]` in
  `~/.config/containers/storage.conf`.

## peon-ping

Claude Code hooks run *inside* the container, but sound and desktop notifications
happen on the host, so `peon.sh` posts over HTTP to a relay on the host loopback that
drives PipeWire and `notify-send`. Enable with `-a '{"peonPing":"on"}'`.

`~/.claude/hooks/peon-ping` is bind-mounted **read-only** at `/opt/peon-ping` — a
writable bind here would let an agent in bypass mode edit hook scripts that the *host*
then executes. The container reaches the relay through pasta's mapped host loopback,
which `post-create.sh` allowlists only when `peonPing=on`, so `firewall=on` otherwise
keeps the host unreachable.

Check the path end to end:

```bash
curl -sS http://host.docker.internal:19998/health          # -> OK
printf '{"hook_event_name":"Stop","cwd":"/workspace"}' \
  | PEON_TEST=1 bash /opt/peon-ping/peon.sh
```

Accepted trade-off: this opens a network path from the container to one host service
that plays sounds and fires `notify-send`, so a compromised agent could spam those. It
cannot write host files through it. Use `peonPing=off` if you would rather not.

## Host prerequisites

Rootless **podman** and the [`devcontainer` CLI](https://github.com/devcontainers/cli)
(Arch: `devcontainer-cli` from the AUR, or `npm install -g @devcontainers/cli`; `up.sh`
falls back to `npx -y @devcontainers/cli`).

Podman needs the `overlay` kernel module, otherwise *every* build fails with
`mounting an overlay over build context directory: … no such device`:

```bash
grep overlay /proc/filesystems || sudo modprobe overlay
echo overlay | sudo tee /etc/modules-load.d/overlay.conf   # persist
```

A `modprobe: FATAL: Module overlay not found in directory /lib/modules/<version>` here
means the running kernel no longer matches the modules on disk after a kernel upgrade —
reboot. Where you cannot load modules, set
`mount_program = "/usr/bin/fuse-overlayfs"` under `[storage.options.overlay]` in
`~/.config/containers/storage.conf` instead, though it may need `podman system reset`.

Two more device nodes have to exist on the host, because `devcontainer.json` passes
them in and podman refuses to create the container when one is missing — they are what
[podman inside the container](#containers-inside-the-container) runs on:

```bash
ls /dev/net/tun /dev/fuse || sudo modprobe tun fuse
printf 'tun\nfuse\n' | sudo tee /etc/modules-load.d/devcontainer.conf   # persist
```

`tun` is normally already loaded, since pasta uses it for the container's own network.

### If builds fail with `sd-bus call: … Input/output error`

crun creates the container's cgroup scope by asking the session bus for
`org.freedesktop.systemd1`. On sessions started with `dbus-launch` (common with
`startx`), `DBUS_SESSION_BUS_ADDRESS` points at a plain dbus-daemon socket in `/tmp`
with no systemd service, and the call fails. `up.sh` works around it, but the VS Code
extension and bare `podman` calls inherit the broken value, so fix it at the session
level:

```bash
export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"   # in ~/.zshrc
```

Podman-only fallback that bypasses sd-bus entirely (rootless containers then run
without cgroup resource limits), in `~/.config/containers/containers.conf`:

```toml
[engine]
cgroup_manager = "cgroupfs"
```

### VS Code

Two *user* settings — both application-scoped, so neither can live in the repo:

```jsonc
{
  "dev.containers.dockerPath": "podman",
  // Do not copy the host ~/.gitconfig in. Harmless if you forget, since the
  // GIT_CONFIG_* override in devcontainer.json covers it, but cleaner this way.
  "dev.containers.copyGitConfig": false
}
```

Then *Dev Containers: Reopen in Container*. If the extension forwards a running SSH
agent, `devcontainer-isolation` will fail the container on purpose; stop the agent
before launching, or use `up.sh`.

## Repository layout

```
python/                 the image: Dockerfile, dotfiles/ (undotted), bin/, etc/
src/python/             the devcontainer Template for multi-UID rootless podman
src/python-single-uid/  the devcontainer Template for single-UID rootless podman
test/                   cases.sh (gate + isolation cases), python/ (fixture repo + smoke.sh)
```

Registry namespaces are split on purpose. `devcontainers/action` would publish a
template with id `python` to `ghcr.io/grst/devcontainers/python`, which is where the
*image* lives, so the publish workflow uses the CLI's `--namespace` to put templates
under `ghcr.io/grst/devcontainer-templates/` instead.

Every downloaded version is an `ARG` with a `# renovate:` comment above it naming its
datasource. [Renovate](https://docs.renovatebot.com/) (`renovate.json`) uses those
comments to open bump PRs, and it handles the `FROM` line and the Actions versions
too. Releases have to be 7 days old first (`minimumReleaseAge`), and nothing
automerges. A new pinned download needs the same comment, or Renovate never sees it.
`PYTHON_VERSIONS` is the exception and is bumped by hand. The image is amd64-only.

## Publishing

One workflow, `publish.yaml`, builds the image and the template in the same run from the
same commit — because the template's `devcontainer.json` is what names the image, and
publishing them on separate triggers is what let them drift.

| Trigger | Image | Template |
| --- | --- | --- |
| push to `main` | `latest`, `sha-<short>` | `0.0.0-main.g<short>`, `0.0`, `0` |
| tag `v0.1.0` | `0.1.0`, `0.1`, `0`, `latest` | `0.1.0`, `0.1`, `0`, and `latest` if it is the greatest version published |
| weekly schedule, or dispatch with `rebuild` | `latest`, `sha-<short>`, `build-YYYYMMDD` | — |

Every publish runs the whole of `test.yaml` first and pushes only if it passes.

The weekly rebuild is for what Renovate cannot see. The apt packages are unpinned, and
with the layer cache they would stay at the first build's versions until a Dockerfile
change invalidated them. The rebuild skips the cache, so Ubuntu, `gh`, chrome and
podman updates land within a week. It re-points `latest` and `sha-<short>` at the new
build, so `sha-` means "the newest build of that commit". Use `build-YYYYMMDD` or a
digest to pin one exact image.

**Pin an explicit template tag; do not rely on `latest`.** The `devcontainer` CLI
decides that tag itself, and only moves it onto the greatest version already published —
so a main build, which is a prerelease below every release, usually will not get it. The
first main publish produced `0`, `0.0`, `0.0.0-main.g<sha>` and no `latest` at all,
which is worth knowing before wondering why `apply -t …:latest` fails. Each publish
prints exactly what it pushed:

```
{"python":{"publishedTags":["0","0.0","0.0.0-main.g60947ed"],"version":"0.0.0-main.g60947ed"}}
```

A bare major is not a release line either — since main publishes `0.0.0-main.…`, the
`0` tag moves with main as well as with `0.x` releases. That is the CLI's tag scheme,
not a choice this repo makes. `0.0` is a usable short handle for the newest main build,
since main builds are the only thing publishing `0.0.x` versions until an actual
`v0.0.x` release exists.

The template's version comes from the ref, never from the repo;
`.github/scripts/stamp-templates.sh` derives it and explains the details. A release also
stamps `options.imageTag.default` to the version being released, so applying
`…/python:0.1.0` pins you to the image built in that same run. The copy published from
`main` keeps `latest`.

Template *sources* are validated in `test.yaml` on every pull request — id matches the
directory, every `${templateOption:…}` is declared, `options.firewall` still has no
default, and the `.devcontainer/*.sh` scripts are mode `100755`.

## Tests

`test/python/smoke.sh` runs inside a built container and checks the things that rot
silently — a tool gone from the archive, a dotfile that stopped parsing, `^R` no longer
bound to fzf, hatch pointed at the wrong uv. It also covers nested podman: each of the
four runArgs separately (so a missing one is named rather than guessed at), `run`,
`build`, a nested container running as another uid, that the egress allowlist applies
to nested containers too, and that `CAP_SYS_ADMIN` in here still cannot remount a
read-only bind or write a host sysctl.

`test/cases.sh` covers the negative cases, which are the ones that matter: an unset
firewall choice fails the container, `firewall=on` without `NET_ADMIN` fails it, an
unset or unrecognised `claudeAuth` fails it, and the isolation check fails on a writable
extra mount, an `ro`-declared-but-`rw`-mounted path, a forwarded SSH agent, and a
mounted runtime socket — while accepting a socket the container's own podman created,
which is not a window onto the host runtime.

```bash
docker build -t dc-python:test python/
bash test/cases.sh dc-python:test

podman run --rm --userns=keep-id --security-opt=label=disable \
  --cap-add=NET_ADMIN --cap-add=NET_RAW \
  --cap-add=SYS_ADMIN --security-opt 'unmask=/proc/*' \
  --device /dev/net/tun --device /dev/fuse \
  -v smoke-containers:/home/vscode/.local/share/containers \
  -e DEVCONTAINER_FIREWALL=off -e DEVCONTAINER_CLAUDE_AUTH=login \
  -v "$PWD/test/python:/workspace" \
  dc-python:test \
  bash -c 'sudo -E /usr/local/bin/devcontainer-firewall && bash smoke.sh'
```

Run that one under podman, not docker. Starting a nested container needs
`CAP_SYS_ADMIN` to be *effective*, and only podman raises `--cap-add` into the
ambient set for a non-root container user — under docker the capability sits in the
bounding set alone, so pasta and crun both fail their `pivot_root` and the nested
`run`/`build`/egress checks skip rather than pass. CI therefore covers everything
up to starting a nested container (packages, devices, `/proc`, the subuid
arithmetic, storage and the user namespace via `podman info`); the rest, and the
`CAP_SYS_ADMIN` containment probes, are exercised here, on a host.

Both run in CI on every pull request, alongside the template-source validation and a
`shellcheck` / `zsh -n` lint job.
