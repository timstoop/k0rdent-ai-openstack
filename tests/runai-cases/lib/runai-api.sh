# shellcheck shell=bash disable=SC2154
# (TF_VAR_* come from op run, the site values from site.sh)
# Sourced helpers for the Run:ai case scripts (inside child-run.sh: K, site.sh values and TF_VAR_* from op run).
# Defines C (curl to the Run:ai control plane, pinned to the ingress IP and the site CA), A (with a fresh admin token),
# L (list items with id+name), wl_get <name> (workload json), wl_phase <name>, wl_del <name>,
# wait_phase <name> <regex> <max s>, shots, gpuview, pid_of <project>, set_quota <project id> <gpus>.
# Results (screenshots) go to OUT_DIR; scratch files to WORK.
url=$RUNAI_URL; rip=$RUNAI_IP; rhost=${url#https://}
LIB=${LIB:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}
OUT_DIR=${OUT_DIR:?set OUT_DIR, the directory for results and screenshots}
WORK=${WORK:-${TMPDIR:-/tmp}/runai-cases}; mkdir -p "$WORK"
SHOTS=${SHOTS:-${SHOTS_PYTHON:-python3} $LIB/shots.py}
cafile=$(mktemp); printf '%s\n' "$TF_VAR_root_ca_cert" > "$cafile"   # public CA cert only
type C >/dev/null 2>&1 || C() { curl -sS --max-time "${CT:-30}" --resolve "$rhost:443:$rip" --cacert "$cafile" "$@"; }
tok() { jq -n --arg u "$RUNAI_ADMIN_USER" --arg p "$TF_VAR_runai_admin_password" '{grantType: "password", username: $u, password: $p}' |
  C -H 'Content-Type: application/json' -d @- "$url/api/v1/token" | jq -r .accessToken; }
A() { C -H "Authorization: Bearer $(tok)" "$@"; }
L() { jq -c '[.. | objects | select(has("name") and has("id"))] | unique_by(.id) | .[]'; }
wl_get() { A "$url/api/v1/workloads?filterBy=name==$1" | jq -c --arg n "$1" '[.workloads[]? | select(.name == $n)][0] // {}'; }
wl_phase() { wl_get "$1" | jq -r '.phase // "absent"'; }
wl_del() { # wl_del <name>: delete by id through the type-specific endpoint
  local w id t; w=$(wl_get "$1"); id=$(printf '%s' "$w" | jq -r '.id // empty'); t=$(printf '%s' "$w" | jq -r '.type // "training"' | tr '[:upper:]' '[:lower:]')
  [ -z "$id" ] && { echo "   delete $1: absent"; return; }
  echo "   delete $1 ($t): $(A -X DELETE -o /dev/null -w '%{http_code}' "$url/api/v1/workloads/${t}s/$id")"
}
wait_phase() { # wait_phase <name> <regex> <max seconds>: prints phase changes, returns seconds waited in WAITED
  local start last="" p; start=$(date +%s); WAITED=0
  while :; do
    p=$(wl_phase "$1"); [ "$p" != "$last" ] && { echo "   $(date +%T) $1: $p"; last=$p; }
    WAITED=$(( $(date +%s) - start ))
    printf '%s' "$p" | grep -q -E "^($2)$" && return 0
    [ "$WAITED" -ge "$3" ] && { echo "   timeout after $WAITED s waiting for $1 =~ $2"; return 1; }
    sleep 5
  done
}
shots() { # shots <subdir> <name=path or name=https://<tool host>/path>...
  # Pins the SPKI of the Run:ai host and of every tool host named in a full URL, each verified against the site CA.
  local spki s h a
  spki=$(bash "$LIB/spki.sh" "$rhost" "$rip" 443 "$cafile") || { echo "shots: spki verify failed, no screenshots"; return; }
  for a in "${@:2}"; do
    case "${a#*=}" in https://*) h=${a#*=https://}; h=${h%%/*} ;; *) continue ;; esac
    s=$(bash "$LIB/spki.sh" "$h" "$rip" 443 "$cafile") || { echo "shots: spki verify failed for $h, no screenshots"; return; }
    case ",$spki," in *",$s,"*) ;; *) spki="$spki,$s" ;; esac
  done
  SHOTS_USER=$RUNAI_ADMIN_USER SHOTS_PASSWORD=$TF_VAR_runai_admin_password $SHOTS "$url/" "$rip" "$spki" "$OUT_DIR/$1" "${@:2}" 2>&1 | grep '^shots:'
}
gpuview() {
  local dp; dp=$(K -n gpu-operator get pods -l app=nvidia-driver-daemonset -o name 2>&1 | head -1)
  echo "   node GPU (total, used, util): $(K -n gpu-operator exec "${dp#pod/}" -- nvidia-smi --query-gpu=memory.total,memory.used,utilization.gpu --format=csv,noheader 2>&1)"
}
cid=$(A "$url/api/v1/clusters" | jq -r '.[] | select(.name == "runai") | .uuid')
np=$(A "$url/api/v1/node-pools?clusterId=$cid" | L | jq -r 'select(.name == "default") | .id' | head -1)
pid_of() { A "$url/api/v1/org-unit/projects?filterBy=name==$1" | L | jq -r --arg p "$1" 'select(.name == $p) | .id' | head -1; }
set_quota() { # set_quota <project id> <deserved gpus>: prints the HTTP code, and the response body when not 2xx
  local out code
  out=$(jq -n --arg np "$np" --argjson d "$2" '[{nodePool: {id: $np}, gpu: {deserved: $d}}]' |
    A -X PUT -H 'Content-Type: application/json' -d @- -w '\n%{http_code}' "$url/api/v1/org-unit/projects/$1/resources")
  code=$(printf '%s' "$out" | tail -n 1)
  echo "   quota project $1 -> $2: $code"
  case "$code" in 2*) return 0 ;; esac
  printf '%s' "$out" | sed '$d' | head -c 600 | sed 's/^/     body: /'; echo; return 1
}
