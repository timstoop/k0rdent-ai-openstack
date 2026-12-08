#!/usr/bin/env bash
# Phase 3: the OpenStack Credential k0rdent uses to create child clusters
# (Cluster API provider OpenStack), and the resource template that gives each
# child its own cloud.conf for its CCM and Cinder CSI.
#
# The clouds.yaml uses the CCM application credential. It is built in memory
# and sent to kubectl on stdin, so it never reaches a file or tofu state.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
: "${OS_AUTH_URL:?}" "${OS_REGION_NAME:?}"
: "${CCM_APP_CREDENTIAL_ID:?set CCM_APP_CREDENTIAL_ID (docs/secrets.md)}"
: "${CCM_APP_CREDENTIAL_SECRET:?set CCM_APP_CREDENTIAL_SECRET (docs/secrets.md)}"

# JSON is valid YAML, so jq writes the clouds.yaml.
jq -n '{clouds: {openstack: {
        auth: {
            auth_url: env.OS_AUTH_URL,
            application_credential_id: env.CCM_APP_CREDENTIAL_ID,
            application_credential_secret: env.CCM_APP_CREDENTIAL_SECRET
        },
        region_name: env.OS_REGION_NAME,
        interface: "public",
        identity_api_version: 3,
        auth_type: "v3applicationcredential"
    }}}' |
    kubectl -n k0rdent create secret generic openstack-cloud-config \
        --from-file=clouds.yaml=/dev/stdin --dry-run=client -o yaml |
    kubectl label --local -f - k0rdent.mirantis.com/component=kcm -o yaml |
    kubectl apply -f -

kubectl apply -f "$root/k0rdent/openstack/"
kubectl -n k0rdent wait credential.k0rdent.mirantis.com/openstack-cluster-identity-cred \
    --for=jsonpath='{.status.ready}'=true --timeout=2m
