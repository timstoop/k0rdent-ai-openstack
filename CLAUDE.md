# CLAUDE.md - Project Guide

## Project Overview

Deployment tool for Kubernetes clusters (MKE4K or k0s) on OpenStack infrastructure. Single entry point `xctl.py` (Python) orchestrates OpenTofu provisioning + cluster deployment + post-install configuration (CCM/CSI).

## Tooling

- **Python 3.12+** managed via **uv** (package manager + venv)
- Virtual environment: `.venv/` (created by `uv sync`)
- Dependencies in `pyproject.toml`, locked in `uv.lock`
- No runtime dependencies (standard library only)
- Run commands: `uv run xctl.py <command>`

## Architecture

```
env.op            → settings + op:// secret references, resolved by `op run` into the environment
terraform.tfvars  → OpenTofu (main.tf) → OpenStack resources
                                         → outputs k0sctl_yaml / mkectl_yaml / ccm_cloud_conf (no secrets)
                                         ↓
xctl.py → k0sctl apply / mkectl apply   → Kubernetes cluster
        → Helm install CCM/CSI          → OpenStack cloud integration
        → kubeconfig generation          → Cluster access
```

Two cluster types: `mke4k` (Mirantis enterprise K8s) and `k0s` (lightweight K8s). Selected via `cluster_type` in `terraform.tfvars`.

## Key Files

| File | Purpose |
|------|---------|
| `xctl.py` | Main orchestration script (Python) — all deploy/destroy/utility commands |
| `pyproject.toml` | Python project config (dependencies, scripts entry point) |
| `env.op` | Settings and `op://` secret references (gitignored) |
| `env.op.example` | Template for `env.op` (safe to commit) |
| `docs/secrets.md` | How secrets reach xctl, tofu and Phase 2 without touching disk |
| `main.tf` | OpenTofu config: networking, security groups, instances, LB, keypair, rendered configs |
| `variables.tf` | All OpenTofu variable definitions with validation |
| `outputs.tf` | OpenTofu outputs (IPs, SSH commands, cluster info) |
| `terraform.tfvars` | User configuration (cluster type, counts, flavors, network) |
| `artifacts/k0sctl.yaml.tpl` | k0s cluster config template (includes Helm charts for CCM/CSI) |
| `artifacts/mkectl.yaml.tpl` | MKE4K cluster config template |
| `artifacts/cloud-init.yaml.tpl` | Node initialization template |
| `artifacts/cloud.conf.tpl` | CCM/CSI cloud.conf, credential lines as placeholders filled by xctl |
| `artifacts/values-openstack-ccm.yaml` | Helm values for OpenStack CCM |
| `artifacts/values-openstack-csi.yaml` | Helm values for OpenStack Cinder CSI |
| `manifests/` | Generated Kubernetes manifests (gitignored) |

## Generated Files (gitignored)

`kubeconfig`, `k0sctl.yaml`, `mkectl.yaml`, `*.logs`, `terraform.tfstate`, `terraform.tfvars`, `env.op`, `manifests/secret-*.yaml`, `.venv/`

`uv.lock` and `.terraform.lock.hcl` are intentionally committed (reproducible installs + pinned provider versions). Copy `terraform.tfvars.example` → `terraform.tfvars` to configure.

## Resource Naming Convention

`${resource_prefix}-${cluster_name}-${resource_type}` (e.g., `<prefix>-<cluster>-controller-1`)

## xctl.py Commands

| Command | What it does |
|---------|-------------|
| `deploy_all` | Full pipeline: checks → infra → cluster → kubeconfig → verify → CCM/CSI → cleanup IPs → show access |
| `destroy_all` | `tofu destroy` + remove all generated files |
| `check_prerequisites` | Validates tools (tofu, k0sctl/mkectl), env vars, SSH agent, OpenStack credentials, infra state |
| `deploy_infra` | `tofu init/plan/apply` |
| `deploy_k8s` | Runs `k0sctl apply` or `mkectl apply` based on cluster_type |
| `setup_kubeconfig` | Generates kubeconfig (different logic per cluster type) |
| `deploy_ccm` | Deploys OpenStack CCM + Cinder CSI via Helm (MKE4K only, k0s uses embedded Helm) |
| `verify_cluster` | kubectl checks for node readiness |
| `remove_floating_ips` | tofu-targeted removal of floating IPs post-deploy |
| `cluster_access` | Displays MKE4K admin/Grafana/MinIO credentials |

## OpenTofu Infrastructure

- **Networking**: Private network + subnet (10.0.1.0/24), router to external network, optional existing network reuse
- **Security groups**: k8s_secgroup (API 6443, SSH 22, join 9443, Konnectivity 8132, kubelet 10250, VXLAN 8472, etcd 2379-2380, 80/443, MKE ingress 33001), all from the node subnet only (`local.node_cidr`, the existing subnet's CIDR when reusing a network); load-balanced traffic arrives from the Octavia amphora in that subnet. No NodePort rule. SSH and 6443 open wider only when nodes are reached directly on floating IPs. Plus bastion_secgroup
- **Compute**: Controllers (1-3), Workers (0-10), optional Bastion host. Boot from volume (Cinder)
- **Load Balancer**: Octavia LB with listeners for API (6443), Konnectivity (8132, k0s only), Ingress (443→33001, MKE4K only), Join API (9443)
- **Floating IPs**: Optional per node type + LB. Removed post-deployment to reduce costs
- **SSH**: public keys from `ssh_authorized_keys`; the private key stays in an SSH agent (no key file)

## Development Notes

- OpenTofu >= 1.7 required, uses the OpenStack provider only
- Templates use `templatefile()` with conditional blocks for cluster type differentiation
- k0s CCM/CSI deployed via embedded Helm charts in k0sctl.yaml; MKE4K deploys them separately via xctl.py
- OpenStack application credential (not user credentials) used for CCM/CSI, from env CLOUD_APP_CREDENTIAL_ID/SECRET, applied through stdin
- Custom CA support for OpenStack endpoints with self-signed certificates
- Calico CNI with VXLAN mode, MTU 1450 (OpenStack encapsulation overhead)
- Future plan: convert xctl.py to an MCP server (each command becomes an MCP tool)

## Common Commands

```bash
# First time setup
cp env.op.example env.op                   # Then edit: settings as values, secrets as op:// refs
cp terraform.tfvars.example terraform.tfvars  # Then edit for your environment
uv sync                                    # Create venv and install dependencies

# Usage (each command under: op run --env-file=env.op -- ...)
uv run xctl.py deploy_all      # Full deployment
uv run xctl.py destroy_all     # Full teardown
uv run xctl.py cluster_access  # Show access credentials (MKE4K)
uv run xctl.py verify_cluster  # Check cluster health
```

## Important Constraints

- Never write a secret to disk: secrets come from the environment (`op run`), see `docs/secrets.md`
- Never commit `env.op`, `terraform.tfvars`, `kubeconfig`, `*.tfstate`
- `controller_count` validated: 1-3 only
- `worker_count` validated: 0-10 only
- MKE4K requires mkectl >= v4.1.1
- Load balancer only created when `load_balancer_enabled = true` AND `controller_count > 1`
