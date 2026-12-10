# shellcheck shell=bash
# Sourced: ws_cmd <jupyter path> <code-server path> prints the case 5 workspace start command.
# Needs host-based tool URLs (Run:ai subdomainSupport, set in tofu/5-services): every tool gets its own host, so
# Jupyter and code-server both serve from /. code-server cannot serve under a path prefix, so path-based tool URLs
# are refused. The command contains no double quotes or $ (it goes into args as -c "<command>").
ws_cmd() {
  local jp=${1:-/} cp=${2:-/}
  if [ "$jp" != / ] || [ "$cp" != / ]; then
    echo "ws_cmd: path-based tool URLs ($jp, $cp): code-server needs host-based tool URLs (subdomainSupport)" >&2
    return 1
  fi
  printf '%s' "/opt/code-server/bin/code-server --bind-addr 0.0.0.0:8080 --auth none --disable-telemetry --disable-update-check /home/jovyan > /tmp/code-server.log 2>&1 & exec start-notebook.py --ServerApp.base_url=/ --IdentityProvider.token= --ServerApp.allow_origin=*"
}
