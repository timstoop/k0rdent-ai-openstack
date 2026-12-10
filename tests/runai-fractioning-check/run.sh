#!/usr/bin/env bash
# Tests for scripts/runai-fractioning-check.sh, with tofu, kubectl, helm and sleep stubbed on PATH
# (bin/). Scenario state lives in files under $S, which the stubs read. No cluster or network needed.
T=$(cd "$(dirname "$0")" && pwd)
SCRIPT=$(cd "$T/../.." && pwd)/scripts/runai-fractioning-check.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export S=$tmp/state PATH="$T/bin:$PATH"
unset TF_VAR_ssh_bastion_address
pass=0; failn=0
run() { # run <name> <expected rc> <expected text> [script args...]
  local name=$1 want=$2 text=$3; shift 3
  out=$("$SCRIPT" "$@" 2>&1); rc=$?
  if [ "$rc" = "$want" ] && printf '%s' "$out" | grep -q -- "$text"; then pass=$((pass + 1)); echo "ok   $name"
  else failn=$((failn + 1)); echo "FAIL $name (rc=$rc want $want, text '$text')"; printf '%s\n' "$out" | sed 's/^/     | /'; fi
}
expect() { # expect <name> <command...>: a check on the state a run left behind
  local name=$1; shift
  if "$@"; then pass=$((pass + 1)); echo "ok   $name"
  else failn=$((failn + 1)); echo "FAIL $name"; fi
}
rendered_ok() {
  grep -q -- '--show-only charts/kai-resource-management/charts/kai-scheduler/charts/gpu-fractioning/templates/default-cr.yaml' "$S/helm.args" &&
    grep -q -E '"?criSocketPath"?: "?/run/k0s/containerd.sock"?' "$S/helm.values" &&
    grep -q 'kind: GpuFractioningConfig' "$S/created"
}
nothing_created() { [ ! -e "$S/created" ]; }
setup() { rm -rf "$S"; mkdir -p "$S"; echo registered > "$S/tofu"; echo present > "$S/cr"; echo True > "$S/cond"; echo "4 deployed 2026-12-10T13:24:52Z" > "$S/rel"; }

setup; echo null > "$S/tofu"
run "not registered: skip" 0 "not registered"
setup; echo nooutput > "$S/tofu"
run "output not in state yet: fail with a message" 1 "no tofu output runai_fractioning"
setup
run "config present, condition True" 0 "GPU fractioning ready on 1 node"
setup; echo absent > "$S/cr"; echo missing > "$S/cond"; echo 2 > "$S/cond_after_create"
run "config absent: created, condition returns" 0 "GPU fractioning ready"
expect "render args, values and created manifest" rendered_ok
setup; echo absent > "$S/cr"
run "config absent, --check-only: fail" 1 "missing (run without --check-only" --check-only
expect "--check-only created nothing" nothing_created
setup; echo Unknown > "$S/cond"
READY_TIMEOUT=0 run "condition never True: fail loudly" 1 "not True after 0s: gpu-node-1=Unknown"
setup; echo "5 pending-upgrade 2026-12-10T14:00:10Z" > "$S/rel"; echo "5 deployed 2026-12-10T14:00:10Z" > "$S/rel_next"
run "--since: waits for the upgrade, then checks" 0 "revision 5 deployed" --since 2026-12-10T14:00:00Z
setup
SETTLE_GRACE=0 run "--since: no upgrade within grace" 0 "no runai-cluster upgrade after" --since 2026-12-10T14:00:00Z
setup; echo "5 failed 2026-12-10T14:00:10Z" > "$S/rel"
run "--since: failed release" 1 "revision 5 failed" --since 2026-12-10T14:00:00Z
setup; echo deleting > "$S/cr"
run "config stuck deleting: fail" 1 "still being deleted"
setup; echo apierror > "$S/cr"
run "API error on the config lookup: stop, no create" 1 ""
expect "API error created nothing" nothing_created
setup; echo nogpu > "$S/nodes"
run "no GPU nodes: skip" 0 "no GPU nodes"
setup; echo apierror > "$S/nodes"
run "API error on the node list: fail, not 'no GPU nodes'" 1 "cannot list the GPU nodes"
setup; echo apierror > "$S/rel"
run "API error on the release: fail" 1 "cannot read the runai-cluster Helm release" --since 2026-12-10T14:00:00Z
setup; echo apierror > "$S/cond"
run "API error on the node: fail" 1 "cannot read node gpu-node-1"
no_socks() { [ ! -e "$S/ssh" ] && [ -e "$S/probes" ]; }
socks_opened() { grep -q -- '-D 127.0.0.1:' "$S/ssh"; }
setup
TF_VAR_ssh_bastion_address=192.0.2.1 TF_VAR_ssh_bastion_user=u run "jump host set, API answers with its CA: direct" 0 "GPU fractioning ready"
expect "no SOCKS forward when the API is reachable" no_socks
setup; echo no > "$S/direct"
TF_VAR_ssh_bastion_address=192.0.2.1 TF_VAR_ssh_bastion_user=u run "jump host set, direct probe fails: via SOCKS" 0 "GPU fractioning ready"
expect "SOCKS forward opened through the jump host" socks_opened
echo "passed $pass, failed $failn"
[ "$failn" = 0 ]
