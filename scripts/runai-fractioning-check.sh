#!/usr/bin/env bash
# Check, after a services apply, that Run:ai's GPU fractioning still works on the hosted child:
# the GpuFractioningConfig "default" exists and every GPU node reports gpu-fractioning.nvidia.com/Ready=True.
#
# The runai-cluster chart creates that GpuFractioningConfig as a post-install/post-upgrade hook with
# Helm's default delete policy (before-hook-creation): each upgrade deletes the old one and creates it
# again. When the new one does not appear, the operator has already removed the node condition, and the
# scheduler stops placing GPU fractions ("node is not ready for fractional GPU scheduling").
# When the config is missing, this script creates it from the same chart template, rendered with the
# gpu-fractioning values from `tofu output runai_fractioning` (no secrets), and fails when the node
# condition does not come back.
#
# Usage (needs the mothership kubeconfig, see Taskfile TO_CLUSTER):
#   runai-fractioning-check.sh [--since <UTC time, 2006-01-02T15:04:05Z>] [--check-only]
#     --since       wait first for a runai-cluster Helm upgrade started after this time to finish
#                   (the apply only updates the mothership; k0rdent upgrades the child shortly after)
#     --check-only  report a missing config instead of creating it
# Timeouts (seconds): SETTLE_GRACE (240) for an upgrade to start, SETTLE_TIMEOUT (1200) for it to
# finish, READY_TIMEOUT (300) for the node condition.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
since="" create=1
while [[ $# -gt 0 ]]; do
    case $1 in
        --since) since=$2; shift 2 ;;
        --check-only) create=""; shift ;;
        *) echo "usage: $0 [--since <UTC time>] [--check-only]" >&2; exit 2 ;;
    esac
done
grace=${SETTLE_GRACE:-240} settle=${SETTLE_TIMEOUT:-1200} ready_timeout=${READY_TIMEOUT:-300}
cr=gpufractioningconfigs.gpu-fractioning.kai.scheduler
template=charts/kai-resource-management/charts/kai-scheduler/charts/gpu-fractioning/templates/default-cr.yaml
fail() { echo "ERROR: $*" >&2; exit 1; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

cfg=$(tofu -chdir="$root/tofu/5-services" output -json runai_fractioning 2>&1) ||
    fail "no tofu output runai_fractioning in tofu/5-services (it appears with the first apply that has it): ${cfg:0:300}"
if [[ $cfg == null ]]; then
    echo "runai-cluster is not registered (runai_cluster_uid empty): nothing to check"
    exit 0
fi
field() { jq -r --arg k "$1" '.[$k]' <<<"$cfg"; }
cluster=$(field cluster_name)

# Child kubeconfig, kept in memory only.
kc=$(kubectl -n "$(field namespace)" get secret "$cluster-kubeconfig" -o jsonpath='{.data.value}' | base64 -d)
[[ -n $kc ]] || fail "no kubeconfig secret $cluster-kubeconfig on the mothership"

# Through the jump host (SOCKS) when the child API does not answer directly. The probe is kubectl itself, which
# checks the cluster CA: a VPN or TLS-inspecting middlebox can answer on any address, so "something answered"
# is not enough.
proxy=""
if [[ -n ${TF_VAR_ssh_bastion_address:-} ]] &&
    ! kubectl --kubeconfig <(printf '%s\n' "$kc") --request-timeout=5s get --raw /readyz >/dev/null 2>&1; then
    # shellcheck source=scripts/ssh-agent.sh
    source "$root/scripts/ssh-agent.sh"
    jump="${TF_VAR_ssh_bastion_user:?set TF_VAR_ssh_bastion_user}@$TF_VAR_ssh_bastion_address"
    ctl=$(mktemp -u /tmp/fractioning-check.XXXXXX)
    port=$((20000 + RANDOM % 10000))
    ssh -f -N -M -S "$ctl" -o ExitOnForwardFailure=yes -o IdentityAgent="$SSH_AUTH_SOCK" \
        -D "127.0.0.1:$port" "$jump" || fail "cannot open a SOCKS forward through $jump"
    # One trap for both: this replaces ssh-agent.sh's trap, which stops the private agent it may have started.
    trap 'ssh -S "$ctl" -O exit "$jump" 2>/dev/null || true
          if [[ -n ${SSH_DEPLOY_KEY:-} ]]; then ssh-agent -k >/dev/null 2>&1 || true; fi' EXIT
    proxy="socks5://127.0.0.1:$port"
fi
CK() { HTTPS_PROXY=$proxy kubectl --kubeconfig <(printf '%s\n' "$kc") --request-timeout=30s "$@"; }

# 1. Let a runai-cluster upgrade started by the apply finish first.
latest() {
    CK -n runai get secrets -l owner=helm,name=runai-cluster -o json |
        jq -r '[.items[] | {rev: (.metadata.labels.version | tonumber), status: .metadata.labels.status,
                created: .metadata.creationTimestamp}] | max_by(.rev) // {} | "\(.rev) \(.status) \(.created)"'
}
if [[ -n $since ]]; then
    start=$(date +%s) last=""
    while :; do
        rel=$(latest) || fail "cannot read the runai-cluster Helm release from the child API"
        read -r rev status created <<<"$rel"
        [[ "$rev $status" != "$last" ]] && echo "$(now) runai-cluster release: revision $rev $status (created $created)"
        last="$rev $status"
        waited=$(($(date +%s) - start))
        case $status in
            deployed)
                [[ $created > $since || $created == "$since" ]] && break
                ((waited >= grace)) && { echo "no runai-cluster upgrade after $since within ${grace}s"; break; } ;;
            failed) fail "runai-cluster release revision $rev failed" ;;
        esac
        ((waited >= settle)) && fail "runai-cluster release still $status after ${settle}s"
        sleep 10
    done
fi

# 2. GPU nodes (the config's own nodeSelector).
list=$(CK get nodes -l nvidia.com/gpu.present=true -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}') ||
    fail "cannot list the GPU nodes on the child API"
mapfile -t nodes < <(grep . <<<"$list" || true)
if [[ ${#nodes[@]} -eq 0 ]]; then
    echo "no GPU nodes (label nvidia.com/gpu.present=true): nothing to check"
    exit 0
fi

# 3. The GpuFractioningConfig.
# absent only on NotFound; any other API error stops the script instead of looking like "absent"
# (set -e does not reach into $(...), hence the explicit returns).
state() {
    local o
    o=$(CK get "$cr" default --ignore-not-found -o json) || return 1
    [[ -z $o ]] && { echo absent; return 0; }
    jq -r 'if .metadata.deletionTimestamp then "deleting" else "present" end' <<<"$o"
}
s=$(state) || fail "cannot read GpuFractioningConfig default from the child API"
for _ in $(seq 1 12); do
    [[ $s == deleting ]] || break
    sleep 10
    s=$(state) || fail "cannot read GpuFractioningConfig default from the child API"
done
echo "GpuFractioningConfig default: $s"
case $s in
    present) ;;
    deleting) fail "GpuFractioningConfig default still being deleted after 120s" ;;
    absent)
        [[ -n $create ]] || fail "GpuFractioningConfig default is missing (run without --check-only to recreate it)"
        manifest=$(helm template runai-cluster "$(field chart)" --repo "$(field repository)" --version "$(field version)" \
            --namespace runai -f <(field values) --show-only "$template")
        grep -q '^kind: GpuFractioningConfig$' <<<"$manifest" || fail "rendering $template gave no GpuFractioningConfig"
        CK create -f - <<<"$manifest"
        echo "$(now) created GpuFractioningConfig default from $(field chart) $(field version)" ;;
esac

# 4. Every GPU node reports the fractioning condition.
start=$(date +%s)
while :; do
    bad=()
    for n in "${nodes[@]}"; do
        c=$(CK get node "$n" -o json | jq -r '[.status.conditions[] | select(.type == "gpu-fractioning.nvidia.com/Ready") | .status][0] // "missing"') ||
            fail "cannot read node $n from the child API"
        [[ $c == True ]] || bad+=("$n=$c")
    done
    [[ ${#bad[@]} -eq 0 ]] && break
    (($(date +%s) - start >= ready_timeout)) && fail "gpu-fractioning.nvidia.com/Ready not True after ${ready_timeout}s: ${bad[*]}. GPU fractions cannot be scheduled; see the runai-cluster-gpu-fractioning operator log in namespace runai."
    sleep 10
done
echo "$(now) GPU fractioning ready on ${#nodes[@]} node(s): ${nodes[*]}"
