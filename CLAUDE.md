# CLAUDE.md - Project Guide

## Project overview

Builds a k0rdent Enterprise management cluster (MKE 4) on OpenStack, then child
clusters and services from it, in phases. README.md describes the phases and
how to run them; docs/secrets.md describes how secrets and site settings reach
the tools.

## Layout

| Path | Purpose |
|------|---------|
| `Taskfile.yml` | Entry point: one task per phase step (`task --list`) |
| `tofu/0-identity/` | Phase 0: the tofu and CCM application credentials, created with the user's own password login (`scripts/identity-env.sh`); secrets are write-only (`secret_wo`), generated in 1Password, never in state |
| `tofu/1-infra/` | Phase 1: nodes, security group, Octavia load balancer (openstack provider only); renders the mkectl config and the CCM cloud.conf as outputs, without secrets |
| `tofu/3-addons/` | Phase 3: OpenStack CCM and Cinder CSI (helm provider), separate state |
| `scripts/` | Phase 2 (`cluster-apply.sh`), the cloud-config Secret, kubeconfig and SSH-agent helpers, checks |
| `k0rdent/` | Manifests for phases 4-5, from the earlier layout, not yet reworked |
| `.env.op.example` | Every setting and secret as an environment variable; copy to `.env.op` |

## Rules

- No secret in a file, a rendered config or tofu state. Secrets come from the
  environment (`op run --env-file=.env.op`, or exported by the user).
- No site-specific values in committed files: the repository is public. Site
  settings are `TF_VAR_*` variables without defaults, set from `.env.op`.
- No `*.tfvars` files and no `local_file` resources.
- The Kubernetes and helm providers never share a state with the root that
  creates the cluster.
- Security group: ingress only from the node subnet; no floating IPs on nodes.

## Checks

```bash
tofu -chdir=tofu/0-identity validate
tofu -chdir=tofu/1-infra validate
tofu -chdir=tofu/3-addons validate
shellcheck -x scripts/*.sh
```
