#!/bin/bash
# Register the hosted child as a cluster on the Run:ai control plane (same-cluster install) and print
# the cluster uid and a bootstrap token (valid 2 h) as TF_VAR_* exports for tofu/5-services.
#
# Run inside op run with the repo's .env.op (needs TF_VAR_runai_admin_password and TF_VAR_root_ca_cert):
#   eval "$(op run --no-masking --env-file=.env.op -- scripts/runai-register.sh)"
# The token is only printed to stdout for that eval; it is never written to disk.
# Idempotent: an existing cluster with the same name is reused. Same calls as NVIDIA's runai-installer.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
name=${RUNAI_CLUSTER_NAME:-runai}
version=${RUNAI_VERSION:-3.0.28}
url=$(tofu -chdir="$root/tofu/5-services" output -raw runai_url)
ip=$(tofu -chdir="$root/tofu/5-services" output -raw runai_ingress_ip)
host=${url#https://}
user=$(sed -n 's/^ *default *= *"\(.*\)"/\1/p' <(grep -A3 'variable "runai_admin_user"' "$root/tofu/5-services/variables.tf") | head -1)
user=${TF_VAR_runai_admin_user:-$user}

C() { curl -sS --fail-with-body --max-time 30 --resolve "$host:443:$ip" --cacert <(printf '%s\n' "$TF_VAR_root_ca_cert") "$@"; }

tok=$(jq -n --arg u "$user" --arg p "$TF_VAR_runai_admin_password" '{grantType: "password", username: $u, password: $p}' |
  C -H 'Content-Type: application/json' -d @- "$url/api/v1/token" | jq -r .accessToken)
A() { C -H "Authorization: Bearer $tok" "$@"; }

uid=$(A "$url/api/v1/clusters" | jq -r --arg n "$name" '.[] | select(.name == $n) | .uuid' | head -1)
if [ -z "$uid" ]; then
  uid=$(jq -n --arg n "$name" --arg d "$url" '{name: $n, domain: $d}' |
    A -H 'Content-Type: application/json' -d @- "$url/api/v1/clusters" | jq -r .uuid)
  echo "registered cluster $name: $uid" >&2
else
  echo "cluster $name exists: $uid" >&2
fi
info=$(A "$url/api/v1/clusters/$uid/cluster-install-info?version=$version&remoteClusterUrl=$url")
echo "installationStr (for comparison): $(printf '%s' "$info" | jq -r .installationStr | sed -E 's/(bootstrapToken=)[^ ]+/\1<redacted>/')" >&2
printf 'export TF_VAR_runai_cluster_uid=%q\n' "$uid"
printf 'export TF_VAR_runai_bootstrap_token=%q\n' "$(printf '%s' "$info" | jq -r .bootstrapToken)"
