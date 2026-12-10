#!/bin/bash
# Builds wspush (go-containerregistry v0.20.6, pinned in go.mod/go.sum) into $WORK/bin (default $TMPDIR/runai-cases/bin),
# where case5/body.sh looks for it.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=${WORK:-${TMPDIR:-/tmp}/runai-cases}/bin; mkdir -p "$out"
cd "$here"
go vet ./...
go build -o "$out/wspush" .
ls -l "$out/wspush"
