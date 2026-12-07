# Secrets

No secret in this repository is written to a file, a rendered config or tofu
state. Secrets live in a password manager and reach the tools as environment
variables, only for the duration of one command.

| Secret | Variable | Used by |
|--------|----------|---------|
| OpenStack login (application credential) | `OS_APPLICATION_CREDENTIAL_ID`, `OS_APPLICATION_CREDENTIAL_SECRET` | tofu |
| Application credential for the CCM and Cinder CSI | `CCM_APP_CREDENTIAL_ID`, `CCM_APP_CREDENTIAL_SECRET` | `task addons:secret` |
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

- **tofu application credential** (fields `auth url`, `username` = credential
  ID, `credential` = secret).
- **CCM application credential** (fields `username`, `credential`).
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

Create both in Horizon (Identity > Application Credentials) or with the
openstack CLI, logged in with your own project login:

```bash
openstack application credential create --role member --role load-balancer_member \
  --expiration 2027-01-15T00:00:00 <name>
```

- The login needs the `load-balancer_member` role in the project: tofu and
  the CCM both manage Octavia load balancers.
- Set an expiry that covers the work, no later than needed.
- Create them restricted (the default). A restricted credential cannot create
  other credentials, which is what you want here.
- Copy the secret straight into the password manager. OpenStack shows it once.

The CCM credential goes into the cluster as `kube-system/openstack-cloud-config`
(`task addons:secret`), filled into the cloud.conf from tofu/1-infra in memory
and sent to `kubectl apply -f -` on stdin.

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
