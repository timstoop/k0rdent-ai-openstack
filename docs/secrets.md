# Secrets

No secret in this repository is written to a file, a rendered config or tofu
state. Secrets live in a password manager and reach the tools as environment
variables, only for the duration of one command.

| Secret | Variable | Used by |
|--------|----------|---------|
| Your own OpenStack project login | `IDENTITY_OS_USERNAME`, `IDENTITY_OS_PASSWORD` (plus `IDENTITY_OS_USER_DOMAIN_NAME`, `IDENTITY_OS_PROJECT_ID`) | tofu/0-identity |
| Secrets for the two application credentials | `TF_VAR_tofu_appcred_secret`, `TF_VAR_ccm_appcred_secret` | tofu/0-identity (write-only) |
| OpenStack login (application credential) | `OS_APPLICATION_CREDENTIAL_ID`, `OS_APPLICATION_CREDENTIAL_SECRET` | tofu |
| Application credential for the CCM, Cinder CSI and k0rdent child clusters | `CCM_APP_CREDENTIAL_ID`, `CCM_APP_CREDENTIAL_SECRET` | `task addons:secret`, `task addons:k0rdent` |
| SSH private key for the nodes | `SSH_DEPLOY_KEY`, or your SSH agent | mkectl |
| MKE 4 admin password | `MKE_ADMIN_PASSWORD` | `task cluster:apply` |
| Cluster-admin kubeconfig | 1Password document `KUBECONFIG_OP_ITEM`, or `KUBECONFIG` | kubectl, tofu/3-addons |
| tofu state passphrase | `TF_ENCRYPTION` | tofu |

Site settings (network names, flavors, image ID, name prefix) are not secret,
but they identify the site. In a public repository they go into the password
manager as well, so `.env.op` holds only references.

## With 1Password

Copy `.env.op.example` to `.env.op` (gitignored) and point every value at a
field in 1Password, `op://<vault>/<item>/<field>`. A vault whose name contains a
slash is referenced by its ID. The Taskfile runs each task under
`op run --env-file=.env.op`, which resolves the references in memory. With
more than one 1Password account signed in, set `OP_ACCOUNT` (for example in a
gitignored `.envrc` for direnv).

The items to create:

- **Your project login** (category Login, fields `username`, `password`).
- **tofu application credential** and **CCM application credential**
  (category API Credential, fields `username` and `credential`). Fill
  `credential` with a random secret and leave `username` empty:
  `task identity:apply` writes the credential ID there. See "Application
  credentials" below.
- **SSH key** (category SSH Key). `op item create --category ssh
  --ssh-generate-key ed25519 --title <name> --vault <vault>` generates it in
  1Password; its `public key` field becomes the Nova keypair.
- **MKE admin** (category Password, a generated password).
- **settings** (one text field per `TF_VAR_*` line in `.env.op.example`).

`task cluster:apply` stores the cluster-admin kubeconfig that mkectl writes as
the 1Password document named in `KUBECONFIG_OP_ITEM`, and removes the local
file. Later tasks copy it into a private temporary directory for the length of
one command (`scripts/with-kubeconfig.sh`).

## Without 1Password

Export the same variables in your shell from your own secret store, for
example with `pass`:

```bash
export OS_APPLICATION_CREDENTIAL_SECRET="$(pass show openstack/tofu-app-credential)"
```

and the settings with `export TF_VAR_...=...`. With no `.env.op` present, the
Taskfile runs every command directly in that environment. Leave
`KUBECONFIG_OP_ITEM` unset: `task cluster:apply` then leaves the kubeconfig in
`~/.mke/mke.kubeconf`; move it to your secret store and point `KUBECONFIG` at
it while you work. Keep real secret values out of files, including a sourced
`.env`.

## Application credentials

`tofu/0-identity` creates both, `<name prefix>-tofu` and `<name prefix>-ccm`,
restricted, with the roles `member` and `load-balancer_member` and the expiry
in `variables.tf`. It logs in with your own project login
(`scripts/identity-env.sh` maps the `IDENTITY_OS_*` variables to a password
login): a restricted application credential cannot create other
credentials.

The secrets are generated in the password manager first and reach tofu as
ephemeral variables, which feed the write-only `secret_wo` attribute. They are
not stored in tofu state or in the plan file. After the apply,
`scripts/appcred-ids-to-op.sh` writes each credential ID into the `username`
field of its item (`APPCRED_OP_VAULT`, `TOFU_APPCRED_OP_ITEM`,
`CCM_APPCRED_OP_ITEM`).

```bash
task identity:plan
task identity:apply
```

- Your login needs the `load-balancer_member` role in the project: tofu and
  the CCM both manage Octavia load balancers.
- To rotate a secret, change it in the password manager and raise
  `secret_version`. Both credentials are then replaced and get new IDs, which
  the apply writes back.

The CCM credential goes into the cluster as `kube-system/openstack-cloud-config`
(`task addons:secret`), filled into the cloud.conf from tofu/1-infra in memory
and sent to `kubectl apply -f -` on stdin. `task addons:k0rdent` puts the
same credential into a `clouds.yaml` Secret in `k0rdent` (MKE 4's k0rdent namespace), also on stdin,
for the k0rdent Credential `openstack-cluster-identity-cred`: k0rdent creates
the child clusters' servers with it and copies it into each child's
cloud.conf.

## SSH key

tofu receives only the public key (`TF_VAR_ssh_public_key`), registered as the
Nova keypair. The private key stays in 1Password or your SSH agent. With
`SSH_DEPLOY_KEY` set, the scripts start a private ssh-agent holding only that
key for one hour and stop it when they exit; otherwise they use the agent in
`SSH_AUTH_SOCK`. When the nodes are reachable only through a jump host, set
`TF_VAR_ssh_bastion_address` and `TF_VAR_ssh_bastion_user`; the agent must
also hold a key for that host.

## MKE 4 admin password

`task cluster:apply` passes `MKE_ADMIN_PASSWORD` to `mkectl apply
--admin-password`. Generate it in the password manager before the first
install. mkectl takes it as a command-line flag, so it is visible to local
processes on your machine for the length of the apply.

## tofu state encryption

tofu state holds resource attributes and outputs, no secrets, but it does hold
site details. OpenTofu encrypts state and plan files when `TF_ENCRYPTION` is
set. Keep the passphrase in the password manager and render the setting into
the environment, never into a file. A template, `tf-encryption.tpl`:

```hcl
key_provider "pbkdf2" "main" {
  passphrase = "{{ op://<vault>/tofu-state/password }}"
}
method "aes_gcm" "main" {
  keys = key_provider.pbkdf2.main
}
state {
  method   = method.aes_gcm.main
  enforced = true
}
plan {
  method   = method.aes_gcm.main
  enforced = true
}
```

```bash
export TF_ENCRYPTION="$(op inject -i tf-encryption.tpl)"
```

Each phase keeps its own local state in its directory (`tofu/1-infra`,
`tofu/3-addons`).

## DNS for the OpenStack endpoints

If an OpenStack API hostname (for example Cinder or Designate) does not
resolve from your machine, add it to `/etc/hosts` rather than changing your
DNS setup:

```text
<api ip>  cinder.example.org designate.example.org
```
