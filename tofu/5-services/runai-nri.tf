# NRI for Run:ai GPU fractions on the runai child.
#
# Run:ai's gpu-fractioning (fractiond) is an NRI plugin: it connects to
# containerd's NRI socket /var/run/nri/nri.sock. k0s 1.35 ships containerd
# 1.7, where NRI is off by default. k0s imports every file in
# /etc/k0s/containerd.d into its containerd configuration, the same way the
# GPU Operator's toolkit adds the nvidia runtime.
#
# A DaemonSet on the GPU nodes writes the drop-in below. Only when the file is
# new or different, it restarts the k0s worker service (containerd and
# kubelet) through the host's systemd, so the drop-in takes effect. Running
# pods on that node keep running or restart; the VM itself is untouched.

locals {
  runai_nri_dropin = <<-EOT
    version = 2

    [plugins."io.containerd.nri.v1.nri"]
      disable = false
      disable_connections = false
      plugin_config_path = "/etc/nri/conf.d"
      plugin_path = "/opt/nri/plugins"
      plugin_registration_timeout = "5s"
      plugin_request_timeout = "2s"
      socket_path = "/var/run/nri/nri.sock"
  EOT

  # The node trust image (sh, cmp, cp, mv, chroot), already pulled on every
  # node. It runs as uid 100 by default, so both containers set uid 0.
  runai_nri_image = var.node_trust_image

  runai_nri_manifests = {
    "nri.yaml" = join("\n---\n", [
      yamlencode({
        apiVersion = "v1"
        kind       = "ConfigMap"
        metadata   = { name = "containerd-nri", namespace = "kube-system" }
        data       = { "nri.toml" = local.runai_nri_dropin }
      }),
      yamlencode({
        apiVersion = "apps/v1"
        kind       = "DaemonSet"
        metadata   = { name = "containerd-nri", namespace = "kube-system" }
        spec = {
          selector = { matchLabels = { app = "containerd-nri" } }
          template = {
            metadata = {
              labels = { app = "containerd-nri" }
              # A new drop-in rolls the DaemonSet, so the init container runs again.
              annotations = { "k0rdent-poc/dropin-sha256" = sha256(local.runai_nri_dropin) }
            }
            spec = {
              nodeSelector = { "nvidia.com/gpu.present" = "true" }
              tolerations  = [{ operator = "Exists" }]
              hostPID      = true
              initContainers = [{
                name            = "install"
                image           = local.runai_nri_image
                securityContext = { privileged = true, runAsUser = 0 }
                command = ["sh", "-c", join("\n", [
                  "set -e",
                  "dst=/host/etc/k0s/containerd.d/nri.toml",
                  "mkdir -p /host/etc/k0s/containerd.d",
                  "if cmp -s /dropin/nri.toml \"$dst\"; then echo 'drop-in unchanged'; exit 0; fi",
                  "cp /dropin/nri.toml \"$dst.tmp\" && mv \"$dst.tmp\" \"$dst\"",
                  "echo 'drop-in written; restarting k0sworker'",
                  "chroot /host systemctl restart --no-block k0sworker",
                ])]
                volumeMounts = [
                  { name = "host", mountPath = "/host" },
                  { name = "dropin", mountPath = "/dropin" },
                ]
              }]
              containers = [{
                name            = "wait"
                image           = local.runai_nri_image
                securityContext = { runAsUser = 0 }
                # /var/run is an absolute symlink to /run, so look under /host/run.
                command      = ["sh", "-c", "while true; do test -S /host/run/nri/nri.sock && echo nri-socket-present || echo nri-socket-missing; sleep 3600; done"]
                resources    = { requests = { cpu = "1m", memory = "8Mi" }, limits = { memory = "16Mi" } }
                volumeMounts = [{ name = "host", mountPath = "/host", readOnly = true }]
              }]
              volumes = [
                { name = "host", hostPath = { path = "/" } },
                { name = "dropin", configMap = { name = "containerd-nri" } },
              ]
            }
          }
        }
      }),
    ])
  }
}

resource "kubernetes_secret_v1" "runai_nri" {
  metadata {
    name      = "runai-nri"
    namespace = var.k0rdent_namespace
  }
  type = "addons.projectsveltos.io/cluster-profile"
  data = local.runai_nri_manifests
}

resource "kubernetes_manifest" "runai_nri_template" {
  manifest = {
    apiVersion = "k0rdent.mirantis.com/v1beta1"
    kind       = "ServiceTemplate"
    metadata = {
      name      = "runai-nri"
      namespace = var.k0rdent_namespace
    }
    spec = {
      resources = {
        localSourceRef = { kind = "Secret", name = kubernetes_secret_v1.runai_nri.metadata[0].name }
        deploymentType = "Remote"
      }
    }
  }
}
