#!/usr/bin/env bash
# Run a command with the mothership's API (<api address>:6443) reachable.
#
# When the nodes sit behind a jump host (TF_VAR_ssh_bastion_address set) and
# the API does not answer directly, forward <api address>:6443 through the
# jump host for the length of the command. The forward listens on the API
# address itself, so the kubeconfig and the API certificate match unchanged.
# That address must exist on this machine first, as a loopback alias:
#   macOS:  sudo ifconfig lo0 alias <api address>/32
#   Linux:  sudo ip addr add <api address>/32 dev lo
# Only the API is forwarded: the MKE ingress (port 443) stays unreachable.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
api=$(cd "$root/tofu/1-infra" && tofu output -raw api_address)

if [[ -z "${TF_VAR_ssh_bastion_address:-}" ]] ||
    curl -sk -m 5 -o /dev/null "https://$api:6443/readyz"; then
    exec "$@"
fi

# shellcheck source=scripts/ssh-agent.sh
source "$root/scripts/ssh-agent.sh"
jump="${TF_VAR_ssh_bastion_user:?set TF_VAR_ssh_bastion_user}@$TF_VAR_ssh_bastion_address"
ctl=$(mktemp -u /tmp/api-tunnel.XXXXXX)
if ! ssh -f -N -M -S "$ctl" -o ExitOnForwardFailure=yes -o IdentityAgent="$SSH_AUTH_SOCK" \
    -L "$api:6443:$api:6443" "$jump"; then
    echo "error: cannot forward $api:6443 through $jump; is $api a loopback alias here? (see the top of $0)" >&2
    exit 1
fi
cleanup() {
    ssh -S "$ctl" -O exit "$jump" 2>/dev/null || true
    if [[ -n "${SSH_DEPLOY_KEY:-}" ]]; then ssh-agent -k >/dev/null; fi
}
trap cleanup EXIT
"$@"
