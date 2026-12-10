#!/bin/bash
# Case 5 image, local part (no secrets, no cluster): download code-server (pinned by sha256), build the
# /opt/code-server layer and append it to the Jupyter PyTorch base (by digest, linux/amd64). Results in WS_BUILD
# (default $TMPDIR/runai-cases/ws-build): layer.tar (appended in MSR by wspush) and image.tar (fallback full push).
# Needs crane.
set -euo pipefail
d=${WS_BUILD:-${TMPDIR:-/tmp}/runai-cases/ws-build}; mkdir -p "$d"
cs_url=https://github.com/coder/code-server/releases/download/v4.150.0/code-server-4.150.0-linux-amd64.tar.gz
cs_sha=d3f85e164e984c41c763fe15583a3c12644849fa353f10a04c48e96a5a4ff210
base=quay.io/jupyter/pytorch-notebook@sha256:3827e4815c9e7eb507d9954d2d554186785509bb602874e43f2e16c3e1e4dbfe
[ -s "$d/cs.tgz" ] || curl -sSfL -o "$d/cs.tgz" "$cs_url"
echo "$cs_sha  $d/cs.tgz" | shasum -a 256 -c -
rm -rf "${d:?}/root"; mkdir -p "$d/root/opt"
tar -xzf "$d/cs.tgz" -C "$d/root/opt"; mv "$d/root/opt/code-server-4.150.0-linux-amd64" "$d/root/opt/code-server"
# numeric owner 1000:100 (jovyan:users), no macOS xattrs or AppleDouble files in the layer
COPYFILE_DISABLE=1 tar --no-xattrs --no-mac-metadata --uid 1000 --gid 100 --numeric-owner -C "$d/root" -cf "$d/layer.tar" opt
rm -rf "${d:?}/root"; ls -l "$d/layer.tar"
start=$(date +%s)
crane append --platform linux/amd64 -b "$base" -f "$d/layer.tar" -t workspace-jupyter-code-server:local -o "$d/image.tar"
ls -l "$d/image.tar"; echo "RESULT local image tarball built in $(( $(date +%s) - start )) s"
