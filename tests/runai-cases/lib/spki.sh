#!/bin/bash
# Usage: spki.sh <host> <ip> <port> <cafile>: verify the server chain against <cafile>, then print the leaf SPKI sha256 (base64).
# Exits non-zero when verification fails, so a caller never pins an unverified certificate.
set -euo pipefail
host=$1; ip=$2; port=$3; ca=$4
chain=$(openssl s_client -connect "$ip:$port" -servername "$host" -verify_hostname "$host" -CAfile "$ca" -verify_return_error </dev/null 2>/dev/null) || { echo "spki: verify FAILED" >&2; exit 1; }
printf '%s\n' "$chain" | openssl x509 -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | openssl base64
