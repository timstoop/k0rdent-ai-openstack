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
      # Kyverno 1.20 accepts only the CEL policy types (policies.kyverno.io).
      yamlencode({
        apiVersion = "policies.kyverno.io/v1"
        kind       = "GeneratingPolicy"
        metadata   = { name = "msr-pull-secret-sync" }
        spec = {
          evaluation = {
            generateExisting = { enabled = true }
            synchronize      = { enabled = true }
          }
          matchConstraints = {
            resourceRules = [{
              apiGroups   = [""]
              apiVersions = ["v1"]
              operations  = ["CREATE", "UPDATE"]
              resources   = ["namespaces"]
            }]
          }
          matchConditions = [{
            name       = "not-the-source-namespace"
            expression = "object.metadata.name != 'kyverno'"
          }]
          variables = [
            { name = "nsName", expression = "object.metadata.name" },
            { name = "source", expression = "resource.Get('v1', 'secrets', 'kyverno', 'msr-pull')" },
          ]
          generate = [{ expression = "generator.Apply(variables.nsName, [variables.source])" }]
        }
      }),
      yamlencode({
        apiVersion = "policies.kyverno.io/v1"
        kind       = "MutatingPolicy"
        metadata   = { name = "msr-pull-secret-inject" }
        spec = {
          matchConstraints = {
            resourceRules = [{
              apiGroups   = [""]
              apiVersions = ["v1"]
              operations  = ["CREATE"]
              resources   = ["pods"]
            }]
          }
          matchConditions = [{
            name       = "uses-an-msr-image"
            expression = "object.spec.containers.exists(c, c.image.startsWith('${local.msr_fqdn}/')) || (has(object.spec.initContainers) && object.spec.initContainers.exists(c, c.image.startsWith('${local.msr_fqdn}/')))"
            }, {
            name       = "no-msr-pull-yet"
            expression = "!has(object.spec.imagePullSecrets) || !object.spec.imagePullSecrets.exists(s, s.name == 'msr-pull')"
          }]
          # imagePullSecrets is an atomic list, which an ApplyConfiguration cannot merge into: append with a JSONPatch.
          mutations = [{
            patchType = "JSONPatch"
            jsonPatch = {
              expression = "has(object.spec.imagePullSecrets) ? [JSONPatch{op: 'add', path: '/spec/imagePullSecrets/-', value: Object.spec.imagePullSecrets{name: 'msr-pull'}}] : [JSONPatch{op: 'add', path: '/spec/imagePullSecrets', value: [Object.spec.imagePullSecrets{name: 'msr-pull'}]}]"
            }
          }]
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
