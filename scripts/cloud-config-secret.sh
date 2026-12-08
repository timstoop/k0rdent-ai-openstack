#!/usr/bin/env bash
# Phase 3: create kube-system/openstack-cloud-config, the cloud.conf the
# OpenStack CCM and Cinder CSI read. The template comes from tofu/1-infra; the
# application credential is filled in memory and sent to kubectl on stdin, so
# it never reaches a file or tofu state.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
: "${OS_AUTH_URL:?}" "${OS_REGION_NAME:?}"
: "${CCM_APP_CREDENTIAL_ID:?set CCM_APP_CREDENTIAL_ID (docs/secrets.md)}"
: "${CCM_APP_CREDENTIAL_SECRET:?set CCM_APP_CREDENTIAL_SECRET (docs/secrets.md)}"

# envsubst replaces only the variables named in its (literal) argument.
# shellcheck disable=SC2016
(cd "$root/tofu/1-infra" && tofu output -raw cloud_conf) |
    envsubst '${OS_AUTH_URL} ${OS_REGION_NAME} ${CCM_APP_CREDENTIAL_ID} ${CCM_APP_CREDENTIAL_SECRET}' |
    kubectl -n kube-system create secret generic openstack-cloud-config \
        --from-file=cloud.conf=/dev/stdin --dry-run=client -o yaml |
    kubectl apply -f -
