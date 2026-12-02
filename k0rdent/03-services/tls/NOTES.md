# Wildcard TLS — one CA-signed cert for every service

No Let's Encrypt, no per-service certs. We generate **one** key + CSR for `*.${SERVICES_BASE_DOMAIN}`,
your CA signs it, and we load it as a **single** `kubernetes.io/tls` Secret named `wildcard-tls` in the
**`traefik`** namespace on the child. Traefik uses it as its **default certificate** (`tlsStore.default`),
so it serves HTTPS for `jupyter`, `keycloak`, `msr`, and any future `<svc>.${SERVICES_BASE_DOMAIN}` —
no per-service secret, and no ingress `tls:` blocks. Adding a new service later is just a DNS record.

All values come from the repo-root `env.op` (`SERVICES_BASE_DOMAIN`, `CSR_*`) — do not edit `wildcard-csr.cnf`.
Run the commands in a shell started with `op run --env-file=env.op -- bash`.

> A wildcard covers **one** label: `foo.${SERVICES_BASE_DOMAIN}` ✓, `foo.bar.${SERVICES_BASE_DOMAIN}` ✗.
> All service FQDNs must therefore be a single label under `${SERVICES_BASE_DOMAIN}`.

## 1. Generate key + CSR  (run from the repo root)

The private key never touches disk: `openssl` pipes it straight into a 1Password document in the
vault `WILDCARD_TLS_KEY_VAULT` (from `env.op`), and every later step reads it back into a pipe
(`<(op document get ...)`).

```bash
# in the op run shell: SERVICES_BASE_DOMAIN, CSR_* and WILDCARD_TLS_KEY_VAULT from env.op

openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 \
  | op document create - --vault "$WILDCARD_TLS_KEY_VAULT" \
      --title wildcard-tls-key --file-name wildcard.key

openssl req -new \
  -key <(op document get wildcard-tls-key --vault "$WILDCARD_TLS_KEY_VAULT") \
  -out k0rdent/03-services/tls/wildcard.csr \
  -config <(envsubst < k0rdent/03-services/tls/wildcard-csr.cnf)

# sanity-check the CSR (CN + SAN should show *.<domain>)
openssl req -in k0rdent/03-services/tls/wildcard.csr -noout -text \
  | grep -A1 "Subject:\|Subject Alternative Name"
```

The key exists only in 1Password. Only send `wildcard.csr` to your CA.

## 2. Send `wildcard.csr` to your CA → receive `wildcard.crt` (+ chain)

Ask for the **full chain** (leaf + intermediates). If sent separately, concatenate:
```bash
cat leaf.crt intermediate.crt > k0rdent/03-services/tls/wildcard.crt
```

## 3. Create the ONE TLS Secret on the CHILD cluster (in the `traefik` namespace)

```bash
KUBECONFIG=kubeconfigs/$CHILD_CLUSTER_NAME \
  kubectl create secret tls wildcard-tls \
    --cert=k0rdent/03-services/tls/wildcard.crt \
    --key=<(op document get wildcard-tls-key --vault "$WILDCARD_TLS_KEY_VAULT") -n traefik
```

Traefik picks up the default cert live (the Traefik MCS sets `tlsStore.default.defaultCertificate.secretName:
wildcard-tls`). Verify:
```bash
curl -kv https://jupyter.${SERVICES_BASE_DOMAIN}/ 2>&1 | grep -i 'subject:\|issuer:'   # → *.${SERVICES_BASE_DOMAIN}
```
