#!/bin/bash
# Offline tests of case5/body.sh: kubectl (K), curl to the Run:ai API (C), cosign, wspush, spki and screenshots are
# mocked; no cluster, network or credentials. Each scenario runs the whole body and checks lines in its output.
# shellcheck disable=SC2034,SC2163,SC2016
# (variables here are read by the sourced body.sh; export "$@" takes NAME=value pairs; the robot login contains a
# literal $)
T=$(cd "$(dirname "$0")" && pwd)
CASE5=$(cd "$T/.." && pwd)
lib=$(cd "$CASE5/../lib" && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
pass=0; failn=0

K() {
  case " $* " in
    *" get job "*) [ "${MIRROR_FAIL:-}" ] && echo "/1" || echo "1/" ;;
    *" logs job/mirror-ws-base"*) [ "${MIRROR_FAIL:-}" ] && echo "lookup quay.io: no such host" || echo "RESULT digest=sha256:base seconds=200" ;;
    *" get networkpolicy "*) echo '{"apiVersion":"networking.k8s.io/v1","kind":"NetworkPolicy","metadata":{"name":"egress-dns-and-msr"},"spec":{}}' ;;
    *" apply -f - "*) grep -m1 -o -E 'namespace: [^ ]+|"namespace":"[^"]+"' | sed 's/^/applied /' ;;
    *" logs deploy/runtime-rules "*) echo 'INFO Project (team-ws) values changed, InteractiveJobMaxIdle (300) sec, InteractivePreemptibleJobMaxIdleDurationSecs (300)' ;;
    *" get workloadrunners.run.ai "*) echo '{"items":[{"metadata":{"name":"ws1","labels":{}},"spec":{"template":{"metadata":{"labels":{"run.ai/converted-from-native":"true","kai.scheduler/preemptibility":"preemptible","workloadKind":"Workspace"}}}},"status":{"phase":"Running"}}]}' ;;
    *" get events "*) echo '{"items":[{"lastTimestamp":"t","involvedObject":{"kind":"WorkloadRunner","name":"ws1"},"reason":"WorkloadTimeoutApproaching","message":"idle"}]}' ;;
    *" get pods -o name"*) echo "pod/ws1-0-0" ;;
    *" -o json "*) echo '{"spec":{"containers":[]},"status":{}}' ;;
    *" exec "*"python3"*) touch "$DRY/idle"; echo "gpu NVIDIA A100 memory seen 40960 MiB cuda 12.8"; echo "script done: 900 matmuls in 90 s" ;;
    *" exec "*) echo "81920 MiB, 40960 MiB, 0 %" ;;
    *) : ;;
  esac
}
KL() { K "$@"; }
C() {
  local u="${*: -1}" a m=GET prev="" w=""
  for a in "$@"; do [ "$prev" = "-X" ] && m=$a; [ "$prev" = "-w" ] && w=$a; prev=$a; done
  case "$m $u" in
    *"/api/v1/token") cat >/dev/null; echo '{"accessToken":"t"}' ;;
    *"/api/v1/clusters") echo '[{"name":"runai","uuid":"c1"}]' ;;
    *"/api/v1/node-pools"*) echo '[{"name":"default","id":"np1"}]' ;;
    "GET "*"/org-unit/projects?filterBy=name=="*) p=${u##*==}; { [ "$p" = gemma ] || [ -f "$DRY/p-$p" ]; } && echo "[{\"name\":\"$p\",\"id\":\"id-$p\"}]" || echo '[]' ;;
    "GET "*"/org-unit/projects") jq -r .name | while read -r p; do touch "$DRY/p-$p"; echo "{\"name\":\"$p\",\"id\":\"id-$p\"}"; done ;;
    "PUT "*"/resources") cat >/dev/null; echo -n 200 ;;
    "PUT "*"/org-unit/projects/"*) jq -c '{name: "team-ws", schedulingRules}' > "$DRY/put"
      if [ "${RULES_FAIL:-}" ]; then printf '{"code":400,"message":"json: unknown field"}\n400'; else cat "$DRY/put"; printf '\n200'; fi ;;
    "GET "*"/org-unit/projects/"*) jq -c '{schedulingRules, effective: {schedulingRules}}' "$DRY/put" ;;
    "DELETE "*) rm -f "$DRY/ws1"; touch "$DRY/deleted"; echo -n 202 ;;
    "GET "*"/workloads/workspaces")
      n=$(cat "$DRY/n409" 2>/dev/null || echo 0)
      if [ -f "$DRY/deleted" ] && [ "$n" -lt 2 ]; then echo $((n + 1)) > "$DRY/n409"
        echo '{"code":409,"message":"workload with name '"'"'ws1'"'"' already exists in this project"}'
      else cp "$WORK/workspace-req-ws1.json" "$DRY/req-$(date +%s%N)"; touch "$DRY/ws1"; rm -f "$DRY/idle"; echo '{"name":"ws1","phase":"Creating"}'; fi ;;
    "GET "*"/workloads/workspaces/"*)
      case "${URLMODE:-host}" in
        path) echo '{"spec":{"exposedUrls":[{"container":8888,"toolType":"jupyter-notebook","url":"https://runai.example.org/team-ws/ws1"},{"container":8080,"toolType":"visual-studio-code","url":"https://runai.example.org/team-ws/ws1/url-1"}]}}' ;;
        untyped) echo '{"urls":["https://team-ws-ws1.runai.example.org","https://team-ws-ws1-url-1.runai.example.org"]}' ;;
        *) echo '{"spec":{"exposedUrls":[{"container":8888,"toolType":"jupyter-notebook","url":"https://team-ws-ws1.runai.example.org"},{"container":8080,"toolType":"visual-studio-code","url":"https://team-ws-ws1-url-1.runai.example.org"}]}}' ;;
      esac ;;
    "GET "*"/workloads?filterBy=name=="*)
      if [ -f "$DRY/ws1" ]; then ph=Running; [ -f "$DRY/idle" ] && ph=Stopped
        echo "{\"workloads\":[{\"name\":\"ws1\",\"id\":\"id-ws1\",\"type\":\"Workspace\",\"phase\":\"$ph\"}]}"
      else echo '{"workloads":[]}'; fi ;;
    "GET "*"/cli-exposer/"*) echo -n "404 0" ;;
    "GET "*) [ -n "$w" ] && echo -n 302 ;;
  esac
}
sleep() { :; }

scenario() { # scenario <name> <env assignments...>: runs body.sh in a subshell, output in $tmp/<name>.out
  local name=$1; shift
  ( [ $# -gt 0 ] && export "$@"
    DRY=$tmp/$name; mkdir -p "$DRY"
    WORK=$DRY/work; mkdir -p "$WORK/ws-build"; echo layer > "$WORK/ws-build/layer.tar"; echo image > "$WORK/ws-build/image.tar"
    OUT_DIR=$DRY/out LIB=$T SHOTS="echo shots: mock" PATH="$T/bin:$PATH" WSPUSH=$T/bin/wspush port=1
    RUNAI_URL=https://runai.example.org RUNAI_IP=192.0.2.10 RUNAI_ADMIN_USER=admin@example.org MSR_FQDN=msr.example.org
    TF_VAR_root_ca_cert=x TF_VAR_runai_admin_password=dummy MSR_CA=x PUSH_USER='robot$runai+push' PUSH_PW=dummy COSIGN_KEY=x COSIGN_PUB=x
    export DRY WORK OUT_DIR LIB SHOTS PATH TF_VAR_root_ca_cert TF_VAR_runai_admin_password MSR_CA PUSH_USER PUSH_PW COSIGN_KEY COSIGN_PUB
    # shellcheck source=/dev/null
    source "$CASE5/body.sh"
  ) < /dev/null > "$tmp/$name.out" 2>&1
}
has() { # has <scenario> <text>
  if grep -q -F -- "$2" "$tmp/$1.out"; then pass=$((pass + 1)); echo "ok   $1: $2"
  else failn=$((failn + 1)); echo "FAIL $1: missing '$2'"; sed 's/^/     | /' "$tmp/$1.out" | tail -n 25; fi
}
hasnt() {
  if grep -q -F -- "$2" "$tmp/$1.out"; then failn=$((failn + 1)); echo "FAIL $1: unexpected '$2'"; else pass=$((pass + 1)); echo "ok   $1: no '$2'"; fi
}
lastreq() { grep -L -F 'sleep infinity' "$tmp/$1"/req-* | sort | tail -n 1; }   # the pass-2 request (the others sleep)

scenario build
has build "applied namespace: \"runai-case-build\""
has build "wspush-mock: append proxy=socks5://127.0.0.1:1 target=msr.example.org/runai/workspace-jupyter-code-server:pytorch-2.11.0-cs-4.150.0"
has build "RESULT workspace image msr.example.org/runai/workspace-jupyter-code-server@sha256:feed signed, verify ok"
has build "project team-ws rules PUT: 200"
has build '"interactiveJobMaxIdleDurationSeconds":300,"interactiveJobPreemptIdleDurationSeconds":300'
has build "runtime-rules| INFO Project (team-ws) values changed"
has build "jupyter path='' code-server path='' (mapped by tool type)"
has build "submit ws1: 409 name still taken"
has build "tmpl.converted-from-native=true"
has build "kai.scheduler/preemptibility=preemptible"
has build "GET https://team-ws-ws1-url-1.runai.example.org (no session): 302"
has build "RESULT case5 idle stop: ws1 is Stopped"
has build "WorkloadRunner/ws1 WorkloadTimeoutApproaching"
r=$(lastreq build); a=$(jq -r .spec.args "$r")
if printf '%s' "$a" | grep -q -- '--bind-addr 0.0.0.0:8080' && printf '%s' "$a" | grep -q 'base_url=/ ' && ! printf '%s' "$a" | tr -d '"' | cut -c4- | grep -q '[$"]'; then
  pass=$((pass + 1)); echo "ok   build: pass-2 args start code-server on 8080 and Jupyter at /, no \$ or quotes inside"
else failn=$((failn + 1)); echo "FAIL build: pass-2 args: ${a:0:200}"; fi

scenario mirrorfail MIRROR_FAIL=1
has mirrorfail "base mirror failed, pushing the whole image"
has mirrorfail "wspush-mock: push proxy=socks5://127.0.0.1:1"

scenario untyped WS_REF=msr.example.org/runai/ws@sha256:feed URLMODE=untyped
hasnt untyped "base mirror job"
has untyped "image: msr.example.org/runai/ws@sha256:feed"
has untyped "jupyter path='' code-server path='' (mapped by exposedUrls order (INFERRED))"
has untyped "RESULT case5 idle stop"

scenario rulesfail WS_REF=msr.example.org/runai/ws@sha256:feed RULES_FAIL=1
has rulesfail "project team-ws rules PUT: 400"
has rulesfail "stop: project idle rules not set"
hasnt rulesfail "== C. workspace pass 1"

scenario path WS_REF=msr.example.org/runai/ws@sha256:feed URLMODE=path
has path "jupyter path='/team-ws/ws1' code-server path='/team-ws/ws1/url-1' (mapped by tool type)"
has path "ws_cmd: path-based tool URLs"
has path "stop: no workspace command"
hasnt path "== D. GPU script"

echo "$pass passed, $failn failed"
[ "$failn" = 0 ]
