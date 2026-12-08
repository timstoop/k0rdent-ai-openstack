#!/usr/bin/env bash
# Run a command with KUBECONFIG set to the mothership's cluster-admin
# kubeconfig, and TF_VAR_kubeconfig to the same path for tofu/3-addons.
#
# With KUBECONFIG_OP_ITEM set (and KUBECONFIG_OP_VAULT), the kubeconfig is read
# from that 1Password document into a private temporary directory that is
# removed when the command ends. Without it, KUBECONFIG must point at a file.
set -euo pipefail

if [[ -n "${KUBECONFIG_OP_ITEM:-}" ]]; then
    : "${KUBECONFIG_OP_VAULT:?KUBECONFIG_OP_VAULT must name the 1Password vault of KUBECONFIG_OP_ITEM}"
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    op document get "$KUBECONFIG_OP_ITEM" --vault "$KUBECONFIG_OP_VAULT" --out-file "$tmp/kubeconfig" >/dev/null
    chmod 600 "$tmp/kubeconfig"
    export KUBECONFIG="$tmp/kubeconfig"
fi

: "${KUBECONFIG:?set KUBECONFIG, or KUBECONFIG_OP_ITEM and KUBECONFIG_OP_VAULT (docs/secrets.md)}"
export TF_VAR_kubeconfig="$KUBECONFIG"
# tofu/4-children: the kubernetes provider reads this from the environment, so
# the temporary path does not end up in a saved plan.
export KUBE_CONFIG_PATH="$KUBECONFIG"
"$@"
