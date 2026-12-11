# shellcheck shell=bash disable=SC2154
# (lib, port and kc come from child-run.sh, url, cid, np and cafile from lib/runai-api.sh, the rest from op run)
# Sourced by child-run.sh: Run:ai case 5 (workspace with Jupyter + VS Code, GPU script, idle GPU limit), one op run.
# A. Workspace image: base mirrored into MSR in-cluster, code-server layer (built locally by image/ws-build-local.sh)
#    appended from the workstation; fallback a full push from the workstation. Signed from the workstation. Skipped when WS_REF is set.
# B. Project team-ws: quota 0.5, idle GPU limit IDLE s for non-preemptible and preemptible interactive workloads (set
#    before submit; runtime-rules treats API-submitted workspaces as preemptible); DONOR_PROJECT quota 0.5.
# C. Workspace ws1 (0.5 GPU, host-based tool URLs): pass 1 learns the URLs, pass 2 starts Jupyter and code-server.
# D. A GPU script in the workspace, then idle until Run:ai stops the workspace; GPU view; screenshots of the tools.
# E. Run:ai CLI (linux binary inside the workspace): best effort, recorded as found.
# Extra env from the op run: PUSH_USER PUSH_PW MSR_CA COSIGN_KEY COSIGN_PASSWORD COSIGN_PUB.
# shellcheck source=/dev/null
source "$lib/runai-api.sh"
# ws_cmd: the workspace start command (Jupyter and code-server, each on its own host-based tool URL)
# shellcheck source=/dev/null
CASE5=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$CASE5/ws-cmd.sh"
COSIGN=${COSIGN:-cosign}
WSPUSH=${WSPUSH:-$WORK/bin/wspush}
WS_BUILD=${WS_BUILD:-$WORK/ws-build}; WS_TAR=${WS_TAR:-$WS_BUILD/image.tar}
WS_LAYER=${WS_LAYER:-$WS_BUILD/layer.tar}
WS_MIRROR_JOB=${WS_MIRROR_JOB:-$CASE5/image/mirror-job.yaml}
BUILD_NS=${BUILD_NS:-runai-case-build}
DONOR_PROJECT=${DONOR_PROJECT:-gemma}   # existing project that gives up 0.5 GPU quota and whose egress policy is copied
IDLE=${IDLE:-300}
msr=$MSR_FQDN
echo "######## case 5 $(date +%T)"

echo "== A. workspace image"
if [ -z "${WS_REF:-}" ]; then
  # ws-build-local.sh made the code-server layer and the full image tarball on the workstation (no secrets). First choice: mirror
  # the base into MSR from inside the cluster (like the vLLM mirror) and append only the layer from the workstation. Fallback:
  # push the whole tarball through the tunnel.
  [ -s "$WS_LAYER" ] && [ -s "$WS_TAR" ] || { echo "stop: no local layer/tarball (run ws-build-local.sh first)"; rm -f "$cafile"; return 1; }
  repo=$msr/runai/workspace-jupyter-code-server; target=$repo:pytorch-2.11.0-cs-4.150.0
  K create ns "$BUILD_NS" 2>&1
  K -n "$BUILD_NS" create configmap msr-ca --from-file=ca.crt=<(printf '%s\n' "$MSR_CA") 2>&1
  K -n "$BUILD_NS" create secret generic msr-push --from-file=config.json=<(jq -n --arg h "$msr" --arg a "$(printf '%s:%s' "$PUSH_USER" "$PUSH_PW" | base64)" '{auths: {($h): {auth: $a}}}') 2>&1 | sed 's/created/created (robot login)/'
  sed -e "s#@BUILD_NS@#$BUILD_NS#" -e "s#@MSR@#$msr#" "$WS_MIRROR_JOB" | K apply -f - 2>&1
  n=0; st=""
  while [ "$n" -lt 80 ]; do
    n=$((n + 1)); sleep 30
    st=$(K -n "$BUILD_NS" get job mirror-ws-base -o jsonpath='{.status.succeeded}/{.status.failed}' 2>&1)
    [ "$st" = "1/" ] && break; case "$st" in */1|*/2) break ;; esac
  done
  mres=$(K -n "$BUILD_NS" logs job/mirror-ws-base --tail=5 2>&1 | grep -v -i -E 'password|secret|bearer|auth')
  echo "   base mirror job $st after $n polls ($(date +%T))"; printf '%s\n' "$mres" | tail -n 3 | sed 's/^/     mirror| /'
  K delete ns "$BUILD_NS" --wait=false 2>&1
  bdig=$(printf '%s\n' "$mres" | grep -o 'RESULT digest=sha256:[0-9a-f]*' | cut -d= -f2)
  if [ -n "$bdig" ]; then
    echo "   appending the code-server layer ($(du -h "$WS_LAYER" | cut -f1) uncompressed) to $repo@$bdig ($(date +%T))"
    res=$(HTTPS_PROXY=socks5://127.0.0.1:$port "$WSPUSH" append "$repo@$bdig" "$WS_LAYER" "$target" 2>&1 | grep -v -i -E 'password|secret|bearer|auth')
  else
    echo "   base mirror failed, pushing the whole image $(du -h "$WS_TAR" | cut -f1) from the workstation ($(date +%T))"
    res=$(HTTPS_PROXY=socks5://127.0.0.1:$port "$WSPUSH" push "$WS_TAR" "$target" 2>&1 | grep -v -i -E 'password|secret|bearer|auth')
  fi
  printf '%s\n' "$res" | tail -n 3 | sed 's/^/     push| /'
  WS_REF=$(printf '%s\n' "$res" | grep -o 'RESULT ref=[^ ]*' | cut -d= -f2)
  [ -z "$WS_REF" ] && { echo "stop: no workspace image"; rm -f "$cafile"; return 1; }
  ca=$(mktemp); printf '%s\n' "$MSR_CA" > "$ca"   # public CA cert only
  reg=(--registry-username "$PUSH_USER" --registry-password "$PUSH_PW" --registry-cacert "$ca")
  HTTPS_PROXY=socks5://127.0.0.1:$port "$COSIGN" sign --yes --key env://COSIGN_KEY --tlog-upload=false "${reg[@]}" "$WS_REF" 2>&1 | grep -v -i -E 'password|secret' | tail -n 1
  if COSIGN_PUB_KEY=$COSIGN_PUB HTTPS_PROXY=socks5://127.0.0.1:$port "$COSIGN" verify --key env://COSIGN_PUB_KEY --insecure-ignore-tlog=true "${reg[@]}" "$WS_REF" >/dev/null 2>&1; then
    echo "RESULT workspace image $WS_REF signed, verify ok"
  else echo "RESULT workspace image $WS_REF verify FAILED"; fi
  rm -f "$ca"
fi
echo "   image: $WS_REF"

echo "== B. project team-ws with idle GPU limit $IDLE s"
donor=$(pid_of "$DONOR_PROJECT"); set_quota "$donor" 0.5
if [ -z "$(pid_of team-ws)" ]; then
  jq -n --arg c "$cid" --arg np "$np" '{name: "team-ws", clusterId: $c, resources: [{nodePool: {id: $np}, gpu: {deserved: 0.5}}]}' |
    A -H 'Content-Type: application/json' -d @- "$url/api/v1/org-unit/projects" | jq -r '"   created project \(.name) id=\(.id)"'
fi
pw=$(pid_of team-ws)
out=$(jq -n --arg np "$np" --argjson i "$IDLE" '{resources: [{nodePool: {id: $np}, gpu: {deserved: 0.5}}], schedulingRules: {interactiveJobMaxIdleDurationSeconds: $i, interactiveJobPreemptIdleDurationSeconds: $i}}' |
  A -X PUT -H 'Content-Type: application/json' -d @- -w '\n%{http_code}' "$url/api/v1/org-unit/projects/$pw")
code=$(printf '%s' "$out" | tail -n 1)
echo "   project team-ws rules PUT: $code"
printf '%s' "$out" | sed '$d' | head -c 600 | sed 's/^/     body: /'; echo
case "$code" in 2*) ;; *) echo "stop: project idle rules not set"; rm -f "$cafile"; return 1 ;; esac
echo "   project team-ws rules now: $(A "$url/api/v1/org-unit/projects/$pw" | jq -c '{schedulingRules, effective: .effective.schedulingRules}')"
# runtime-rules (the cluster component that stops idle workloads) logs the values it took over
sleep 20
K -n runai logs deploy/runtime-rules --since=3m 2>&1 | grep -E 'team-ws' | tail -n 2 | cut -c1-400 | sed 's/^/     runtime-rules| /'
n=0; while [ "$n" -lt 30 ]; do n=$((n + 1)); K get ns runai-team-ws -o name >/dev/null 2>&1 && break; sleep 5; done
K -n "runai-$DONOR_PROJECT" get networkpolicy egress-dns-and-msr -o json 2>&1 | jq '{apiVersion, kind, metadata: {name: .metadata.name, namespace: "runai-team-ws"}, spec}' | K apply -f - 2>&1
shots 0-project 'projects=nav:Organization>Projects'

wsbody() { # wsbody <command string>
  jq -n --arg p "$pw" --arg c "$cid" --arg i "$WS_REF" --arg cmd "$1" '{
    name: "ws1", projectId: $p, clusterId: $c,
    spec: {image: $i, imagePullPolicy: "IfNotPresent", command: "bash", args: ("-c \"" + $cmd + "\""),
      compute: {gpuDevicesRequest: 1, gpuRequestType: "portion", gpuPortionRequest: 0.5, cpuCoreRequest: 2, cpuMemoryRequest: "8G"},
      exposedUrls: [{container: 8888, toolType: "jupyter-notebook", toolName: "Jupyter", authorizationType: "authenticatedUsers"},
                    {container: 8080, toolType: "visual-studio-code", toolName: "VS Code", authorizationType: "authenticatedUsers"}]}}' > "$WORK/workspace-req-ws1.json"
  A -H 'Content-Type: application/json' -d @"$WORK/workspace-req-ws1.json" "$url/api/v1/workloads/workspaces" | jq -r '"   submit ws1: \(.name // "?") \(.phase // "") \(.message // "")"' | head -c 400; echo
}
wsurls() { wl_get ws1 | jq -r '(.urls // [])[]?, (.connections // [])[]?.url? // empty' 2>/dev/null; A "$url/api/v1/workloads/workspaces/$(wl_get ws1 | jq -r .id)" | jq -r '[.. | strings | select(test("^https?://"))] | unique[]'; }
# wsconns: the objects that carry a tool URL, reduced to tool and URL fields, one "kind<TAB>url" per line
# (kind = jupyter / code / ?), from the workload list entry and the workspace object.
wsconns() {
  { wl_get ws1; A "$url/api/v1/workloads/workspaces/$(wl_get ws1 | jq -r .id)"; } |
    jq -c '.. | objects | select([.[]? | strings | select(test("^https?://"))] | length > 0)
      | with_entries(select(.key | test("tool|name|container|port|url|Url|type"; "i")))' 2>/dev/null | sort -u
}
wssubmit() { # wssubmit <command string>: submit ws1, retrying while the control plane still reports the old ws1 (409)
  local n=0 out
  while [ "$n" -lt 40 ]; do n=$((n + 1))
    out=$(wsbody "$1"); printf '%s' "$out" | grep -q 'already exists' || { echo "$out"; return 0; }
    [ "$n" = 1 ] && echo "   submit ws1: 409 name still taken, retrying every 15 s"
    sleep 15
  done
  echo "   submit ws1: still 409 after $n tries"; return 1
}

echo "== C. workspace pass 1 (learn the tool URLs)"
wsbody "sleep infinity"
wait_phase ws1 Running 1200
urls=$(wsurls | sort -u); printf '%s\n' "$urls" | sed 's/^/   url: /'
conns=$(wsconns); printf '%s\n' "$conns" | cut -c1-300 | sed 's/^/   conn: /'
# map the full URLs by tool type in the connection objects; fallback: exposedUrls order (Jupyter first = base URL,
# VS Code = url-1). The tool paths follow from the URLs: empty with host-based tool URLs (one host per tool).
upath() { sed -E 's#^https?://[^/]+##'; }
ju=$(printf '%s\n' "$conns" | grep -i -m1 'jupyter' | grep -o -E 'https?://[^"]+' | head -1)
cu=$(printf '%s\n' "$conns" | grep -i -m1 -E 'visual-studio-code|vs ?code|code-server' | grep -o -E 'https?://[^"]+' | head -1)
how="tool type"
if [ -z "$ju" ] || [ -z "$cu" ] || [ "$ju" = "$cu" ]; then
  how="exposedUrls order (INFERRED)"
  ju=$(printf '%s\n' "$urls" | grep -v -E '(/url-[0-9]+/?$|-url-[0-9]+\.)' | head -1); cu=$(printf '%s\n' "$urls" | grep -m1 -E '(/url-1/?$|-url-1\.)')
fi
jp=$(printf '%s' "$ju" | upath); cp=$(printf '%s' "$cu" | upath)
echo "   jupyter path='$jp' code-server path='$cp' (mapped by $how)"
wl_del ws1; wait_phase ws1 absent 300
echo "== C. workspace pass 2 (tools started)"
cmd=$(ws_cmd "$jp" "$cp") || { echo "stop: no workspace command"; rm -f "$cafile"; return 1; }
wssubmit "$cmd"
if ! wait_phase ws1 Running 900; then
  echo "stop: ws1 pass 2 not Running; scheduling events:"
  K -n runai-team-ws get events --sort-by=.lastTimestamp -o json 2>&1 | jq -r '.items[] | select(.involvedObject.name | test("ws1")) | "\(.lastTimestamp // .eventTime) \(.reason) x\(.count // 1): \(.message)"' | tail -n 15 | cut -c1-300 | sed 's/^/   /'
  wl_del ws1; return 1
fi
sleep 30
pod=$(K -n runai-team-ws get pods -o name 2>&1 | grep '/ws1-' | head -1); echo "   pod: $pod"
K -n runai-team-ws get "$pod" -o jsonpath='   scheduler={.spec.schedulerName} gpu-fraction={.metadata.annotations.gpu-fraction}{"\n"}' 2>&1
K -n runai-team-ws exec "$pod" -c ws1 -- sh -c 'tail -n 3 /tmp/code-server.log' 2>&1 | sed 's/^/     code-server| /'
echo "   WorkloadRunner of ws1 (what runtime-rules sees):"
K -n runai-team-ws get workloadrunners.run.ai -o json 2>&1 | jq -r '.items[]? | select(.metadata.name | test("ws1")) | "     \(.metadata.name) converted-from-native=\(.metadata.labels["run.ai/converted-from-native"] // "-") tmpl.converted-from-native=\(.spec.template.metadata.labels["run.ai/converted-from-native"] // "-") runai-project=\(.metadata.labels.project // .metadata.labels["runai/queue"] // "-") workloadKind=\(.spec.workloadKind // .spec.template.workloadKind // "-") preemptible=\(.spec.preemptible // .spec.preemptibility // "-" | tostring) phase=\(.status.phase // "-")", "     spec fields: \(.spec // {} | [paths(scalars) as $p | select($p | map(tostring) | join(".") | test("(?i)kind|preempt|priority|suspend|idle")) | "\($p | map(tostring) | join("."))=\(getpath($p))"] | join(" "))"'
# Which endpoints the sidecars talk to (decides whether the Run:ai ingress egress rule is needed): URL-, issuer-,
# discovery- and session-related args only; anything that looks like a secret is dropped.
K -n runai-team-ws get "$pod" -o json 2>&1 | jq -r '[(.spec.initContainers // [])[], .spec.containers[] | select(.name == "runai-oauth2-proxy-0")][0] | (.args // []) + [(.env // [])[] | select(.value != null) | "\(.name)=\(.value)"] | .[]' |
  grep -i -E 'issuer|oidc|discovery|url|redis|session|provider|upstream' | grep -v -i -E 'secret|password|token|cookie-secret|client-secret' | cut -c1-200 | sed 's/^/     oauth2-proxy-0 arg| /'
for sc in runai-oauth2-proxy-0 runai-oauth2-proxy-1; do   # the login sidecars behind the tool URLs
  echo "   $sc: restarts=$(K -n runai-team-ws get "$pod" -o json 2>&1 | jq -r --arg c "$sc" '[(.status.initContainerStatuses // [])[], (.status.containerStatuses // [])[] | select(.name == $c) | .restartCount][0] // "-"')"
  { K -n runai-team-ws logs "$pod" -c "$sc" --tail 12 2>&1; K -n runai-team-ws logs "$pod" -c "$sc" --previous --tail 12 2>&1; } |
    grep -v -i -E 'cookie|secret|token|password' | cut -c1-240 | sed "s/^/     $sc| /"
done
# Tool hosts (*.<Run:ai host>) resolve only inside the site network: pin each to the ingress IP like the Run:ai host.
for u in $urls; do h=${u#https://}; h=${h%%/*}; echo "   GET $u (no session): $(C --resolve "$h:443:$rip" -o /dev/null -w '%{http_code}' "$u")"; done
shots 1-tools workspace-list=/workloads ${ju:+jupyter=$ju} ${cu:+code-server=$cu}

echo "== D. GPU script in the workspace, then idle"
# The 90 s GPU loop needs more than K's 60 s limit: KL is K with a 200 s limit (mocked in the dry run).
type KL >/dev/null 2>&1 || KL() { HTTPS_PROXY="socks5://127.0.0.1:$port" gtimeout 200 kubectl --kubeconfig <(printf '%s\n' "$kc") "$@"; }
KL -n runai-team-ws exec "$pod" -c ws1 -- python3 -c '
import time, torch
print("gpu", torch.cuda.get_device_name(0), "memory seen", torch.cuda.get_device_properties(0).total_memory // 2**20, "MiB", "cuda", torch.version.cuda)
a = torch.randn(4096, 4096, device="cuda"); t = time.time(); n = 0
while time.time() - t < 90:
    c = a @ a; n += 1
torch.cuda.synchronize(); print("script done:", n, "matmuls in 90 s")' 2>&1 | tail -n 2 | sed 's/^/     script| /'
t_idle=$(date +%s); echo "   GPU idle from $(date +%T)"; gpuview
wait_phase ws1 'Stopped|Completed|Failed|absent|Terminated|Suspended' $((IDLE + 600))
echo "RESULT case5 idle stop: ws1 is $(wl_phase ws1) $(( $(date +%s) - t_idle )) s after the GPU went idle (limit $IDLE s)"
echo "   events in runai-team-ws (timeout, idle, suspend, stop):"
K -n runai-team-ws get events -o json 2>&1 | jq -r '.items[] | select(.reason | test("(?i)timeout|idle|suspend|stop")) | "     \(.lastTimestamp // .eventTime) \(.involvedObject.kind)/\(.involvedObject.name) \(.reason): \(.message | .[0:200])"' | tail -n 10
gpuview
shots 2-stopped workspace-list=/workloads

echo "== E. Run:ai CLI (best effort)"
cli=$WORK/runai-linux-amd64
echo "   download: $(A -L -o "$cli" -w '%{http_code} %{size_download}' "$url/api/v1/cli-exposer/dist/linux/amd64/runai")"
file "$cli" 2>&1 | cut -c1-120
echo "   (CLI submit runs in the workspace once login is understood; help output recorded below)"
if file "$cli" | grep -q ELF; then
  wsbody "sleep infinity" >/dev/null; wait_phase ws1 Running 600 >/dev/null
  pod=$(K -n runai-team-ws get pods -o name 2>&1 | grep '/ws1-' | head -1)
  K -n runai-team-ws exec -i "$pod" -- sh -c 'cat > /tmp/runai && chmod +x /tmp/runai' < "$cli"
  K -n runai-team-ws exec "$pod" -- sh -c '/tmp/runai version; /tmp/runai login --help | head -30' 2>&1 | sed 's/^/     cli| /'
  wl_del ws1
fi
rm -f "$cafile"
echo "######## done $(date +%T)"
