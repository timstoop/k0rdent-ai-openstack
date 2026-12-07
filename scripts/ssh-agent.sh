# shellcheck shell=bash
# Sourced by scripts that reach the nodes over SSH (mkectl).
#
# With SSH_DEPLOY_KEY set to a private key (resolved from 1Password by op run),
# start a private ssh-agent holding only that key for one hour, and stop it
# when the calling script exits. Otherwise use the agent in SSH_AUTH_SOCK.

if [[ -n "${SSH_DEPLOY_KEY:-}" ]]; then
    eval "$(ssh-agent -s -t 3600)" >/dev/null
    trap 'ssh-agent -k >/dev/null' EXIT
    ssh-add -q - <<<"$SSH_DEPLOY_KEY"
fi

if ! ssh-add -l >/dev/null 2>&1; then
    echo "error: no key in the SSH agent; set SSH_DEPLOY_KEY or load your key (docs/secrets.md)" >&2
    exit 1
fi
