# inotify limits on every node of the runai child.
#
# Every process that watches files (kubelet, the NVIDIA device plugin, the
# Run:ai and Knative controllers) takes inotify instances from a per-user
# limit. The node default of 128 instances ran out on the GPU node at about
# 66 pods: the device plugin then failed with "couldn't initialize inotify:
# too many open files" and the node advertised no GPU.
#
# A DaemonSet on every node raises fs.inotify.max_user_instances and
# fs.inotify.max_user_watches when the pod starts. It only raises: a node
# whose value is already higher keeps it. The values are kernel settings, so
# they are lost at a reboot and the DaemonSet sets them again when its pod
# starts on the rebooted node.

locals {
  node_inotify_limits = {
    max_user_instances = 8192
    max_user_watches   = 524288
  }

  node_inotify_script = join("\n", concat(
    [
      "set -e",
      "p=/proc/sys/fs/inotify",
      "raise() { cur=$(cat \"$p/$1\"); if [ \"$cur\" -lt \"$2\" ]; then echo \"$2\" > \"$p/$1\"; echo \"$1: $cur -> $(cat \"$p/$1\")\"; else echo \"$1: $cur (kept, at least $2)\"; fi; }",
    ],
    [for k, v in local.node_inotify_limits : "raise ${k} ${v}"],
  ))

  node_inotify_manifests = {
    "inotify.yaml" = yamlencode({
      apiVersion = "apps/v1"
      kind       = "DaemonSet"
      metadata   = { name = "node-inotify", namespace = "kube-system" }
      spec = {
        selector = { matchLabels = { app = "node-inotify" } }
        template = {
          metadata = {
            labels = { app = "node-inotify" }
            # New limits roll the DaemonSet, so the init container runs again.
            annotations = { "k0rdent-poc/script-sha256" = sha256(local.node_inotify_script) }
          }
          spec = {
            tolerations       = [{ operator = "Exists" }]
            priorityClassName = "system-node-critical"
            initContainers = [{
              name  = "set"
              image = var.node_trust_image
              # The image's default user (uid 100) cannot write /proc/sys.
              securityContext = { privileged = true, runAsUser = 0 }
              command         = ["sh", "-c", local.node_inotify_script]
            }]
            containers = [{
              name      = "wait"
              image     = var.node_trust_image
              command   = ["sh", "-c", "while true; do sleep 3600; done"]
              resources = { requests = { cpu = "1m", memory = "8Mi" }, limits = { memory = "16Mi" } }
            }]
          }
        }
      }
    })
  }
}

resource "kubernetes_secret_v1" "node_inotify" {
  metadata {
    name      = "node-inotify"
    namespace = var.k0rdent_namespace
  }
  type = "addons.projectsveltos.io/cluster-profile"
  data = local.node_inotify_manifests
}

resource "kubernetes_manifest" "node_inotify_template" {
  manifest = {
    apiVersion = "k0rdent.mirantis.com/v1beta1"
    kind       = "ServiceTemplate"
    metadata = {
      name      = "node-inotify"
      namespace = var.k0rdent_namespace
    }
    spec = {
      resources = {
        localSourceRef = { kind = "Secret", name = kubernetes_secret_v1.node_inotify.metadata[0].name }
        deploymentType = "Remote"
      }
    }
  }
}
