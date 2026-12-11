#!/bin/bash
# Run:ai case 5 (workspace with Jupyter and VS Code, fractional GPU, idle GPU limit) in one op run.
# Usage: run.sh <results dir> [child cluster, default runai]
#   WS_REF=<image ref>  use a workspace image already in MSR and signed (skips section A)
#   Without WS_REF, section A builds, pushes and signs the image: the push login, the CA and the cosign key are
#   passed as 1Password references for that run only. Run image/ws-build-local.sh first.
#   OP_VAULT=<vault id>  vault of those items (default: the vault of TF_VAR_runai_admin_password in .env.op)
# Each run writes to its own directory <results dir>/run-<YYYYMMDD-HHMMSS>: the screenshots and run.log, a copy of
# stdout with tokens and passwords masked (lib/log-filter.sed). Earlier runs are never overwritten.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
results=$(mkdir -p "${1:?usage: run.sh <results dir> [child]}" && cd "$1" && pwd)
OUT_DIR=$results/run-$(date +%Y%m%d-%H%M%S)
[ -e "$OUT_DIR" ] && { echo "stop: $OUT_DIR exists"; exit 1; }
mkdir -p "$OUT_DIR"; export OUT_DIR
echo "results: $OUT_DIR"
child=${2:-runai}
if [ -z "${WS_REF:-}" ]; then
  v=${OP_VAULT:-$(grep -E '^TF_VAR_runai_admin_password=op://' "$root/.env.op" | cut -d/ -f3)}
  [ -n "$v" ] || { echo "stop: no 1Password vault (set OP_VAULT)"; exit 1; }
  export PUSH_USER="op://$v/msr-robot-runai-push/username" PUSH_PW="op://$v/msr-robot-runai-push/password"
  export MSR_CA="op://$v/k0rdent-poc-root-ca/tls.crt"
  export COSIGN_KEY="op://$v/cosign-runai-models/private key" COSIGN_PASSWORD="op://$v/cosign-runai-models/password"
  export COSIGN_PUB="op://$v/cosign-runai-models/public key"
fi
op run --no-masking --env-file="$root/.env.op" -- bash "$here/../lib/child-run.sh" "$child" "$here/body.sh" 2>&1 |
  sed -E -u -f "$here/../lib/log-filter.sed" | tee "$OUT_DIR/run.log"
