# TEMPLATE — the ONE wildcard TLS Secret, applied to the CHILD cluster in the `traefik` namespace.
# Traefik uses it as its default certificate (tlsStore.default) → serves *.${SERVICES_BASE_DOMAIN} for
# every service behind it. Prefer the imperative `kubectl create secret tls` in NOTES.md; this file is
# for a GitOps-style apply. Rendered file (secret-wildcard-tls.yaml) is gitignored.
#
# Fill with base64 of the CA-signed cert chain and your private key:
#   tls.crt = base64 -w0 wildcard.crt   (leaf + intermediates)
#   tls.key = base64 -w0 wildcard.key
apiVersion: v1
kind: Secret
metadata:
  name: wildcard-tls
  namespace: traefik
type: kubernetes.io/tls
data:
  tls.crt: <BASE64_WILDCARD_CRT_CHAIN>
  tls.key: <BASE64_WILDCARD_KEY>
