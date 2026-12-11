# shellcheck shell=bash disable=SC2034,SC2154
# (root comes from child-run.sh; the values are read by the scripts that source this file)
# Sourced by child-run.sh: the site values the case scripts need, from the phase 5 tofu outputs (one `tofu output`
# call, no secrets). Each value can be set in the environment instead (for example before the first apply that has
# the output). Stops when one is unknown.
#   RUNAI_URL         Run:ai control plane URL        (output runai_url)
#   RUNAI_IP          Run:ai ingress IP                (output runai_ingress_ip)
#   RUNAI_ADMIN_USER  Run:ai admin login               (output runai_admin_user)
#   MSR_FQDN          MSR registry host name           (output msr_fqdn)
outs=$(tofu -chdir="$root/tofu/5-services" output -json 2>/dev/null) || outs='{}'
o() { printf '%s' "$outs" | jq -r --arg k "$1" '.[$k].value // empty' 2>/dev/null; }
RUNAI_URL=${RUNAI_URL:-$(o runai_url)}
RUNAI_IP=${RUNAI_IP:-$(o runai_ingress_ip)}
RUNAI_ADMIN_USER=${RUNAI_ADMIN_USER:-$(o runai_admin_user)}
MSR_FQDN=${MSR_FQDN:-$(o msr_fqdn)}
unset outs
for v in RUNAI_URL RUNAI_IP RUNAI_ADMIN_USER MSR_FQDN; do
  [ -n "${!v}" ] || { echo "stop: $v unknown (no tofu output in tofu/5-services; set $v in the environment)"; return 1; }
done
