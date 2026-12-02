# k0rdent Enterprise on OpenStack — Phase 2 Deployment & Services management

> **Phase 1** (Terraform infra + k0s via `xctl.py`) is documented in the root [`README.md`](../README.md).
> This is **Phase 2**: turning the k0s cluster into a **k0rdent Enterprise management cluster**,
> then using it to provision **child clusters** on OpenStack and deploy the **MSR service stack**
> (Mirantis Secure Registry + Traefik + TLS) onto them.
>
> Phase 2 is **declarative** — `kubectl apply` of manifests, plus `helm install` for the manager and to
> register catalog ServiceTemplates (the official k0rdent way). It does **not** use `xctl.py`, `make`,
> or any wrapper.
>
> **All values live in the repo-root `env.op`** (gitignored, copied from `env.op.example`): plain
> settings as values, secrets as 1Password references (`op://vault/item/field`). Every manifest is
> committed with `${VAR}` placeholders and rendered at apply time with `envsubst` — you only ever edit
> `env.op`, never a manifest.
>
> Run the commands below in a shell started by `op run`, from the repo root, which resolves the
> references in memory:
>
> ```bash
> op run --env-file=env.op -- bash
> ```
>
> Manifests that carry a secret are piped straight into `kubectl apply -f -`, so no secret is written
> to disk. Without 1Password, export the same variables yourself ([`../docs/secrets.md`](../docs/secrets.md)).

---

## 1. Overview

```
                       ┌────────────────────────────────────────────────┐
                       │  MANAGEMENT CLUSTER  (this k0s cluster)        │
                       │  - k0rdent Enterprise (KCM) v1.4.0             │
                       │  - Cluster API + OpenStack provider (CAPO)     │
                       │  - OpenStack Credential + templates            │
                       └───────────────┬────────────────────────────────┘
                                       │ provisions (CAPI)
                                       ▼
                       ┌────────────────────────────────────────────────┐
                       │  CHILD CLUSTER  (OpenStack)                    │
                       │  service stack (delivered via k0rdent/Sveltos):│
                       │    Traefik ──► Keycloak ──► JupyterHub, MSR    │
                       │    (one ingress, one identity provider)        │
                       └────────────────────────────────────────────────┘
```

Two rules hold for **every** service in the stack, and both are enforced in the service's
`MultiClusterService` values — not by anything applied by hand on the child:

1. **One way in.** The shared Traefik DaemonSet is the only public entry point. No service keeps its
   own reverse proxy or its own `LoadBalancer` Service. Each publishes a plain `Ingress` with
   `ingressClassName: traefik` and the annotation
   `traefik.ingress.kubernetes.io/router.entrypoints: websecure`.
2. **One certificate.** No service carries a TLS Secret or an ingress `tls:` block. Traefik's
   websecure entrypoint runs with `--entryPoints.websecure.http.tls=true`, so it terminates HTTPS
   for every router using its **default** certificate — the single `wildcard-tls` Secret
   (`*.${SERVICES_BASE_DOMAIN}`) in the `traefik` namespace. Adding a service is a DNS record, nothing more.

And one rule for anything with a login: **Keycloak owns the users.** MSR and JupyterHub are OIDC
clients of one realm, and access is granted by group membership — see
[`03-services/keycloak/`](03-services/keycloak/).

| Layer | What | How delivered |
|-------|------|---------------|
| Manager | k0rdent Enterprise (KCM) | `helm install` |
| Credentials | OpenStack `clouds.yaml` + `Credential` + resource template | `kubectl apply` |
| Child cluster | `ClusterDeployment` on OpenStack | `kubectl apply` |
| ServiceTemplates | Traefik, Keycloak, JupyterHub, MSR | `helm install` of the catalog `kgst` chart (official) |
| Service delivery | one `MultiClusterService` per service | `kubectl apply` (selects the child by label, Sveltos pushes) |
| TLS | one wildcard `*.${SERVICES_BASE_DOMAIN}` at Traefik (`tlsStore.default`) | one `wildcard-tls` Secret in `traefik` ns |
| Identity | one Keycloak realm (`${KEYCLOAK_REALM}`); MSR + JupyterHub are OIDC clients | manual setup in the Keycloak console — [`03-services/keycloak/`](03-services/keycloak/) |
| cert-manager | **not deployed** — nothing in this stack issues certificates | see [§5.3](#3-cert-manager--not-needed-in-this-stack) |

---

## 2. Prerequisites & licensing

- Phase 1 complete — healthy k0s management cluster (`kubectl get nodes` all `Ready`).
- `helm` (OCI support), `kubectl`, and `envsubst` (from `gettext`) installed locally.
- `KUBECONFIG` pointing at the **management** cluster (repo root `./kubeconfigs/management`).
- OpenStack auth available in the repo-root **`env.op`** (gitignored) — reused to create the provider
  credentials. Username/password by default; an application credential is supported as hardening.
- Request licensing from Mirantis if you would like to run k0rdent Enterprise, otherwise use k0rdent OSS.

---

## 3. Install k0rdent Enterprise

```bash
# in the op run shell: KCM_VERSION, MIRANTIS_* from env.op
export KUBECONFIG=../kubeconfigs/management   # management cluster

# only if registry.mirantis.com requires auth:
# kubectl create ns kcm-system
# kubectl create secret docker-registry mirantis-registry \
#   --docker-server=registry.mirantis.com \
#   --docker-username="$MIRANTIS_REGISTRY_USER" --docker-password="$MIRANTIS_REGISTRY_TOKEN" \
#   -n kcm-system

helm install kcm oci://registry.mirantis.com/k0rdent-enterprise/charts/k0rdent-enterprise \
  --version "$KCM_VERSION" \
  -n kcm-system --create-namespace \
  --set kordent-ui.enabled=true
```

**Verify** the manager is Ready:
```bash
kubectl get management.k0rdent kcm            # STATUS should become Ready
kubectl -n kcm-system get pods
kubectl get clustertemplate -n kcm-system     # note the OpenStack template version for Step 3
```
### Reference
- Install:  https://docs.mirantis.com/k0rdent-enterprise/latest/admin/installation/install-k0rdent/
- Verify:   https://docs.mirantis.com/k0rdent-enterprise/latest/admin/installation/verify-install/
- Airgap:   https://docs.mirantis.com/k0rdent-enterprise/latest/admin/installation/airgap/

---

## 4. Install OpenStack Child cluster 
### 1. OpenStack credentials  → [`01-credentials/`](01-credentials/)

Three objects in `kcm-system`, all committed with `${OS_*}` placeholders and rendered from the
repo-root **`env.op`**. The secret holds the real password, so it is piped into `kubectl` and never
written to disk; check it with a server-side dry run first.

1. Secret `openstack-cloud-config` — `clouds.yaml`, filled from `env.op` (needs `envsubst`)
2. `Credential` → `identityRef` → the Secret
3. ConfigMap `openstack-cloud-config-resource-template` — Go template (do **not** envsubst)

```bash
# from the k0rdent/ directory, in the op run shell (env.op lives one level up, gitignored)

# ONLY the secret has ${OS_*} vars → render in memory, dry-run, then apply:
envsubst < 01-credentials/openstack-clouds-secret.yaml | kubectl apply --dry-run=server -f -
envsubst < 01-credentials/openstack-clouds-secret.yaml | kubectl apply -f -
kubectl get secret openstack-cloud-config -n kcm-system      # verify

# The other two have no ${} vars → apply directly.
# Never run envsubst on the resource-template: its Go $vars would be erased.
kubectl apply -f 01-credentials/openstack-credential.yaml
kubectl apply -f 01-credentials/openstack-resource-template.yaml

# Verify the Credential is ready:
kubectl -n kcm-system get credential.k0rdent.mirantis.com openstack-cluster-identity-cred
# READY should be true
```

---

### 2. Provision child clusters  → [`02-child-cluster/`](02-child-cluster/)

```bash
export CHILD_CLUSTER_NAME="<child-cluster-name>"
export OPENSTACK_CLUSTER_TEMPLATE="<cluster-template>"             # confirm: kubectl get clustertemplate -n kcm-system
export CHILD_IMAGE_NAME="<image-name>"                             # matches Phase-1 terraform.tfvars
export OPENSTACK_EXTERNAL_NETWORK="<external-network>"             # this site: 'public' is restricted (per tfvars)
export CHILD_CP_FLAVOR="<cp-flavor>"                               # control plane (etcd+API) — smaller flavor is enough
export CHILD_CP_COUNT="3"                                          # 3 = HA etcd quorum (use 1 for a lean PoC)
export CHILD_WORKER_FLAVOR="<worker-flavor>"                       # workers run MSR / Keycloak / tooling
export CHILD_WORKER_COUNT="2"                                      # 2 large workers cover the tooling with headroom 

# in the op run shell (env.op)
mkdir -p k0rdent/rendered
kubectl get clustertemplate -n kcm-system     # confirm $OPENSTACK_CLUSTER_TEMPLATE exists

# render to file, inspect, then apply:
envsubst < k0rdent/02-child-cluster/clusterdeployment.yaml > k0rdent/rendered/clusterdeployment.yaml
kubectl apply -f k0rdent/rendered/clusterdeployment.yaml
```

**Watch provisioning & get kubeconfig:**
```bash
kubectl -n kcm-system get clusterdeployment.k0rdent.mirantis.com --watch
clusterctl describe cluster <name> -n kcm-system --show-conditions all
kubectl -n kcm-system get secret <name>-kubeconfig -o jsonpath='{.data.value}' | base64 -d > kubeconfigs/$CHILD_CLUSTER_NAME
```

**Get the child cluster**
```bash
clusterctl get kubeconfig $CHILD_CLUSTER_NAME -n kcm-system > kubeconfigs/$CHILD_CLUSTER_NAME
KUBECONFIG=kubeconfigs/$CHILD_CLUSTER_NAME kubectl get nodes
```

---

## 5. Provision Services on the child cluster

> **How ServiceTemplates are registered.** Prefer the **official k0rdent catalog** procedure: install
> the generic wrapper chart `kgst` once per app, which creates a `ServiceTemplate` in `kcm-system`.
> Only fall back to a hand-authored, committed `ServiceTemplate` under `03-services/servicetemplates/`
> for apps that are **not** in the [catalog](https://catalog.k0rdent.io/).
>
> ```bash
> # official pattern — registers a ServiceTemplate named <chart>-<version-with-dashes>:
> helm upgrade --install <app> oci://ghcr.io/k0rdent/catalog/charts/kgst \
>   --set "chart=<app>:<version>" -n kcm-system
> ```
>
> All four services here are in the catalog, so each uses the official procedure below:
>
> | Service | chart:version | ServiceTemplate name it creates |
> |---------|---------------|---------------------------------|
> | traefik | `traefik:41.0.2` | `traefik-41-0-2` |
> | keycloak | `keycloakx:7.2.2` | `keycloakx-7-2-2` |
> | jupyterhub | `jupyterhub:4.3.5` | `jupyterhub-4-3-5` |
> | msr | `msr:4.13.6` | `msr-4-13-6` |
>
> The catalog `msr` chart is a thin wrapper around `oci://registry.mirantis.com/harbor/helm/msr`
> (dependency name `msr`) — **MSR 4.x is Harbor**. Because it is a wrapper, every value you set must
> be nested under a top-level `msr:` key, exactly as `traefik:`, `keycloakx:` and `jupyterhub:` are
> in their own MCS files. Its images pull anonymously from `registry.mirantis.com/harbor`, so no
> `imagePullSecrets` are required on the child.
>
> cert-manager is deliberately absent — see [§5.3](#3-cert-manager--not-needed-in-this-stack).
>
> The versioned template name is what each `MultiClusterService` references (`spec.serviceSpec.services[].template`).
> After registering, confirm the exact name with `kubectl get servicetemplate -n kcm-system` and keep the
> MCS in sync. The hand-authored files still in `03-services/servicetemplates/` are now **superseded** by
> the catalog and can be removed.

**Each service is delivered to the child by its own `MultiClusterService` (MCS)** in
[`03-services/multiclusterservices/`](k0rdent/03-services/multiclusterservices/) — one file per service,
applied **one by one** as part of that service's "apply on the child" step below. The MCS runs on the
**management** cluster and selects the child by label.

**Prerequisite — label the child once.** The MCS `clusterSelector` matches labels on the
**`ClusterDeployment`'s `metadata.labels`** (not `spec.config.clusterLabels`). Do this once before any
service MCS; it's idempotent:

```bash
export KUBECONFIG=kubeconfigs/management    # ClusterDeployment / MCS live on the MANAGEMENT cluster
# in the op run shell:                 CHILD_CLUSTER_NAME, CHILD_CLUSTER_GROUP from env.op

kubectl -n kcm-system get clusterdeployment.k0rdent.mirantis.com --show-labels   # check: look for group=$CHILD_CLUSTER_GROUP
kubectl -n kcm-system label clusterdeployment.k0rdent.mirantis.com $CHILD_CLUSTER_NAME \
  group=$CHILD_CLUSTER_GROUP --overwrite                                         # set if missing
```

> Use **either** the MCS **or** the per-cluster `serviceSpec` for a given service — not both, or you'll
> double-manage it.

### 1. Provision Traefik & apply it on the child clusters

#### 1. Register the Traefik ServiceTemplate (official catalog)
```bash
export KUBECONFIG=kubeconfigs/management   # ServiceTemplates live on the MANAGEMENT cluster
# official k0rdent catalog procedure — creates ServiceTemplate 'traefik-41-0-2' in kcm-system:
helm upgrade --install traefik oci://ghcr.io/k0rdent/catalog/charts/kgst \
  --set "chart=traefik:41.0.2" \
  -n kcm-system
kubectl get servicetemplate -n kcm-system | grep traefik   # confirm name = traefik-41-0-2
```

#### 2. Apply Traefik on the child cluster → [`k0rdent/03-services/multiclusterservices/`](k0rdent/03-services/multiclusterservices/)

Push Traefik to the labeled child via its MultiClusterService (applied on the **management** cluster):
```bash
export KUBECONFIG=kubeconfigs/management   # MCS lives on the MANAGEMENT cluster
# in the op run shell:                CHILD_CLUSTER_GROUP from env.op (child already labeled — see prerequisite)
mkdir -p k0rdent/rendered/multiclusterservices
envsubst < k0rdent/03-services/multiclusterservices/traefik.yaml \
  > k0rdent/rendered/multiclusterservices/traefik.yaml
kubectl apply -f k0rdent/rendered/multiclusterservices/traefik.yaml
kubectl describe multiclusterservice.k0rdent.mirantis.com traefik   # matched clusters + service status
```

#### 3. Wildcard TLS (one-time) — one cert for every service

Traefik terminates HTTPS for **all** services with a single wildcard cert `*.${SERVICES_BASE_DOMAIN}`,
loaded as Secret `wildcard-tls` in the `traefik` namespace and set as Traefik's default certificate
(`tlsStore.default`, already wired in the Traefik MCS values) — plus a global HTTP→HTTPS redirect. Get
the cert CA-signed **once**; full flow in [`03-services/tls/NOTES.md`](k0rdent/03-services/tls/NOTES.md):

```bash
# in the op run shell (env.op). The private key goes straight into 1Password
# (vault $WILDCARD_TLS_KEY_VAULT) and is only ever read back into a pipe.
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 \
  | op document create - --vault "$WILDCARD_TLS_KEY_VAULT" \
      --title wildcard-tls-key --file-name wildcard.key
openssl req -new \
  -key <(op document get wildcard-tls-key --vault "$WILDCARD_TLS_KEY_VAULT") \
  -out k0rdent/03-services/tls/wildcard.csr \
  -config <(envsubst < k0rdent/03-services/tls/wildcard-csr.cnf)   # → send wildcard.csr to your CA
# after the CA returns wildcard.crt (full chain):
KUBECONFIG=kubeconfigs/$CHILD_CLUSTER_NAME \
  kubectl create secret tls wildcard-tls \
    --cert=k0rdent/03-services/tls/wildcard.crt \
    --key=<(op document get wildcard-tls-key --vault "$WILDCARD_TLS_KEY_VAULT") -n traefik
```

Every service below (Keycloak, JupyterHub, MSR, …) then serves HTTPS automatically — **no per-service
cert, no ingress `tls:` block**. This works because the Traefik chart starts the websecure entrypoint
with TLS on:

```bash
KUBECONFIG=kubeconfigs/$CHILD_CLUSTER_NAME \
  kubectl -n traefik get ds traefik -o jsonpath='{.spec.template.spec.containers[0].args}' \
  | tr ',' '\n' | grep websecure
# --entryPoints.websecure.address=:8443/tcp
# --entryPoints.websecure.http.tls=true      <- every router on this entrypoint gets the default cert
```

So a service only has to put its router on `websecure` (the
`traefik.ingress.kubernetes.io/router.entrypoints` annotation) and say nothing about TLS at all.

DNS: point each `<svc>.${SERVICES_BASE_DOMAIN}` A record at the shared Traefik IP. **Read it live
rather than copying it** — it is an Octavia LB address and it has already changed once:

```bash
KUBECONFIG=kubeconfigs/$CHILD_CLUSTER_NAME \
  kubectl -n traefik get svc traefik -o jsonpath='{.status.loadBalancer.ingress[0].ip}{"\n"}'
# an Octavia LB address — it has changed at least once, so never hardcode it
```

Inspect the cert in use — subject, SANs, issuer, expiry — rather than trusting a value written here:

```bash
openssl x509 -in k0rdent/03-services/tls/wildcard.crt -noout -subject -issuer -dates
openssl x509 -in k0rdent/03-services/tls/wildcard.crt -noout -text | grep -A1 "Subject Alternative Name"
grep -c "BEGIN CERTIFICATE" k0rdent/03-services/tls/wildcard.crt    # >1 = full chain present
```

Expect `CN=*.${SERVICES_BASE_DOMAIN}`, SANs covering `*.${SERVICES_BASE_DOMAIN}` and the bare domain,
and the full chain (leaf + intermediates). The CA in use here is **publicly trusted**, which is why
nothing in the cluster needs a custom CA bundle to call another service over HTTPS (MSR → Keycloak, in
particular). Note the expiry: nothing renews this automatically.

---

### 2. Provision Keycloak & apply it on the child cluster

Keycloak (identity provider) from the catalog `keycloakx` chart, **exposed through the shared Traefik**
(§1) — HTTPS is served by Traefik's shared **wildcard cert** (§1.3), so no per-service cert here. Admin
credentials and hostname come from `env.op`.

> Prereqs: child labeled (see the §5 prerequisite) and DNS `${KEYCLOAK_FQDN}` → the shared Traefik IP.

#### 1. Register the Keycloak ServiceTemplate (official catalog)
```bash
export KUBECONFIG=kubeconfigs/management   # ServiceTemplates live on the MANAGEMENT cluster
# official k0rdent catalog procedure — creates ServiceTemplate 'keycloakx-7-2-2' in kcm-system:
helm upgrade --install keycloakx oci://ghcr.io/k0rdent/catalog/charts/kgst \
  --set "chart=keycloakx:7.2.2" -n kcm-system
kubectl get servicetemplate -n kcm-system | grep keycloakx   # confirm name = keycloakx-7-2-2
```

#### 2. Apply Keycloak on the child cluster → [`k0rdent/03-services/multiclusterservices/`](k0rdent/03-services/multiclusterservices/)

> TLS is already handled by the shared wildcard cert (§1.3) — nothing Keycloak-specific to do.

The MCS renders `${KEYCLOAK_FQDN}` + `${KEYCLOAK_ADMIN_USER}` + `${KEYCLOAK_ADMIN_PASSWORD}` from `env.op`,
so `envsubst` must run. **Store a strong Keycloak admin password in 1Password and reference it as `KEYCLOAK_ADMIN_PASSWORD` in `env.op` first.**
```bash
export KUBECONFIG=kubeconfigs/management   # MCS lives on the MANAGEMENT cluster
# in the op run shell:                KEYCLOAK_* + CHILD_CLUSTER_GROUP from env.op
# holds secrets: piped, never written to disk
envsubst < k0rdent/03-services/multiclusterservices/keycloak.yaml | kubectl apply -f -
kubectl describe multiclusterservice.k0rdent.mirantis.com keycloak   # matched clusters + service status
```

**Verify (on the child):**
```bash
export KUBECONFIG=kubeconfigs/$CHILD_CLUSTER_NAME
kubectl -n keycloak get pods,ingress
```

#### 3. ⚠️ Keycloak is served under `/auth`

The `keycloakx` chart sets a relative path, so the OIDC endpoints are **not** at the domain root.
Everything that federates to Keycloak has to use the `/auth` form or it gets 404s that look like a
broken client registration:

```bash
curl -so /dev/null -w '%{http_code}\n' https://${KEYCLOAK_FQDN}/realms/master/.well-known/openid-configuration       # 404
curl -so /dev/null -w '%{http_code}\n' https://${KEYCLOAK_FQDN}/auth/realms/master/.well-known/openid-configuration  # 200
```

Hence `KEYCLOAK_ISSUER="https://${KEYCLOAK_FQDN}/auth/realms/${KEYCLOAK_REALM}"` in `env.op`. Admin
console: `https://${KEYCLOAK_FQDN}/auth/admin/` (`KEYCLOAK_ADMIN_USER` / `KEYCLOAK_ADMIN_PASSWORD`).

The discovery document already returns `https://` URLs, which confirms `--proxy-headers=xforwarded`
is doing its job behind Traefik — no `--hostname` pin needed.

#### 4. Realm, groups, users and clients → [`03-services/keycloak/`](03-services/keycloak/)

MSR and JupyterHub don't keep their own user lists — they are OIDC clients of one realm, and access
is granted by **group membership**. The realm is set up **by hand in the Keycloak admin console**;
[`03-services/keycloak/README.md`](03-services/keycloak/README.md) has the click-by-click steps and is
the record of how this one was built. Current state:

| | |
|---|---|
| Realm | `${KEYCLOAK_REALM}` |
| Groups | `students`, `researchers`, `admins` |
| Clients | `jupyterhub` (confidential), `msr` (confidential) |
| Issuer | `${KEYCLOAK_ISSUER}` = `https://${KEYCLOAK_FQDN}/auth/realms/${KEYCLOAK_REALM}` |

| Group | JupyterHub | MSR |
|-------|-----------|-----|
| `${KEYCLOAK_STUDENTS_GROUP}` | can log in (`allowed_groups`) | auto-onboarded as a normal user |
| `${KEYCLOAK_RESEARCHERS_GROUP}` | can log in (`allowed_groups`) | auto-onboarded as a normal user |
| `${KEYCLOAK_ADMINS_GROUP}` | Hub admin (`admin_groups`) | system admin (`oidc_admin_group`) |

`admins` is listed in JupyterHub's `allowed_groups` **as well as** `admin_groups` on purpose:
`allowed_groups` is what gets a user through the door and is matched literally against short group
names, so admin-only membership would be refused.

**Adding a user** touches nothing else in the stack — no manifest edit, no MCS re-apply, no restart.
In the console: **Users → Add user** (username becomes the username inside every service; *Email
verified: ON*) → **Create** → **Credentials → Set password** → **Groups → Join Group**. They show up
in JupyterHub and MSR the first time they log in. Full click-by-click walkthrough, including how to
make someone an admin and how to revoke access, in
[§3 of the Keycloak README](03-services/keycloak/README.md#3-create-the-users).

> ⚠️ **The one step that is easy to miss.** Keycloak 26 ships no `groups` client scope (the stock set
> is `acr address basic email microprofile-jwt offline_access organization phone profile role_list
> roles saml_organization service_account web-origins`) and this realm has none. Without a `groups`
> claim, JupyterHub's `allowed_groups` matches nothing and **denies every login**, and MSR onboards
> everyone as a plain user with no admin. Each client needs a **Group Membership** mapper on its
> dedicated scope, claim name `groups`, **Full group path OFF** — §6 of the Keycloak README.

> Client secrets are **generated by Keycloak**, not chosen: read each one from the client's
> **Credentials** tab, store it in 1Password and reference it in `env.op` as
> `JUPYTERHUB_OIDC_CLIENT_SECRET` / `MSR_OIDC_CLIENT_SECRET`, then re-apply that service's MCS.

---

### 3. cert-manager — not needed in this stack

**Short answer: no, and it is intentionally not deployed.** cert-manager's job is to *issue and renew*
certificates. Nothing in this stack asks anything to issue a certificate:

| Would-be consumer | What it actually does | Needs cert-manager? |
|-------------------|----------------------|---------------------|
| Public HTTPS (all services) | Traefik terminates with one wildcard `wildcard-tls`, obtained once via a CSR your CA signs (§1.3) | **No** — manual CSR, no ACME/Let's Encrypt |
| Keycloak | no cert of its own; Traefik fronts it | No |
| JupyterHub | no cert of its own; `proxy.https` left off | No |
| MSR — public TLS | `expose.tls.enabled: false`; Traefik terminates | No |
| MSR — component mTLS | `internalTLS.enabled: false` (the chart default) | No — and even when enabled the chart's own `certSource: auto` generates them; cert-manager is only one of several options |
| MSR — registry token signing | the chart generates that key pair itself | No |

So cert-manager would install a CRD set and three controllers that nothing consumes. **The
`cert-manager` MCS and ServiceTemplate are not part of the deployment order below**, and
`03-services/multiclusterservices/cert-manager.yaml` is kept only for the day one of these changes.

Reasons you *would* bring it back — none of which apply today:

- you switch the wildcard to **ACME/Let's Encrypt** with DNS-01 instead of a hand-signed CSR (though
  Traefik can do ACME itself, without cert-manager);
- you enable **MSR `internalTLS`** and want cert-manager to issue the component certs rather than the
  chart's self-signed `auto` mode;
- you add a service whose chart requires a cert-manager `Issuer`/`Certificate` (several operators do
  for their admission webhooks).

Note the one real deadline the current approach creates: the wildcard has a fixed expiry and
nothing renews it automatically. Re-run the §1.3 CSR flow and replace the `wildcard-tls` Secret
before then — Traefik picks the new one up live.

---


### 4. Provision JupyterHub & apply it on the child cluster

JupyterHub routes through the **shared Traefik already deployed in §5.1** (child namespace `traefik`,
LoadBalancer IP that `${JUPYTERHUB_FQDN}` resolves to). The official catalog example bundles its own
Traefik, but that would collide with the shared one on `hostPort` 80/443 — so this MCS deploys **only**
JupyterHub and lets the shared Traefik pick up its Ingress.

> Confirm Traefik and the Keycloak realm are up before applying:
> ```bash
> KUBECONFIG=kubeconfigs/$CHILD_CLUSTER_NAME kubectl -n traefik get ds,svc   # EXTERNAL-IP == ${JUPYTERHUB_FQDN} A record
> curl -s "${KEYCLOAK_ISSUER}/.well-known/openid-configuration" | jq -r .issuer   # realm exists (§2.4)
> ```

#### 1. Register the JupyterHub ServiceTemplate (official catalog)
```bash
export KUBECONFIG=kubeconfigs/management   # ServiceTemplates live on the MANAGEMENT cluster
# JupyterHub → creates ServiceTemplate 'jupyterhub-4-3-5' (Traefik already registered in §5.1):
helm upgrade --install jupyterhub oci://ghcr.io/k0rdent/catalog/charts/kgst \
  --set "chart=jupyterhub:4.3.5" -n kcm-system
kubectl get servicetemplate -n kcm-system | grep jupyterhub   # confirm name = jupyterhub-4-3-5
```

#### 2. Apply JupyterHub on the child cluster → [`k0rdent/03-services/multiclusterservices/`](k0rdent/03-services/multiclusterservices/)

Push JupyterHub to the labeled child via its MultiClusterService (applied on the **management** cluster).
The MCS renders the FQDN, the Keycloak endpoints and the OIDC client credentials from `env.op`
(`JUPYTERHUB_FQDN`, `KEYCLOAK_ISSUER`, `JUPYTERHUB_OIDC_CLIENT_ID`/`_SECRET`,
`KEYCLOAK_STUDENTS_GROUP`, `KEYCLOAK_RESEARCHERS_GROUP`, `KEYCLOAK_ADMINS_GROUP`), so `envsubst` must run:
```bash
export KUBECONFIG=kubeconfigs/management   # MCS lives on the MANAGEMENT cluster
# in the op run shell;                child already labeled — see the §5 prerequisite
# holds secrets: piped, never written to disk
envsubst < k0rdent/03-services/multiclusterservices/jupyterhub.yaml | kubectl apply -f -
kubectl describe multiclusterservice.k0rdent.mirantis.com jupyterhub   # matched clusters + service status
```
>
> DNS: the `${JUPYTERHUB_FQDN}` A record must resolve to the shared Traefik ingress IP (§1.3).

#### 3. Secure JupyterHub (Keycloak auth + single entry point)

A default JupyterHub is **wide open**: `DummyAuthenticator` accepts any username/password, and its
`proxy-public` `LoadBalancer` is a second public entry point that bypasses Traefik entirely. The MCS
values fix both — `GenericOAuthenticator` against Keycloak, and `proxy.service.type: ClusterIP`.

> ⚠️ **The MCS values on the child are currently out of date.** The live release only carries
> `ingress`; the auth and ClusterIP values were never applied, so as of now
> `proxy-public` is still a `LoadBalancer` holding its own external IP, and the Hub
> still runs the dummy authenticator. Check before assuming otherwise:
> ```bash
> KUBECONFIG=kubeconfigs/$CHILD_CLUSTER_NAME helm get values jupyterhub -n jupyterhub
> ```
> Re-running the §4.2 apply is what pushes the corrected values through.

Authentication is **Keycloak, not NativeAuthenticator** — that way one account covers JupyterHub,
MSR, and whatever comes next. Access is by group, so this file never changes when people join:

| `env.op` value | Effect |
|--------------|--------|
| `JUPYTERHUB_OIDC_CLIENT_ID` / `_SECRET` | must match the Keycloak client from §2.4 |
| `KEYCLOAK_STUDENTS_GROUP` / `KEYCLOAK_RESEARCHERS_GROUP` | `allowed_groups` — members may log in |
| `KEYCLOAK_ADMINS_GROUP` | `admin_groups` — members are Hub admins (also in `allowed_groups`) |

The redirect URI registered on the Keycloak client is `https://${JUPYTERHUB_FQDN}/hub/oauth_callback`
and the OIDC endpoints come from `${KEYCLOAK_ISSUER}` (remember the `/auth` path, §2.3).

**Verify it's actually secured (on the child):**
```bash
export KUBECONFIG=kubeconfigs/$CHILD_CLUSTER_NAME
# in the op run shell (env.op)
kubectl -n jupyterhub get svc proxy-public -o jsonpath='{.spec.type}{"\n"}'      # -> ClusterIP (no external IP)
curl -Iso /dev/null -w '%{http_code}\n' https://${JUPYTERHUB_FQDN}/hub/login     # -> 200
curl -sv https://${JUPYTERHUB_FQDN}/ 2>&1 | grep -i 'subject:'                   # -> CN=*.${SERVICES_BASE_DOMAIN}
curl -Iso /dev/null -w 'http->%{redirect_url}\n' http://${JUPYTERHUB_FQDN}/      # -> https:// (global redirect)
curl -s https://${JUPYTERHUB_FQDN}/hub/login | grep -o 'Sign in with Keycloak'   # -> the OIDC button is present
```
No `-k` anywhere: the wildcard is publicly trusted, so a cert error is a real failure, not noise.

---

### 5. Provision MSR (Mirantis Secure Registry 4.x — Harbor)  → [`03-services/multiclusterservices/msr.yaml`](03-services/multiclusterservices/msr.yaml)

Order: **Traefik + wildcard TLS (§1.3) → Keycloak realm bootstrapped (§2.4) → MSR.** No cert-manager
(§5.3). MSR is the last service because it depends on both of the others.

#### What the MCS values do

MSR is Harbor, and Harbor's defaults are wrong for this stack in three ways. Each is fixed in the
MCS, not by anything applied by hand afterwards:

| Harbor default | Problem here | What the MCS sets |
|----------------|--------------|-------------------|
| ships its own `nginx` reverse proxy + a `harbor` Service | a second proxy and a second entry point in front of Traefik | `expose.type: ingress` — the chart's own comment on the `nginx:` block is *"If service exposed via 'ingress', the Nginx will not be used"*, so no nginx Deployment and no extra Service render at all. Only `core`, `portal`, `registry`, `jobservice` (Deployments) + `database`, `redis`, `trivy` (StatefulSets) + one Ingress. |
| `expose.tls.certSource: auto` — self-signs its own cert | a second, untrusted certificate alongside the wildcard | `expose.tls.enabled: false` + the `websecure` entrypoint annotation → Traefik terminates with the shared `wildcard-tls`. `externalURL` stays `https://` so MSR still emits correct docker/token URLs. |
| `auth_mode: db_auth` — its own local user database | a separate user list to maintain | `core.configureUserSettings` → `auth_mode: oidc_auth` against Keycloak |

There is no `auth_mode` helm value in the chart. `core.configureUserSettings` is a JSON string the
chart base64-encodes into the core Secret as `CONFIG_OVERWRITE_JSON`, which MSR applies on every core
start — that is the declarative way to do it. Two consequences worth knowing:

- Those settings become **read-only in the MSR UI**. Intentional: the MCS file owns them.
- `auth_mode` can only be switched to `oidc_auth` **while no local users exist besides `admin`** —
  so it has to be right on the first install. It is, because the `msr` namespace does not exist yet.

The OIDC block points at `${KEYCLOAK_ISSUER}` (with the `/auth` path, §2.3), maps
`preferred_username` → MSR username and the `groups` claim → MSR roles, includes `offline_access`
(MSR needs a refresh token), and keeps `oidc_verify_cert: true` — safe because the wildcard's issuer
is publicly trusted, so no CA bundle needs injecting into the MSR containers.

#### Apply

```bash
# in the op run shell (env.op)
```

1. Register the MSR ServiceTemplate on the management cluster:
   ```bash
   export KUBECONFIG=kubeconfigs/management   # ServiceTemplates live on the MANAGEMENT cluster
   helm upgrade --install msr oci://ghcr.io/k0rdent/catalog/charts/kgst \
     --set "chart=msr:${MSR_CHART_VERSION}" -n kcm-system
   kubectl get servicetemplate -n kcm-system | grep msr   # confirm name = msr-4-13-6
   ```
2. Confirm the prerequisites are actually in place — MSR will come up broken, not fail, if they aren't:
   ```bash
   KUBECONFIG=kubeconfigs/$CHILD_CLUSTER_NAME kubectl -n traefik get ds traefik secret/wildcard-tls
   curl -s "${KEYCLOAK_ISSUER}/.well-known/openid-configuration" | jq -r .issuer   # == ${KEYCLOAK_ISSUER}
   dig +short ${MSR_FQDN}    # == the Traefik LB IP
   ```
3. Apply MSR on the child via its MultiClusterService (on the **management** cluster):
   ```bash
   export KUBECONFIG=kubeconfigs/management   # MCS lives on the MANAGEMENT cluster
   # holds MSR_ADMIN_PASSWORD, MSR_SECRET_KEY and the OIDC client secret: piped, never written to disk
   envsubst < k0rdent/03-services/multiclusterservices/msr.yaml | kubectl apply -f -
   kubectl describe multiclusterservice.k0rdent.mirantis.com msr   # matched clusters + service status
   ```

Nothing else. No IngressRoute, no TLS Secret, no cert-manager — the chart's own Ingress and Traefik's
default certificate cover it. `03-services/child-glue/ingressroute-msr.yaml` is superseded and marked
as such; applying it would give Traefik a second, path-blind router for the same host.

#### Verify & access MSR

```bash
# in the op run shell (env.op)
export KUBECONFIG=kubeconfigs/$CHILD_CLUSTER_NAME

kubectl -n $MSR_NAMESPACE get pods,ingress,pvc
kubectl -n $MSR_NAMESPACE get svc | grep -Ei 'nginx|LoadBalancer'   # -> no output: no own proxy, no own LB
curl -sv https://${MSR_FQDN}/ 2>&1 | grep -i 'subject:'             # -> CN=*.${SERVICES_BASE_DOMAIN}
curl -s https://${MSR_FQDN}/api/v2.0/systeminfo | jq '{auth_mode, harbor_version}'   # -> "oidc_auth"
```

**Logging in.** Browser: `https://${MSR_FQDN}` → *LOGIN VIA OIDC PROVIDER* → Keycloak. Members of
`${KEYCLOAK_ADMINS_GROUP}` land as system admins; members of `${KEYCLOAK_STUDENTS_GROUP}` or
`${KEYCLOAK_RESEARCHERS_GROUP}` are onboarded
as normal users automatically. The local `admin` / `${MSR_ADMIN_PASSWORD}` account still works at
`https://${MSR_FQDN}/account/sign-in` as break-glass when Keycloak is unavailable.

**Docker/Helm CLI under OIDC.** `docker login` cannot follow an OIDC redirect, so the Keycloak
password does **not** work at the CLI. Each user logs in via the browser once, opens their MSR user
profile and copies the generated **CLI secret**:

```bash
docker login ${MSR_FQDN} -u <keycloak-username> -p <CLI secret from the MSR profile page>
docker pull hello-world && docker tag hello-world ${MSR_FQDN}/test/hello-world
docker push ${MSR_FQDN}/test/hello-world      # requires a 'test' project to exist in MSR first
```

No `--insecure-registry` and no CA install: the wildcard is CA-signed and publicly trusted.

**Storage.** `registry` (50Gi) and `database` (10Gi) are on `csi-cinder-sc-retain` so a release
removal doesn't destroy the images; `jobservice`, `redis` and `trivy` are on
`csi-cinder-sc-delete`. Note `csi-cinder-sc-retain` has `allowVolumeExpansion: false` — size the
registry volume for the whole PoC up front, because growing it later means a migration.

---

## 6. Troubleshooting

| Symptom | Likely cause | Check |
|---------|--------------|-------|
| `Management` never Ready | pull-secret/license missing | `kubectl -n kcm-system get pods`, describe failing pods |
| Credential not ready | `identityRef.name` ≠ Secret name; wrong namespace | `kubectl -n kcm-system describe credential …` |
| ClusterDeployment stuck | OpenStack quota / flavor / network / creds | `clusterctl describe cluster <name> -n kcm-system --show-conditions all` |
| Child pods `ImagePullBackOff` | child egress / registry auth | check child node egress + MSR pull-secret |
| Child can't resolve DNS | OpenStack subnet DNS not applied to child | inspect child subnet `dns_nameservers`; set resolvers if needed |
| TLS cert errors (any service) | wrong SAN/CN, chain missing, or Traefik not reloaded | verify `wildcard-tls` in `traefik` ns is `*.${SERVICES_BASE_DOMAIN}` incl. full chain; `curl -v https://<svc>.${SERVICES_BASE_DOMAIN}` |
| A service answers on its own external IP | its chart still defaults to `LoadBalancer`/its own proxy | `kubectl get svc -A --field-selector spec.type=LoadBalancer` — only `traefik` should be listed |
| Any Keycloak endpoint 404s | the `/auth` relative path was omitted | issuer must be `https://${KEYCLOAK_FQDN}/auth/realms/<realm>`; check with `curl .../.well-known/openid-configuration` |
| JupyterHub denies every OIDC login | no `groups` claim, so `allowed_groups` matches nothing | add the Group Membership mapper to the client with **Add to userinfo ON** (Keycloak README §6); check with **Client scopes → Evaluate** |
| Hub pod `CrashLoopBackOff` with `ValueError: ... requires GenericOAuthenticator.manage_groups to also be set` | `allowed_groups` / `admin_groups` / `auth_state_groups_key` set without `manage_groups` | set `manage_groups: true` — oauthenticator ≥17 refuses to start otherwise, and `check_allowed()` skips the group test without it |
| Hub logs `claim_groups_key is deprecated since OAuthenticator 17.0` | using the pre-17 spelling | harmless, but use `auth_state_groups_key: oauth_user.groups` instead |
| MSR onboards users but nobody is admin | same missing `groups` claim, or `oidc_admin_group` ≠ the Keycloak group name | compare `KEYCLOAK_ADMINS_GROUP` against the group in the token (`full.path=false` → short names) |
| MSR OIDC redirect fails | redirect URI not registered on the Keycloak client | must be exactly `https://${MSR_FQDN}/c/oidc/callback` |
| `docker login` to MSR rejects the Keycloak password | expected under OIDC — the CLI can't redirect | use the CLI secret from the user's MSR profile page |
| MSR settings can't be edited in the UI | `CONFIG_OVERWRITE_JSON` makes them read-only by design | change `core.configureUserSettings` in the MCS and re-apply |

---

## 7. Teardown (reverse order)

```bash
# services first (remove from serviceSpec), then child, then manager
kubectl -n kcm-system delete clusterdeployment.k0rdent.mirantis.com <name>
kubectl delete management.k0rdent kcm
helm uninstall kcm -n kcm-system
kubectl delete ns kcm-system
```

---

## 8. Open items

Resolved:
- [x] **MSR + Traefik helm chart coordinates.** Traefik `traefik:41.0.2`; MSR `msr:4.13.6` from the
      k0rdent catalog, wrapping `oci://registry.mirantis.com/harbor/helm/msr` — values nest under `msr:`.
- [x] **Is cert-manager a hard MSR dependency?** No, and nothing else in the stack needs it either —
      see [§5.3](#3-cert-manager--not-needed-in-this-stack). It is out of the deployment order.
- [x] **Registry pull-secret for MSR images.** Not needed: `registry.mirantis.com/harbor` serves the
      MSR component images anonymously (verified against `harbor-core:v4.13.6`).
- [x] **Final MSR FQDN + extra SANs.** `${MSR_FQDN}`, already covered by the
      `*.${SERVICES_BASE_DOMAIN}` wildcard. No extra SANs — every service is a single label under the
      base domain, which is exactly what a wildcard covers.
- [x] **OpenStack cluster template version.** Recorded in `env.op` as `OPENSTACK_CLUSTER_TEMPLATE`.

Still open:
- [ ] Registry pull-secret + license mechanism for **k0rdent Enterprise itself** (Step 1) — separate
      from the MSR images above.
- [ ] Re-apply the JupyterHub MCS: the live release is missing the auth and `ClusterIP` values, so
      `proxy-public` is still a `LoadBalancer` and the Hub still uses the dummy authenticator (§5.4.3).
- [ ] Keycloak is on a single-replica H2 file DB. Move to PostgreSQL before it carries real users or
      federates AD.
- [ ] The wildcard has a fixed expiry and nothing renews it (check with `openssl x509 -noout -dates`).
      Re-run the §1.3 CSR flow before then.
