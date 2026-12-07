#!/usr/bin/env bash
# Run a command with your own OpenStack project login instead of the tofu
# application credential, for tofu/0-identity. Reads IDENTITY_OS_USERNAME,
# IDENTITY_OS_PASSWORD, IDENTITY_OS_USER_DOMAIN_NAME and IDENTITY_OS_PROJECT_ID
# (resolved by op run from .env.op) plus OS_AUTH_URL.
set -euo pipefail

for v in OS_AUTH_URL IDENTITY_OS_USERNAME IDENTITY_OS_PASSWORD IDENTITY_OS_USER_DOMAIN_NAME IDENTITY_OS_PROJECT_ID; do
    if [[ -z "${!v:-}" ]]; then
        echo "identity-env: $v is not set (see docs/secrets.md)" >&2
        exit 1
    fi
done

unset OS_AUTH_TYPE OS_APPLICATION_CREDENTIAL_ID OS_APPLICATION_CREDENTIAL_SECRET
export OS_AUTH_TYPE=password
export OS_USERNAME=$IDENTITY_OS_USERNAME
export OS_PASSWORD=$IDENTITY_OS_PASSWORD
export OS_USER_DOMAIN_NAME=$IDENTITY_OS_USER_DOMAIN_NAME
export OS_PROJECT_ID=$IDENTITY_OS_PROJECT_ID
unset IDENTITY_OS_PASSWORD

exec "$@"
