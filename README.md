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
| 4. Child clusters | A hosted-control-plane child (GPU workers) and a standalone child, created by k0rdent from the OpenStack templates | `tofu/4-children` |
| 5. Services | k0rdent ServiceTemplates for MSR and the other services on the child clusters | `tofu/5-services` |

`k0rdent/openstack` holds the phase 3 Credential. The other manifests in
`k0rdent/` (services) come from the earlier layout of this repository and are
reworked when phase 5 moves into it. That earlier layout (a single tofu root driven by `xctl.py`)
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

task children:plan    # phase 4: the child clusters; review the plan
task children:apply
task children:status  #   repeat until both are Ready (about 15 to 30 minutes)

task services:plan    # phase 5: ServiceTemplates; review the plan
task services:apply   #   then checks Run:ai GPU fractioning on the child

task verify           # nodes, k0rdent, OpenStack templates, add-ons
task kubectl -- get pods -A
```

`task --list` shows every task. Tear down in reverse order:
`task services:destroy`, `task children:destroy`, `task addons:destroy`, `task infra:destroy`, then
`task identity:destroy`.

### Child clusters

`tofu/4-children` submits two k0rdent ClusterDeployments to the mothership;
k0rdent then creates their servers through the OpenStack Credential.

- **Hosted control plane** (`openstack-hosted-cp`, default name `runai`): the
  control plane runs as pods on the mothership, behind a LoadBalancer Service
  that the phase 3 CCM turns into an internal Octavia load balancer. The
  workers join the mothership's network. The template has one worker pool, so
  all its workers share one flavor (`TF_VAR_hosted_worker_flavor`), for
  example a GPU flavor.
- **Extra CPU pool for the hosted child** (`tofu/4-children/cpu_pool.tf`,
  only when `TF_VAR_hosted_cpu_worker_flavor` is set): CPU-only workers next
  to that pool, for system services. They are plain Cluster API objects (an
  OpenStackMachineTemplate, a K0sWorkerConfigTemplate and a
  MachineDeployment named `<child>-cpu`), copied from the template.
  k0rdent does not manage this pool, and a template upgrade of the child
  does not update it. The worker config is copied from the template's at plan
  time, so after such an upgrade run `task children:plan` and apply to bring
  the pool to the new k0s version, and compare the other objects with the new
  template's.
- **Standalone** (`openstack-standalone-cp`, default name `msr`): its own
  control plane servers on a network CAPO creates
  (`standalone_subnet_cidr`), with a router to `TF_VAR_external_network_name`
  and the API on an Octavia load balancer with a floating IP on that network.

Both reuse the mothership's Nova keypair and select the image by name
(`TF_VAR_image_name`). The ClusterTemplate names are variables
(`hosted_template`, `standalone_template`); the plan fails when one is
missing or invalid.

### Services

`tofu/5-services` creates k0rdent ServiceTemplates on the mothership with the
k0rdent catalog's generic template chart (`kgst`). Before it creates a
template, kgst renders the referenced chart in a job on the mothership, so a
wrong chart name or version fails the apply. MKE 4 already ships
cert-manager, ingress-nginx and the GPU Operator (`task kubectl -- -n k0rdent
get servicetemplates`); this phase adds what it lacks or ships too old:

- `catalog_service_templates`, from the k0rdent catalog: Kyverno, the Knative
  Operator, a newer kube-prometheus-stack, MSR, and a newer GPU Operator
  (Run:ai GPU fractions need 26.7.1 or later);
- `upstream_service_templates`, from upstream Helm repositories: an NFS server
  and provisioner for ReadWriteMany volumes (Cinder volumes are ReadWriteOnce).

Override either map with `TF_VAR_catalog_service_templates` or
`TF_VAR_upstream_service_templates` (JSON). A ServiceTemplate installs nothing
by itself: a MultiClusterService that selects child clusters by label does.

MSR on the standalone child (`msr-access.tf`, `msr-secrets.tf`):

- Tofu reserves a floating IP on the external network and creates the
  Designate A record `msr.<dns_zone>` for it. ingress-nginx's LoadBalancer
  Service takes that address (`loadBalancerIP`, `keep-floatingip`), so the
  name exists before the load balancer and survives a rebuilt one. Only ports
  80 and 443 are open.
- The MultiClusterService `msr-access` installs, in order: cert-manager and
  ingress-nginx (MKE's templates), then `msr-child-secrets`, then MSR, then
  `msr-config`: a Job that sets Harbor's default project `library` private,
  so nothing in MSR is readable without a login.
- `msr-child-secrets` is a resources ServiceTemplate backed by a mothership
  Secret: the private root CA and a CA ClusterIssuer in `cert-manager`, and
  MSR's admin password and secret key in `msr`. The values come from
  1Password (`TF_VAR_root_ca_*`, `TF_VAR_msr_*` in `.env.op`) and never
  appear in the MultiClusterService.
- MSR terminates TLS at the ingress with a certificate from that issuer.
  Clients (docker, helm, browsers, containerd on the nodes) must trust the
  root CA certificate.

The nodes of the hosted child trust that CA through `runai-trust.tf`: the
MultiClusterService `runai-registry-trust` runs a DaemonSet that writes the CA
and a `hosts.toml` for MSR into `/etc/k0s/containerd.d/certs.d`, and then a
drop-in that sets containerd's registry `config_path` to that directory. k0s
merges the drop-in and restarts containerd once.

The hosted child's other services are in the MultiClusterService
`runai-services` (`runai-services.tf`): Kyverno with the same CA in its
values, the GPU Operator with toolkit settings for k0s's containerd and a
driver of branch r615 or later (`gpu_driver_version`, for GPU fractions), and
`runai-msr-pull` (`runai-pull.tf`). For that last one, the `msr-config` Job
creates the private MSR project `runai` and the pull-only robot
`robot$runai+pull`, whose secret comes from 1Password
(`TF_VAR_msr_runai_robot_secret`). On the hosted child, Kyverno copies the
pull Secret `msr-pull` into every namespace and adds it to every Pod that uses
an image from MSR.

Run:ai (open-source 3.0.28, control plane and cluster on the hosted child) is
the MultiClusterService `runai-platform` (`runai-platform.tf`): cert-manager
with the private CA, ingress-nginx on its own floating IP, kube-prometheus-stack,
the Knative Operator with a KnativeServing behind ingress-nginx, then the
`control-plane` chart. The UI and API are at `tofu -chdir=tofu/5-services output
runai_url`, inference endpoints under `*.runai-inference.<zone>`. The admin is
`runai_admin_user` with the password from 1Password
(`TF_VAR_runai_admin_password`). The cluster part needs a registration on the
control plane first; once the control plane answers:

```bash
eval "$(op run --no-masking --env-file=.env.op -- scripts/runai-register.sh)"
task services:plan && task services:apply
```

The script prints the cluster uid and a bootstrap token (valid two hours) as
`TF_VAR_runai_cluster_uid` and `TF_VAR_runai_bootstrap_token`. The uid of the
registered cluster is also the default of `runai_cluster_uid`. The
`runai-cluster` chart's hooks use the token on every upgrade, so every
`services:plan` needs a fresh one: run the `eval` line above before each plan
(the script reuses the registered cluster). A plan without a token stops on a
precondition.

On the GPU nodes, the `containerd-nri` service switches on containerd's NRI,
which Run:ai's GPU fractions need (containerd 1.7 in k0s has it off).

GPU fractions also need the `GpuFractioningConfig` named `default`, which the
`runai-cluster` chart creates as a post-install/post-upgrade hook with Helm's
default delete policy: every upgrade deletes it and creates it again. When the
new one does not appear, the operator has already taken the
`gpu-fractioning.nvidia.com/Ready` condition off the GPU nodes, and the
scheduler stops placing fractional workloads ("node is not ready for
fractional GPU scheduling"), while whole-GPU workloads still run. Every
services apply with a new token upgrades the chart, so `services:apply` runs
`scripts/runai-fractioning-check.sh` afterwards, in the same `op run`. The
script waits for the upgrade on the child to finish, recreates the config
from the same chart template when it is missing (rendered with the
gpu-fractioning values from `tofu output runai_fractioning`, which holds no
secrets), and fails when the condition does not return within five minutes.
To check at any other time, or only report (`-- --check-only`):

```bash
task services:fractioning-check
```

`task test` runs the script's offline tests (stubbed tools, no cluster).

Scripted acceptance cases for Run:ai are in `tests/runai-cases/`, described
in its README. For example, `task runai:case5 -- <results dir>` runs a
workspace with Jupyter and VS Code on a fractional GPU and checks the idle GPU
limit.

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
