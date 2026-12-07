#!/usr/bin/env bash
# Phase 2: install or update MKE 4, which includes k0rdent Enterprise, with
# mkectl on the nodes from tofu/1-infra.
#
# The admin password comes from MKE_ADMIN_PASSWORD. On a first install mkectl
# writes the cluster-admin kubeconfig to ~/.mke/mke.kubeconf; with
# KUBECONFIG_OP_ITEM set it is stored in 1Password and the local file removed.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
: "${MKE_ADMIN_PASSWORD:?set MKE_ADMIN_PASSWORD (docs/secrets.md)}"

# shellcheck source=scripts/ssh-agent.sh
source "$root/scripts/ssh-agent.sh"

# The rendered config holds no secrets; it stays next to the Taskfile
# (gitignored) for reference.
(cd "$root/tofu/1-infra" && tofu output -raw mke4_yaml) >"$root/mke4.yaml"

local_kubeconfig="$HOME/.mke/mke.kubeconf"
existing=false
if [[ -n "${KUBECONFIG_OP_ITEM:-}" ]] &&
    op document get "$KUBECONFIG_OP_ITEM" --vault "$KUBECONFIG_OP_VAULT" >/dev/null 2>&1; then
    existing=true
fi

if [[ "$existing" == true ]]; then
    # An update of a running cluster: mkectl needs its kubeconfig.
    "$root/scripts/with-kubeconfig.sh" bash -c \
        'mkectl apply -f "$1" --admin-password "$MKE_ADMIN_PASSWORD" --kubeconfig "$KUBECONFIG"' \
        _ "$root/mke4.yaml"
else
    mkectl apply -f "$root/mke4.yaml" --admin-password "$MKE_ADMIN_PASSWORD"
fi

if [[ -n "${KUBECONFIG_OP_ITEM:-}" && -f "$local_kubeconfig" ]]; then
    if [[ "$existing" == true ]]; then
        op document edit "$KUBECONFIG_OP_ITEM" "$local_kubeconfig" --vault "$KUBECONFIG_OP_VAULT" >/dev/null
    else
        op document create "$local_kubeconfig" --title "$KUBECONFIG_OP_ITEM" --vault "$KUBECONFIG_OP_VAULT" >/dev/null
    fi
    rm -f "$local_kubeconfig"
    echo "Stored the cluster-admin kubeconfig in 1Password ($KUBECONFIG_OP_ITEM) and removed $local_kubeconfig."
elif [[ -f "$local_kubeconfig" ]]; then
    echo "The cluster-admin kubeconfig is in $local_kubeconfig. Move it to your secret store (docs/secrets.md)."
fi
