#!/usr/bin/env bash
# Check tools, settings and the OpenStack login before a deploy, so a long run
# does not stop halfway on a missing tool or an expired credential.
set -uo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
min_mkectl=v4.2.2
fail=0

ok() { printf 'ok    %s\n' "$1"; }
bad() { printf 'FAIL  %s\n' "$1"; fail=1; }

for tool in tofu mkectl kubectl helm envsubst ssh-add curl jq; do
    if command -v "$tool" >/dev/null 2>&1; then ok "$tool found"; else bad "$tool not found"; fi
done

if command -v mkectl >/dev/null 2>&1; then
    have=$(mkectl version 2>/dev/null | awk '/Version:/ {print $2}')
    lowest=$(printf '%s\n%s\n' "$min_mkectl" "$have" | sort -V | head -1)
    if [[ "$lowest" == "$min_mkectl" ]]; then ok "mkectl $have (>= $min_mkectl)"; else bad "mkectl $have is older than $min_mkectl"; fi
fi

required=(
    OS_AUTH_URL OS_REGION_NAME OS_APPLICATION_CREDENTIAL_ID OS_APPLICATION_CREDENTIAL_SECRET
    CCM_APP_CREDENTIAL_ID CCM_APP_CREDENTIAL_SECRET MKE_ADMIN_PASSWORD
    TF_VAR_name_prefix TF_VAR_network_name TF_VAR_subnet_name TF_VAR_image_id
    TF_VAR_controller_flavor TF_VAR_worker_flavor TF_VAR_ssh_public_key
)
for name in "${required[@]}"; do
    if [[ -n "${!name:-}" ]]; then ok "$name set"; else bad "$name not set"; fi
done

if [[ -n "${KUBECONFIG_OP_ITEM:-}" || -n "${KUBECONFIG:-}" ]]; then
    ok "kubeconfig source set"
else
    bad "neither KUBECONFIG_OP_ITEM nor KUBECONFIG set"
fi

# shellcheck source=scripts/ssh-agent.sh
if (source "$root/scripts/ssh-agent.sh"); then ok "SSH key available"; else bad "no SSH key"; fi

# Both application credentials must log in. The secret goes to curl on stdin,
# never on the command line.
auth_url=${OS_AUTH_URL%/}
[[ "$auth_url" == */v3 ]] || auth_url="$auth_url/v3"
login() {
    printf '{"auth":{"identity":{"methods":["application_credential"],"application_credential":{"id":"%s","secret":"%s"}}}}' "$1" "$2" |
        curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' --data @- "$auth_url/auth/tokens"
}
if [[ -n "${OS_APPLICATION_CREDENTIAL_ID:-}" && -n "${OS_APPLICATION_CREDENTIAL_SECRET:-}" ]]; then
    code=$(login "$OS_APPLICATION_CREDENTIAL_ID" "$OS_APPLICATION_CREDENTIAL_SECRET")
    if [[ "$code" == 201 ]]; then ok "OpenStack login (tofu credential)"; else bad "OpenStack login (tofu credential): HTTP $code"; fi
fi
if [[ -n "${CCM_APP_CREDENTIAL_ID:-}" && -n "${CCM_APP_CREDENTIAL_SECRET:-}" ]]; then
    code=$(login "$CCM_APP_CREDENTIAL_ID" "$CCM_APP_CREDENTIAL_SECRET")
    if [[ "$code" == 201 ]]; then ok "OpenStack login (CCM credential)"; else bad "OpenStack login (CCM credential): HTTP $code"; fi
fi

exit "$fail"
