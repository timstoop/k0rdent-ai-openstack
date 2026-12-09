# Pulls from MSR on the runai child with the robot robot$runai+pull.
#
# Run:ai creates its workload namespaces itself, so the pull Secret cannot be
# placed in them in advance. Instead Kyverno:
#   - clones the Secret msr-pull from its own namespace into every namespace,
#     and keeps the copies in sync;
#   - adds imagePullSecrets msr-pull to every Pod with a container or init
#     container image from MSR.
# The Secret's source sits in the mothership Secret below (credentials from
# 1Password), never in MultiClusterService values. Kyverno's background
# controller gets the right to manage Secrets through an aggregated
# ClusterRole.

locals {
  msr_robot_name = "robot$runai+pull"

  runai_pull_manifests = {
    "secret.yaml" = yamlencode({
      apiVersion = "v1"
      kind       = "Secret"
      type       = "kubernetes.io/dockerconfigjson"
      metadata   = { name = "msr-pull", namespace = "kyverno" }
      data = {
        ".dockerconfigjson" = base64encode(jsonencode({
          auths = {
            (local.msr_fqdn) = {
              username = local.msr_robot_name
              password = var.msr_runai_robot_secret
              auth     = base64encode("${local.msr_robot_name}:${var.msr_runai_robot_secret}")
            }
          }
        }))
      }
    })
    "policies.yaml" = join("\n---\n", [
      yamlencode({
        apiVersion = "rbac.authorization.k8s.io/v1"
        kind       = "ClusterRole"
        metadata = {
          name   = "kyverno-msr-pull-secrets"
          labels = { "rbac.kyverno.io/aggregate-to-background-controller" = "true" }
        }
        rules = [{
          apiGroups = [""]
          resources = ["secrets"]
          verbs     = ["get", "list", "watch", "create", "update", "patch", "delete"]
        }]
      }),
      yamlencode({
        apiVersion = "kyverno.io/v1"
        kind       = "ClusterPolicy"
        metadata   = { name = "msr-pull-secret-sync" }
        spec = {
          rules = [{
            name    = "clone-msr-pull"
            match   = { any = [{ resources = { kinds = ["Namespace"] } }] }
            exclude = { any = [{ resources = { names = ["kyverno"] } }] }
            generate = {
              generateExisting = true
              synchronize      = true
              apiVersion       = "v1"
              kind             = "Secret"
              name             = "msr-pull"
              namespace        = "{{request.object.metadata.name}}"
              clone            = { namespace = "kyverno", name = "msr-pull" }
            }
          }]
        }
      }),
      yamlencode({
        apiVersion = "kyverno.io/v1"
        kind       = "ClusterPolicy"
        metadata   = { name = "msr-pull-secret-inject" }
        spec = {
          rules = [
            {
              name  = "containers"
              match = { any = [{ resources = { kinds = ["Pod"] } }] }
              mutate = {
                patchStrategicMerge = {
                  spec = {
                    containers       = [{ "<(image)" = "${local.msr_fqdn}/*" }]
                    imagePullSecrets = [{ name = "msr-pull" }]
                  }
                }
              }
            },
            {
              name  = "init-containers"
              match = { any = [{ resources = { kinds = ["Pod"] } }] }
              mutate = {
                patchStrategicMerge = {
                  spec = {
                    initContainers   = [{ "<(image)" = "${local.msr_fqdn}/*" }]
                    imagePullSecrets = [{ name = "msr-pull" }]
                  }
                }
              }
            },
          ]
        }
      }),
    ])
  }
}

resource "kubernetes_secret_v1" "runai_pull" {
  metadata {
    name      = "runai-msr-pull"
    namespace = var.k0rdent_namespace
  }
  type = "addons.projectsveltos.io/cluster-profile"
  data = local.runai_pull_manifests
}

resource "kubernetes_manifest" "runai_pull_template" {
  manifest = {
    apiVersion = "k0rdent.mirantis.com/v1beta1"
    kind       = "ServiceTemplate"
    metadata = {
      name      = "runai-msr-pull"
      namespace = var.k0rdent_namespace
    }
    spec = {
      resources = {
        localSourceRef = { kind = "Secret", name = kubernetes_secret_v1.runai_pull.metadata[0].name }
        deploymentType = "Remote"
      }
    }
  }
}
