# Secrets

No secret in this repository is ever written to disk: not in a file, not in a
generated manifest, not in tofu state. Secrets live in a password manager and
reach the tools as environment variables, only for the duration of a command.

| Secret | Variable | Used by |
|--------|----------|---------|
| OpenStack login | `OS_PASSWORD` (or `OS_APPLICATION_CREDENTIAL_*`) | tofu, openstack CLI |
| Application credential for the CCM and Cinder CSI | `CLOUD_APP_CREDENTIAL_ID`, `CLOUD_APP_CREDENTIAL_SECRET` | xctl (cloud-config Secret) |
| SSH private key for the nodes | SSH agent, or `SSH_DEPLOY_KEY` | k0sctl, mkectl |
| MKE4 OIDC client secret | `OIDC_CLIENT_SECRET` | xctl (mkectl config) |
| Phase 2 secrets (registry token, Keycloak, JupyterHub, MSR) | see `env.op.example` | `envsubst` in `k0rdent/` |
| tofu state passphrase | `TF_ENCRYPTION` | tofu |

## With 1Password

`env.op` (gitignored, copied from `env.op.example`) holds plain settings as
values and every secret as a reference, `op://<vault>/<item>/<field>`. `op run`
resolves the references in memory and starts the command with them in its
environment:

```bash
op run --env-file=env.op -- uv run xctl.py deploy_all
op run --env-file=env.op -- tofu plan
op run --env-file=env.op -- bash          # a shell for the openstack CLI and Phase 2
```

Inside that shell `op run` masks secret values in the output. Lines in `env.op`
are `KEY=value` without an `export` prefix; `${VAR}` refers to an earlier line.

## Without 1Password

Export the same variables in your shell from your own secret store, for
example:

```bash
export OS_PASSWORD="$(pass show openstack/password)"
export CLOUD_APP_CREDENTIAL_ID=... CLOUD_APP_CREDENTIAL_SECRET="$(pass show openstack/ccm-secret)"
```

and the plain settings from `env.op.example` with `export` in front. Keep real
secret values out of files, including a sourced `.env`.

## SSH key

tofu only receives public keys (`ssh_authorized_keys` in `terraform.tfvars`).
The first key is also registered as the OpenStack keypair. The private key
stays in an SSH agent, which k0sctl and mkectl use; the generated
`k0sctl.yaml` and `mkectl.yaml` contain no key path.

Two ways to provide the private key:

- **An agent you already run**: the 1Password SSH agent, a YubiKey, or
  `ssh-agent`. xctl uses the agent in `SSH_AUTH_SOCK` and checks that it
  holds keys. An agent that offers many keys can hit the server's
  `MaxAuthTries`; the next option avoids that.
- **`SSH_DEPLOY_KEY`**: set it in `env.op` to the private key reference, for
  example `op://<vault>/<ssh key item>/private key?ssh-format=openssh`. xctl
  then starts its own agent with only that key, for one hour, and stops it
  when it exits.

To create the key in 1Password:
`op item create --category ssh --ssh-generate-key ed25519 --title <name> --vault <vault>`.
Copy its public key (`op read "op://<vault>/<name>/public key"`) into
`ssh_authorized_keys`.

## Application credential for the CCM and CSI

The OpenStack cloud controller manager and the Cinder CSI driver authenticate
with an application credential. Create it yourself in Horizon (Identity >
Application Credentials) or with
`openstack application credential create --expiration <date> <name>`, logged
in with your project login:

- Set an expiry date that covers the PoC.
- Leave it unrestricted only if you need it to create other credentials: an
  application credential created with restrictions cannot create another one.
- The CCM manages Octavia load balancers, so the login needs the
  `load-balancer_member` role in the project.

Store the ID and secret in 1Password and reference them as
`CLOUD_APP_CREDENTIAL_ID` and `CLOUD_APP_CREDENTIAL_SECRET`. xctl fills them
into the cloud.conf from the tofu output `ccm_cloud_conf` and applies the
Secret (`kube-system/cloud-config` for k0s, `kube-system/openstack-cloud-config`
for MKE4K) through `kubectl apply -f -`.

## tofu state encryption

tofu state holds the outputs and resource attributes of the deployment.
OpenTofu encrypts state and plan files when `TF_ENCRYPTION` is set; Terraform
cannot. Keep the passphrase in 1Password and render the setting into the
environment, never into a file. A template, `tf-encryption.tpl`:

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

State that already exists unencrypted needs a one-time migration with a
`method "unencrypted"` fallback; see the
[OpenTofu state encryption docs](https://opentofu.org/docs/language/state/encryption/).

## DNS for the OpenStack endpoints

If the OpenStack API hostnames (Keystone, Nova, Octavia, Cinder) do not resolve
from your machine, add them to `/etc/hosts` instead of changing your DNS
setup:

```text
<api ip>  keystone.example.org nova.example.org octavia.example.org cinder.example.org
```
