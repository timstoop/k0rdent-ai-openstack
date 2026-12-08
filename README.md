# k0rdent Enterprise on OpenStack

This repository builds a k0rdent Enterprise management cluster ("mothership")
on OpenStack, and from it the child clusters and services. Each phase is a
separate step with its own tofu state, run through a Taskfile.

| Phase | What it builds | How |
|-------|----------------|-----|
| 0. Identity | The two application credentials the later phases log in with, secrets generated in 1Password | `tofu/0-identity` |
| 1. Infrastructure | Nodes (boot volumes, created by Nova from the image), a security group, an Octavia load balancer for the API, join API and ingress | `tofu/1-infra` |
| 2. Cluster | MKE 4 on those nodes, which includes k0rdent Enterprise | `mkectl apply` (`scripts/cluster-apply.sh`) |
| 3. Add-ons | OpenStack cloud controller manager (LoadBalancer Services), Cinder CSI (default StorageClass), and the OpenStack Credential k0rdent uses for child clusters | `tofu/3-addons`, `k0rdent/openstack` |
| 4. Child clusters | Clusters created by k0rdent from the OpenStack templates | not yet in this layout |
| 5. Services | MSR and the other services on the child clusters | not yet in this layout |

`k0rdent/openstack` holds the phase 3 Credential. The other manifests in
`k0rdent/` (credentials, child cluster, services) come from the earlier layout of this repository and are reworked when phases 4 and 5
move into it. That earlier layout (a single tofu root driven by `xctl.py`)
stays available as the git tag `wassim-layout`.

## Requirements

- OpenStack project with Octavia, an existing network and subnet for the
  nodes, and a jump host (or other route) into that subnet.
- An Ubuntu 24.04 image.
- Quota for the nodes. The defaults are 3 controllers and 3 workers; the MKE 4
  minimum is 4 vCPU / 16 GB RAM for a controller and 2 vCPU / 8 GB RAM for a
  worker, and the workers later also run the hosted control planes of child
  clusters.
- Tools: [OpenTofu](https://opentofu.org) >= 1.8, [Task](https://taskfile.dev),
  `mkectl` (the version matching the MKE 4 release, see below), `kubectl`,
  `envsubst` (gettext), `curl`, `jq`, an SSH client. Optional: the 1Password CLI
  `op`.

### mkectl

Each mkectl version belongs to one MKE 4 release. Check the latest release in
the [MKE 4 release notes](https://docs.mirantis.com/mke4k/latest/release-notes/)
and install the matching mkectl, for example on Linux:

```bash
curl -fsSLO https://packages.mirantis.com/caas/mkectl_v4.2.2_linux_x86_64.tar.gz
curl -fsSLO https://packages.mirantis.com/caas/mkectl_v4.2.2_checksums.txt
grep linux_x86_64 mkectl_v4.2.2_checksums.txt | sha256sum -c -
tar -xzf mkectl_v4.2.2_linux_x86_64.tar.gz && sudo install mkectl /usr/local/bin/
```

Set the same version in `TF_VAR_mke_version` when it differs from the default
in `tofu/1-infra/variables.tf`.

## Configuration

All settings and secrets reach the tools as environment variables. Nothing
site-specific is committed.

- **With 1Password**: copy `.env.op.example` to `.env.op` and point each line
  at a 1Password field. The Taskfile resolves them with `op run`.
- **Without 1Password**: export the same variables in your shell.

[docs/secrets.md](docs/secrets.md) lists every variable, the items to create,
and how the application credentials, SSH key, admin password and kubeconfig
are handled.

## Running the phases

```bash
task identity:plan    # phase 0: the two application credentials,
task identity:apply   #   with your own project login

task check            # tools, settings, both OpenStack logins, SSH key

task infra:plan       # phase 1: review the plan
task infra:apply

task cluster:apply    # phase 2: MKE 4 with k0rdent Enterprise

task addons:secret    # phase 3: cloud-config Secret for the CCM and CSI
task addons:apply
task addons:k0rdent   #   OpenStack Credential for child clusters

task verify           # nodes, k0rdent, OpenStack templates, add-ons
task kubectl -- get pods -A
```

`task --list` shows every task. Tear down in reverse order:
`task addons:destroy`, then `task infra:destroy`, then `task identity:destroy`.

### Access

The API and the MKE 4 dashboard are on the load balancer
(`tofu -chdir=tofu/1-infra output api_address`): the API on port 6443, the
dashboard on 443. Log in as `admin` with the password from
`MKE_ADMIN_PASSWORD`. The load balancer is internal to the node subnet unless
`TF_VAR_lb_floating_ip_pool` names an external network.

### Network access

The security group admits traffic only from the node subnet: node-to-node
traffic, the jump host and the Octavia load balancer. The nodes get no
floating IPs. mkectl reaches the nodes over SSH, through
`TF_VAR_ssh_bastion_address` when set.

From a machine outside the node subnet, the tasks that talk to the cluster
(`kubectl`, `addons:*`, `verify`) reach the API through the jump host:
`scripts/api-tunnel.sh` forwards `<api address>:6443` over SSH for the length
of the command when `TF_VAR_ssh_bastion_address` is set and the API does not
answer directly. The forward listens on the API address itself, so that
address must exist locally as a loopback alias, once per boot:

```bash
sudo ifconfig lo0 alias <api address>/32       # macOS
sudo ip addr add <api address>/32 dev lo       # Linux
```

Only the API is forwarded, not the dashboard on 443. `mkectl apply` waits for
the MKE add-ons by polling `https://<api address>` on 443, so from such a
machine `task cluster:apply` stops at "Wait for MKE addons to be ready" and
fails after its timeout. Run it from inside the node subnet (the jump host),
or run `mkectl apply` yourself with `--skip-addon-wait` and check the add-ons
with `task verify`.
