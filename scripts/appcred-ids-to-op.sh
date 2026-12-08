#!/usr/bin/env bash
# Write the application credential IDs from tofu/0-identity into the `username`
# field of their 1Password items. The IDs are not secret; the secrets are
# already in those items. Needs APPCRED_OP_VAULT, TOFU_APPCRED_OP_ITEM and
# CCM_APPCRED_OP_ITEM (plain values in .env.op).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
for v in APPCRED_OP_VAULT TOFU_APPCRED_OP_ITEM CCM_APPCRED_OP_ITEM; do
    if [[ -z "${!v:-}" ]]; then
        echo "appcred-ids-to-op: $v is not set" >&2
        exit 1
    fi
done

ids=$(cd "$root/tofu/0-identity" && tofu output -json ids)
for pair in "tofu:$TOFU_APPCRED_OP_ITEM" "ccm:$CCM_APPCRED_OP_ITEM"; do
    purpose=${pair%%:*}
    item=${pair#*:}
    id=$(jq -r --arg p "$purpose" '.[$p]' <<<"$ids")
    if [[ -z "$id" || "$id" == null ]]; then
        echo "appcred-ids-to-op: no ID for $purpose in the tofu outputs" >&2
        exit 1
    fi
    op item edit "$item" --vault "$APPCRED_OP_VAULT" "username=$id" >/dev/null
    echo "$purpose: ID written to $item"
done
