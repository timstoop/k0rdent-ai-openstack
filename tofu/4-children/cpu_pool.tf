# An extra worker pool of CPU-only servers for the hosted child, next to the
# pool its ClusterTemplate creates. The openstack-hosted-cp template has one
# worker pool (one flavor), so this pool is plain Cluster API objects for the
# same cluster: an OpenStackMachineTemplate, a K0sWorkerConfigTemplate and a
# MachineDeployment, copied from the template's own (chart 1.0.31).
#
# k0rdent does not manage this pool: a template upgrade of the hosted child
# does not roll it. The worker config is copied from the template's at plan
# time, so after an upgrade a plan and apply here picks up the new k0s version;
# compare the other objects with the new template's.
#
# Empty hosted_cpu_worker_flavor: no extra pool.

locals {
  cpu_pool      = var.hosted_cpu_worker_flavor == "" ? {} : { cpu = "${var.hosted_cluster_name}-cpu" }
  cluster_label = { "cluster.x-k8s.io/cluster-name" = var.hosted_cluster_name }
}

# The Secret with the OpenStack credentials that the Credential points to; the
# template fills the same name in through clusterIdentity.name.
data "kubernetes_resource" "credential" {
  api_version = "k0rdent.mirantis.com/v1beta1"
  kind        = "Credential"
  metadata {
    name      = var.credential_name
    namespace = var.k0rdent_namespace
  }
}

resource "kubernetes_manifest" "cpu_machine_template" {
  for_each = local.cpu_pool
  manifest = {
    apiVersion = "infrastructure.cluster.x-k8s.io/v1beta1"
    kind       = "OpenStackMachineTemplate"
    metadata = {
      name      = each.value
      namespace = var.k0rdent_namespace
      labels    = local.cluster_label
    }
    spec = {
      template = {
        spec = {
          flavor = var.hosted_cpu_worker_flavor
          identityRef = {
            type      = "Secret"
            name      = data.kubernetes_resource.credential.object.spec.identityRef.name
            region    = var.region
            cloudName = local.identity.cloudName
          }
          image          = local.image
          ports          = [{ network = { filter = { name = var.network_name } } }]
          securityGroups = [{ filter = { name = "default" } }]
          sshKeyName     = local.ssh_key_name
        }
      }
    }
  }
}

# The template's own worker config ("<child>-machine-config"). The extra pool
# copies its spec, so it gets the same k0s version, download URL and arguments.
data "kubernetes_resource" "hosted_worker_config" {
  count       = length(local.cpu_pool)
  api_version = "bootstrap.cluster.x-k8s.io/v1beta1"
  kind        = "K0sWorkerConfigTemplate"
  metadata {
    name      = "${var.hosted_cluster_name}-machine-config"
    namespace = var.k0rdent_namespace
  }
}

locals {
  # Only the fields the template sets: the data source also returns every
  # unset field of the schema as null, which the API rejects on create.
  hosted_worker_spec = { for k, v in try(data.kubernetes_resource.hosted_worker_config[0].object.spec.template.spec, {}) :
    k => v if contains(["version", "args", "downloadURL", "k0sInstallDir", "useSystemHostname", "preStartCommands", "files"], k) && v != null
  }
}

resource "kubernetes_manifest" "cpu_worker_config" {
  for_each = local.cpu_pool
  manifest = {
    apiVersion = "bootstrap.cluster.x-k8s.io/v1beta1"
    kind       = "K0sWorkerConfigTemplate"
    metadata = {
      name      = each.value
      namespace = var.k0rdent_namespace
      labels    = local.cluster_label
    }
    spec = {
      template = {
        spec = local.hosted_worker_spec
      }
    }
  }
}

resource "kubernetes_manifest" "cpu_machine_deployment" {
  for_each = local.cpu_pool
  manifest = {
    apiVersion = "cluster.x-k8s.io/v1beta2"
    kind       = "MachineDeployment"
    metadata = {
      name      = each.value
      namespace = var.k0rdent_namespace
      labels    = local.cluster_label
    }
    spec = {
      clusterName = var.hosted_cluster_name
      replicas    = var.hosted_cpu_worker_count
      selector = {
        matchLabels = merge(local.cluster_label, { "cluster.x-k8s.io/deployment-name" = each.value })
      }
      template = {
        metadata = {
          labels = merge(local.cluster_label, { "cluster.x-k8s.io/deployment-name" = each.value })
        }
        spec = {
          clusterName = var.hosted_cluster_name
          version     = replace(local.hosted_worker_spec.version, "/\\+k0s.+$/", "")
          bootstrap = {
            configRef = {
              apiGroup = "bootstrap.cluster.x-k8s.io"
              kind     = "K0sWorkerConfigTemplate"
              name     = kubernetes_manifest.cpu_worker_config[each.key].manifest.metadata.name
            }
          }
          infrastructureRef = {
            apiGroup = "infrastructure.cluster.x-k8s.io"
            kind     = "OpenStackMachineTemplate"
            name     = kubernetes_manifest.cpu_machine_template[each.key].manifest.metadata.name
          }
        }
      }
    }
  }

  # The pool joins the hosted child, so that cluster must exist first.
  depends_on = [kubernetes_manifest.hosted]
}
