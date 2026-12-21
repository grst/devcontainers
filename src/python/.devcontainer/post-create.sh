#!/usr/bin/env bash
# Runs once after the container is created, and is safe to re-run by hand at any
# time (e.g. after adding a pyproject.toml).
#
# Its main job is to make Claude Code start straight into auto mode with nothing to
# click. That configuration lives in the container's CLAUDE_CONFIG_DIR volume,
# never in the repository, so it cannot leak into a Claude Code run on the host.
set -euo pipefail

CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
mkdir -p "$CLAUDE_DIR"

# Single-UID rootless podman (no /etc/subuid) runs as UID 0 in a user namespace
# whose /proc/self/setgroups is "deny", which makes `sudo` fail with EPERM even
# though we are already UID 0. Skip sudo when already root so this script stays
# identical across the multi-UID and single-UID templates.
as_root() {
    if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo "$@"; fi
}

# write_json <file> <jq filter> [jq args...]
# Merges into the file rather than replacing it, so re-running is idempotent and
# hand edits survive.
write_json() {
    local file="$1" filter="$2"
    shift 2
    [ -f "$file" ] || printf '{}\n' > "$file"
    local tmp
    tmp="$(mktemp)"
    jq "$@" "$filter" "$file" > "$tmp" && mv "$tmp" "$file"
}

echo '==> Configuring Claude Code for auto mode'
# defaultMode "auto" is only honoured from *user* settings -- Claude Code ignores
# it in a repo's .claude/settings.json so a repository cannot grant itself auto
# mode. $CLAUDE_CONFIG_DIR is user scope inside the container, so writing it here
# works and affects nothing on the host.
#
# The status line is the copy baked into the image, not one vendored per repo.
write_json "$CLAUDE_DIR/settings.json" \
    '.permissions = ((.permissions // {}) + {defaultMode: "auto"})
     | .statusLine = {type: "command", command: "sh /usr/local/share/devcontainer/statusline.sh"}'

# Skip the first-run onboarding and folder-trust prompts. These are internal config
# keys of the CLI rather than a documented API, so treat them as best effort: if a
# release renames one you just get the prompt back.
write_json "$CLAUDE_DIR/.claude.json" \
    '.hasCompletedOnboarding = true
     | .projects = ((.projects // {}) | .[$ws] = ((.[$ws] // {}) + {hasTrustDialogAccepted: true}))' \
    --arg ws "${PWD}"

# ---------------------------------------------------------------------------
# Claude Code credentials
# ---------------------------------------------------------------------------
# Which of the two ways this repo authenticates is the claudeAuth template option,
# surfaced as DEVCONTAINER_CLAUDE_AUTH in containerEnv. devcontainer-claude-auth has
# already refused the container if it is neither value, so the else branch here is
# api-key by elimination rather than by guess.
#
# Nothing below is fatal. post-create runs before the user has had any chance to log
# in, so it must never be the thing that stops them from doing so; up.sh is where a
# missing secret *is* fatal, because that is where KeePassXC can be reached and the
# cause reported.
if [ "${DEVCONTAINER_CLAUDE_AUTH:-}" = 'login' ]; then
    # No key is passed in at all in this mode, so there is nothing to pre-approve --
    # writing customApiKeyResponses here would only record an approval for a key that
    # will never arrive.
    if [ -s "$CLAUDE_DIR/.credentials.json" ]; then
        echo '    claudeAuth=login: a stored login is present in the config volume'
    else
        cat <<'EOF'
    claudeAuth=login: no stored login yet.
       Run `claude` in here and log in once. The credentials land in this
       container's own config volume, not on the host, and survive a rebuild --
       `podman volume rm` is what clears them.
EOF
    fi
    # Belt and braces with the start-time gate, which says the same thing louder: a
    # key in the environment beats the stored login, so login mode with a key set is
    # a session that silently bills the API.
    if [ -n "${ANTHROPIC_API_KEY:-}" ]; then
        echo '    !! but ANTHROPIC_API_KEY is set, and Claude Code prefers it over the login' >&2
    fi

# Pre-approve the API key, matched by its last 20 characters, which is how the CLI
# records the approval -- otherwise the first launch asks about it.
#
# Note the test is for a *non-empty* value. remoteEnv substitutes ${localEnv:X} with an
# empty string when X is unset on the host, so a missing secret arrives here as
# ANTHROPIC_API_KEY='' rather than as an unset variable.
elif [ -n "${ANTHROPIC_API_KEY:-}" ]; then
    write_json "$CLAUDE_DIR/.claude.json" \
        '.customApiKeyResponses = ((.customApiKeyResponses // {})
            | .approved = (((.approved // []) + [$k]) | unique)
            | .rejected = (.rejected // []))' \
        --arg k "${ANTHROPIC_API_KEY: -20}"
    echo '    claudeAuth=api-key: key found and pre-approved'
elif [ -s "$CLAUDE_DIR/.credentials.json" ]; then
    echo '    claudeAuth=api-key but no key arrived; falling back to the stored login'
else
    # Loud on purpose, and last-but-one in the output so it is the thing still on
    # screen. This is the state that prompted the check: no key, no stored login, and
    # `claude` announcing it is not logged in only once you try to use it.
    cat >&2 <<'EOF'

    !! No Claude Code credentials: claudeAuth=api-key, ANTHROPIC_API_KEY is empty and
       the config volume holds no login, so `claude` will start unauthenticated.
       Started with up.sh?      It should have failed first -- check host-secrets.sh.
       Started from VS Code?    up.sh never runs, and a desktop-launched window has
                                nothing to pass. Export DEVCONTAINER_ANTHROPIC_API_KEY
                                (that name, not ANTHROPIC_API_KEY -- see
                                devcontainer.json) in the shell you launch `code` from.
       Either way:              set claudeAuth=login instead and log in in here, or
                                run `claude` and log in once -- that login persists in
                                the config volume.

EOF
fi

# gh falls back to unauthenticated access, which is rate-limited to 60 requests/hour
# and cannot see private repositories, so say so rather than letting it surprise an
# agent mid-task.
if [ -n "${GH_TOKEN:-}" ]; then
    echo '    GH_TOKEN present (read-only by design; run `gh auth login` here to push)'
else
    echo '    No GH_TOKEN; gh is unauthenticated (60 req/hour, public repos only)'
fi

# Copilot CLI has no host-side secret: its login is made with `copilot login` in
# here and lives on its own config volume. The read-only GH_TOKEN above would
# otherwise take precedence over that login and fail, which is why the zsh config
# wraps `copilot` to drop it.
if [ -n "${COPILOT_GITHUB_TOKEN:-}" ]; then
    echo '    COPILOT_GITHUB_TOKEN present; copilot prefers it over any stored login'
else
    echo '    copilot: run `copilot login` here once; it persists in the config volume'
fi

# ---------------------------------------------------------------------------
# Shared agent instructions and skills
# ---------------------------------------------------------------------------
# The host's ~/.config/agents is mounted read-only at ~/.agents: one personal
# AGENTS.md and one skills/ directory for every harness. Copilot CLI is already
# wired up by then (~/.agents/skills is one of its defaults, and AGENTS.md comes in
# via COPILOT_CUSTOM_INSTRUCTIONS_DIRS in devcontainer.json). Claude Code knows
# neither location, so its config volume gets symlinks. Links rather than copies, so
# an edit on the host shows up in the next session without a rebuild.
echo '==> Linking shared agent instructions and skills from ~/.agents'
AGENTS_DIR="$HOME/.agents"

# link_shared <target> <link>
# Never replaces a real file or directory: one that exists was made in here by hand,
# and it lives in the config volume, so it survives rebuilds and deleting it would
# lose work. Replacing an existing link keeps the step idempotent.
link_shared() {
    local target="$1" link="$2"
    if [ -e "$link" ] && [ ! -L "$link" ]; then
        echo "    $link already exists and is not a link; leaving it alone"
        return
    fi
    ln -sfn "$target" "$link"
    echo "    $link -> $target"
}

if [ -d "$AGENTS_DIR" ]; then
    link_shared "$AGENTS_DIR/AGENTS.md" "$CLAUDE_DIR/CLAUDE.md"
    link_shared "$AGENTS_DIR/skills" "$CLAUDE_DIR/skills"
    # Both CLIs expect skills/<name>/SKILL.md. A plain file here shows up in neither
    # one, and nothing else reports it.
    if [ -e "$AGENTS_DIR/skills" ] && [ ! -d "$AGENTS_DIR/skills" ]; then
        echo "    !! $AGENTS_DIR/skills is not a directory; no skills will load from it" >&2
    fi
else
    echo "    $AGENTS_DIR is not mounted; skipping"
fi

# ---------------------------------------------------------------------------
# peon-ping
# ---------------------------------------------------------------------------
# Hooks run inside the container; sound and desktop notifications happen on the
# host through the relay. Every event is async except SessionStart, so hooks never
# block the session.
if [ "${DEVCONTAINER_PEON:-off}" = 'on' ] && [ -x "${CLAUDE_PEON_DIR:-/nonexistent}/peon.sh" ]; then
    echo '==> Wiring peon-ping hooks to the host relay'
    write_json "$CLAUDE_DIR/settings.json" \
        '(.hooks // {}) as $existing
         | ([{matcher: "", hooks: [{type: "command", command: $peon, timeout: 10}]}]) as $sync
         | ([{matcher: "", hooks: [{type: "command", command: $peon, timeout: 10, async: true}]}]) as $async
         | .hooks = ($existing
             + {SessionStart: $sync}
             + ($events | split(",") | map({key: ., value: $async}) | from_entries))' \
        --arg peon "${CLAUDE_PEON_DIR}/peon.sh" \
        --arg events "SessionEnd,SubagentStart,SubagentStop,UserPromptSubmit,Stop,Notification,PermissionRequest,PreToolUse,PostToolUseFailure,PreCompact"

    # The relay lives on the host's loopback, reachable via pasta's mapped address.
    # Without this fragment, firewall=on blocks the bridge.
    echo '169.254.1.1   # peon-ping relay on the host loopback (via pasta map-host-loopback)' \
        | as_root tee /etc/devcontainer/firewall-allowlist.d/10-peon.txt >/dev/null
elif [ "${DEVCONTAINER_PEON:-off}" = 'on' ]; then
    echo '==> peonPing=on but /opt/peon-ping/peon.sh is not executable; skipping hooks'
    as_root rm -f /etc/devcontainer/firewall-allowlist.d/10-peon.txt
else
    echo '==> peon-ping disabled (peonPing=off)'
    as_root rm -f /etc/devcontainer/firewall-allowlist.d/10-peon.txt
fi

# ---------------------------------------------------------------------------
# Python environment
# ---------------------------------------------------------------------------
# No `git config --global` anywhere in this script: safe.directory is baked into
# /etc/gitconfig in the image, and creating a ~/.gitconfig here would shadow it.
echo '==> Setting up the Python environment'
if [ -f pyproject.toml ]; then
    # --all-groups so dev/test dependency groups are present, which is what an
    # agent needs to actually run the test suite.
    if uv sync --all-groups; then
        echo "    .venv ready ($(uv run python -V 2>/dev/null))"
    else
        echo '    uv sync failed; fix pyproject.toml and re-run this script'
    fi
elif [ -f requirements.txt ]; then
    # --allow-existing, because .venv sits in the bind-mounted workspace and so
    # outlives every rebuild, and a bare `uv venv` asks "A virtual environment already
    # exists at `.venv`. Do you want to replace it?" -- a prompt in postCreateCommand
    # is a hang, not a question. Preserving rather than clearing is also what this
    # script's "safe to re-run by hand" contract implies; uv still replaces, without
    # asking, a venv whose interpreter has gone missing, which is the case that
    # actually needs it. UV_VENV_CLEAR=1 forces a rebuild from scratch (uv says so
    # in the prompt's own hint).
    uv venv --allow-existing && uv pip install -r requirements.txt
elif [ -d .venv ]; then
    echo '    Reusing the existing .venv'
else
    echo '    No pyproject.toml yet; creating a bare venv'
    uv venv
fi

if [ -f .pre-commit-config.yaml ] && [ -d .git ]; then
    echo '==> Installing pre-commit hooks (via prek)'
    prek install --install-hooks
fi

echo '==> Done. Start Claude Code with: claude'
