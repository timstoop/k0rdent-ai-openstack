# Trust in MSR's private CA on the runai child, so its nodes can pull from
# msr.<dns_zone>.
#
# k0s's containerd reads no hosts.toml by default (the CRI registry
# config_path is empty), so writing to /etc/containerd/certs.d does nothing.
# A DaemonSet writes into k0s's drop-in directory /etc/k0s/containerd.d on
# every node, in this order:
#   1. certs.d/<msr host>/ca.crt, the root CA certificate (public part only);
#   2. certs.d/<msr host>/hosts.toml, which points containerd at that CA;
#   3. last, cri-registry.toml, which sets config_path to the certs.d
#      directory.
# k0s merges cri-registry.toml into its CRI config and restarts containerd
# once; running containers keep running. Later CA changes only rewrite ca.crt
# and need no restart. Each file is written to a temporary name and renamed,
# and only when its content differs. The pod template carries a hash of the
# CA, so a new CA rolls the DaemonSet.
#
# Kyverno is not on the runai child yet. When it is, its chart values must
# carry the same CA for image verification.

locals {
  trust_namespace = "registry-trust"
  certs_dir       = "/etc/k0s/containerd.d/certs.d"

  trust_hosts_toml = <<-EOT
    server = "https://${local.msr_fqdn}"

    [host."https://${local.msr_fqdn}"]
      capabilities = ["pull", "resolve"]
      ca = "${local.certs_dir}/${local.msr_fqdn}/ca.crt"
  EOT

  trust_cri_toml = <<-EOT
    version = 2

    [plugins."io.containerd.grpc.v1.cri".registry]
      config_path = "${local.certs_dir}"
  EOT

  trust_script = <<-EOT
    set -eu
    put() {
      if ! cmp -s "$1" "$2"; then
        mkdir -p "$(dirname "$2")"
        cp "$1" "$2.tmp" && mv "$2.tmp" "$2"
        echo "wrote $2"
      fi
    }
    d=/host/certs.d/${local.msr_fqdn}
    put /trust/ca.crt "$d/ca.crt"
    put /trust/hosts.toml "$d/hosts.toml"
    put /trust/cri-registry.toml /host/cri-registry.toml
    echo "trust files in place"
    exec sleep infinity
  EOT

  runai_trust_manifests = {
    "trust.yaml" = join("\n---\n", [
      yamlencode({
        apiVersion = "v1"
        kind       = "Namespace"
        metadata   = { name = local.trust_namespace }
      }),
      yamlencode({
        apiVersion = "v1"
        kind       = "ConfigMap"
        metadata   = { name = "registry-trust", namespace = local.trust_namespace }
        data = {
          "ca.crt"            = local.root_ca_pem
          "hosts.toml"        = local.trust_hosts_toml
          "cri-registry.toml" = local.trust_cri_toml
        }
      }),
      yamlencode({
        apiVersion = "apps/v1"
        kind       = "DaemonSet"
        metadata   = { name = "registry-trust", namespace = local.trust_namespace }
        spec = {
          selector       = { matchLabels = { app = "registry-trust" } }
          updateStrategy = { type = "RollingUpdate", rollingUpdate = { maxUnavailable = 1 } }
          template = {
            metadata = {
              labels = { app = "registry-trust" }
              annotations = {
                "registry-trust/config-hash" = sha256(join("", [local.root_ca_pem, local.trust_hosts_toml, local.trust_cri_toml]))
              }
            }
            spec = {
              tolerations                   = [{ operator = "Exists" }]
              terminationGracePeriodSeconds = 5
              containers = [{
                name    = "registry-trust"
                image   = var.node_trust_image
                command = ["sh", "-c", local.trust_script]
                resources = {
                  requests = { cpu = "5m", memory = "8Mi" }
                  limits   = { memory = "32Mi" }
                }
                securityContext = {
                  runAsUser                = 0
                  allowPrivilegeEscalation = false
                  readOnlyRootFilesystem   = true
                  capabilities             = { drop = ["ALL"] }
                }
                volumeMounts = [
                  { name = "trust", mountPath = "/trust", readOnly = true },
                  { name = "host", mountPath = "/host" },
                ]
              }]
              volumes = [
                { name = "trust", configMap = { name = "registry-trust" } },
                { name = "host", hostPath = { path = "/etc/k0s/containerd.d", type = "DirectoryOrCreate" } },
              ]
            }
          }
        }
      }),
    ])
  }
}

resource "kubernetes_secret_v1" "runai_trust" {
  metadata {
    name      = "runai-registry-trust"
    namespace = var.k0rdent_namespace
  }
  type = "addons.projectsveltos.io/cluster-profile"
  data = local.runai_trust_manifests
}

resource "kubernetes_manifest" "runai_trust_template" {
  manifest = {
    apiVersion = "k0rdent.mirantis.com/v1beta1"
    kind       = "ServiceTemplate"
    metadata = {
      name      = "runai-registry-trust"
      namespace = var.k0rdent_namespace
    }
    spec = {
      resources = {
        localSourceRef = { kind = "Secret", name = kubernetes_secret_v1.runai_trust.metadata[0].name }
        deploymentType = "Remote"
      }
    }
  }
}

resource "kubernetes_manifest" "runai_trust" {
  manifest = {
    apiVersion = "k0rdent.mirantis.com/v1beta1"
    kind       = "MultiClusterService"
    metadata = {
      name = "${var.hosted_cluster_name}-registry-trust"
    }
    spec = {
      clusterSelector = {
        matchLabels = { "k0rdent.mirantis.com/child" = var.hosted_cluster_name }
      }
      serviceSpec = {
        services = [{
          template  = kubernetes_manifest.runai_trust_template.manifest.metadata.name
          name      = "registry-trust"
          namespace = local.trust_namespace
        }]
      }
    }
  }
}
