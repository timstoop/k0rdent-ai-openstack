#!/bin/bash
# Usage: child-run.sh <child cluster> <script>
# Opens a SOCKS forward through the jumphost, defines K (kubectl against the child; kubeconfig only in memory via
# process substitution) and J (ssh to the jumphost), loads the site values (site.sh), then sources <script>.
# Must run under: op run --no-masking --env-file=<repo>/.env.op -- bash child-run.sh ...
set -uo pipefail
child=$1; script=$2
lib=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$lib/../../.." && pwd)
cd "$root" || exit 1
# shellcheck source=/dev/null
source "$root/scripts/ssh-agent.sh"
# shellcheck disable=SC2154  # set by op run from .env.op
jump="$TF_VAR_ssh_bastion_user@$TF_VAR_ssh_bastion_address"
sock=$(mktemp -u /tmp/runai-case-socks.XXXXXX)
port=$((18100 + RANDOM % 800))
ssh -f -N -M -S "$sock" -o ExitOnForwardFailure=yes -o IdentityAgent="$SSH_AUTH_SOCK" -D "127.0.0.1:$port" "$jump" || { echo "SOCKS forward failed"; exit 1; }
trap 'ssh -S "$sock" -O exit "$jump" 2>/dev/null' EXIT
kc=$(scripts/api-tunnel.sh scripts/with-kubeconfig.sh kubectl -n k0rdent get secret "$child-kubeconfig" -o jsonpath='{.data.value}' | base64 -d)
test -n "$kc" || { echo "no kubeconfig for $child"; exit 1; }
K() { HTTPS_PROXY="socks5://127.0.0.1:$port" gtimeout 60 kubectl --kubeconfig <(printf '%s\n' "$kc") "$@"; }
J() { ssh -o IdentityAgent="$SSH_AUTH_SOCK" -o ConnectTimeout=15 "$jump" "$@"; }
# shellcheck source=/dev/null
source "$lib/site.sh" || exit 1
# shellcheck source=/dev/null
source "$script"
