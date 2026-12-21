#!/usr/bin/env bash
# The negative cases: a gate that stops refusing, or an isolation check that stops
# noticing, fails silently in a way that only shows up when it matters. Each case
# starts a container with deliberately wrong flags and asserts the check's exit code.
#
#   bash test/cases.sh dc-python:test
#   ENGINE=podman bash test/cases.sh dc-python:test
#
# Run by test.yaml, and runnable by hand against a locally built image. Defaults to
# docker because that is what the runners have and nothing here is podman-specific;
# the podman-only parts (up.sh, --userns=keep-id) are exercised on the host, see
# AGENTS.md.
set -uo pipefail

IMAGE="${1:?usage: cases.sh <image>}"
ENGINE="${ENGINE:-docker}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORKSPACE="${REPO}/test/python:/workspace"

pass=0 fail=0
log="$(mktemp)"
trap 'rm -f "$log"' EXIT

# run_case <ok|refuse> <firewall|isolation|claude-auth> <description> [docker run flags...]
#
# "refuse" means the check must exit non-zero, which is what takes `devcontainer up`
# down with it.
#
# claude-auth is invoked without sudo because postStartCommand invokes it without
# sudo -- it reads one environment variable and is not in the NOPASSWD list, so
# running it through sudo here would test a path that does not exist.
run_case() {
    local expect="$1" check="$2" desc="$3" got
    shift 3

    local cmd=(sudo -E "/usr/local/bin/devcontainer-${check}")
    [ "$check" = claude-auth ] && cmd=("/usr/local/bin/devcontainer-${check}")

    if "$ENGINE" run --rm "$@" "$IMAGE" "${cmd[@]}" >"$log" 2>&1
    then got=ok; else got=refuse; fi

    if [ "$got" = "$expect" ]; then
        printf '  \033[32mok\033[0m    %s\n' "$desc"
        pass=$(( pass + 1 ))
    else
        printf '  \033[31mFAIL\033[0m  %s (expected %s, got %s)\n' "$desc" "$expect" "$got"
        sed 's/^/        | /' "$log"
        fail=$(( fail + 1 ))
    fi
}

echo
echo '== the firewall gate must fail the container, not just complain =='
run_case refuse firewall 'unset DEVCONTAINER_FIREWALL is refused'
run_case refuse firewall 'firewall=on without NET_ADMIN is refused' \
    -e DEVCONTAINER_FIREWALL=on

echo
echo '== the auth gate must force the repo to say how claude authenticates =='
run_case refuse claude-auth 'unset DEVCONTAINER_CLAUDE_AUTH is refused'
run_case refuse claude-auth 'an empty DEVCONTAINER_CLAUDE_AUTH is refused' \
    -e DEVCONTAINER_CLAUDE_AUTH=
run_case refuse claude-auth 'a value that is neither is refused' \
    -e DEVCONTAINER_CLAUDE_AUTH=oauth
run_case ok     claude-auth 'login is accepted' \
    -e DEVCONTAINER_CLAUDE_AUTH=login
run_case ok     claude-auth 'api-key is accepted' \
    -e DEVCONTAINER_CLAUDE_AUTH=api-key
# A key that reached a login-mode container is a session that silently bills the API
# rather than the subscription, but it is a warning and not a refusal: failing the
# container leaves no way in to fix it.
run_case ok     claude-auth 'login with a stray ANTHROPIC_API_KEY warns but starts' \
    -e DEVCONTAINER_CLAUDE_AUTH=login -e ANTHROPIC_API_KEY=sk-ant-whatever

echo
echo '== the isolation check must notice the things it exists for =='
run_case refuse isolation 'an unexpected writable bind mount' \
    -v "$WORKSPACE" -v "${REPO}/test:/mnt/host-escape"
run_case ok     isolation 'a declared read-only mount is accepted' \
    -e DEVCONTAINER_EXTRA_MOUNTS=/mnt/models:ro \
    -v "$WORKSPACE" -v "${REPO}/test:/mnt/models:ro"
run_case refuse isolation 'a mount declared ro but mounted rw' \
    -e DEVCONTAINER_EXTRA_MOUNTS=/mnt/models:ro \
    -v "$WORKSPACE" -v "${REPO}/test:/mnt/models"
# A forwarded agent is a signing oracle for every host that trusts the key, so its
# blast radius reaches machines the container boundary does not cover at all.
run_case refuse isolation 'a forwarded SSH agent' \
    -e SSH_AUTH_SOCK=/tmp/agent.sock -v "$WORKSPACE"
# With a runtime socket an agent can start a privileged container and write anywhere
# on the host -- a container escape, and the worst of these by some margin.
run_case refuse isolation 'a mounted container runtime socket' \
    -v "$WORKSPACE" -v /var/run/docker.sock:/var/run/docker.sock

# The other side of that check, which only became possible to get wrong once the
# image shipped podman: a socket at the same path that the container made itself
# reaches the container's own runtime, not the host's, and must not fail the
# container. Its own run, because it has to create the socket before checking.
if "$ENGINE" run --rm -v "$WORKSPACE" "$IMAGE" bash -c '
        sudo mkdir -p /run/podman
        sudo python3 -c "
import socket
s = socket.socket(socket.AF_UNIX)
s.bind(\"/run/podman/podman.sock\")"
        sudo -E /usr/local/bin/devcontainer-isolation' >"$log" 2>&1
then
    printf '  \033[32mok\033[0m    %s\n' "a runtime socket the container made itself is accepted"
    pass=$(( pass + 1 ))
else
    printf '  \033[31mFAIL\033[0m  %s\n' "a runtime socket the container made itself was refused"
    sed 's/^/        | /' "$log"
    fail=$(( fail + 1 ))
fi

echo
echo '== single-uid (container root, no sudo) isolation and gate checks =='
# In the python-single-uid template, postStartCommand invokes the checks directly as
# UID 0 without sudo (single-UID user namespaces set /proc/self/setgroups=deny).
# Verify ~ in mount-allowlist.txt expands to /root and enforcement still holds.
run_root_case() {
    local expect="$1" check="$2" desc="$3" got
    shift 3

    if "$ENGINE" run --rm --user root "$@" "$IMAGE" \
        "/usr/local/bin/devcontainer-${check}" >"$log" 2>&1
    then got=ok; else got=refuse; fi

    if [ "$got" = "$expect" ]; then
        printf '  \033[32mok\033[0m    %s\n' "$desc"
        pass=$(( pass + 1 ))
    else
        printf '  \033[31mFAIL\033[0m  %s (expected %s, got %s)\n' "$desc" "$expect" "$got"
        sed 's/^/        | /' "$log"
        fail=$(( fail + 1 ))
    fi
}

run_root_case ok     isolation 'as root without sudo: /root/.agents:ro is accepted' \
    -v "$WORKSPACE" -v "${REPO}/test:/root/.agents:ro"
run_root_case refuse isolation 'as root without sudo: /root/.agents mounted rw is refused' \
    -v "$WORKSPACE" -v "${REPO}/test:/root/.agents"
run_root_case refuse isolation 'as root without sudo: an unexpected writable bind mount is refused' \
    -v "$WORKSPACE" -v "${REPO}/test:/mnt/host-escape"
run_root_case refuse firewall  'as root without sudo: unset DEVCONTAINER_FIREWALL is refused'

echo
echo "== ${pass} passed, ${fail} failed =="
[ "$fail" -eq 0 ]
