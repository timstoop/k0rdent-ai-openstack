# The services Run:ai needs on the hosted child, in one MultiClusterService.
#
# Kyverno verifies the signatures of model images in MSR. Its
# caCertificates.data replaces the system CA bundle in Kyverno's pods, so it
# carries the private root CA only: Kyverno then reaches MSR, but no registry
# with a public certificate. That fits the PoC, where every signed artifact
# lives in MSR.

#
# The GPU Operator (the k0rdent catalog's template, a wrapper chart, so its
# values sit under "gpu-operator") installs the driver as a container and the
# NVIDIA container toolkit. Run:ai GPU fractions need GPU Operator 26.7.1 or
# later, a driver of branch r615 or later (every 26.7.x defaults to 595) and
# cdi.nriPluginEnabled=false (Run:ai 3.0.28 docs, via the ssot agent). Toolkit 1.20 always writes a containerd drop-in
# and then rewrites CONTAINERD_CONFIG as a top-level file that imports it. On
# k0s that must not touch /etc/k0s/containerd.toml, and the drop-in must be a
# CRI-section file in /etc/k0s/containerd.d, which k0s merges into its CRI
# config (next to registry-trust's cri-registry.toml). So:
#   - CONTAINERD_CONFIG is a scratch file that nothing reads;
#   - RUNTIME_DROP_IN_CONFIG is the real drop-in, in k0s's directory;
#   - RUNTIME_CONFIG_SOURCE=file starts from that empty scratch file instead of
#     `containerd config dump`, which would copy k0s's whole CRI section;
#   - RUNTIME_RESTART_MODE=none, because k0s restarts containerd itself when
#     containerd.d changes;
#   - RUNTIME_ENABLE_CDI turns on enable_cdi in containerd (default off in 1.7).
# The k0s docs' values (CONTAINERD_CONFIG in containerd.d) predate drop-in mode
# and would make the two CRI sections replace each other.
# Source: the ssot agent, from the gpu-operator v26.7.0, toolkit v1.20.0,
# containerd 1.7 and k0s v1.35.4 source.

locals {
  gpu_operator_values = {
    gpu-operator = {
      driver = { version = var.gpu_driver_version }
      cdi    = { nriPluginEnabled = false }
      toolkit = {
        env = [
          { name = "CONTAINERD_CONFIG", value = "/var/lib/nvidia-ctk-k0s/toplevel.toml" },
          { name = "RUNTIME_DROP_IN_CONFIG", value = "/etc/k0s/containerd.d/nvidia.toml" },
          { name = "CONTAINERD_SOCKET", value = "/run/k0s/containerd.sock" },
          { name = "RUNTIME_CONFIG_SOURCE", value = "file" },
          { name = "RUNTIME_RESTART_MODE", value = "none" },
          { name = "RUNTIME_ENABLE_CDI", value = "true" },
        ]
      }
    }
  }

  kyverno_values = {
    kyverno = {
      global = {
        caCertificates = { data = local.root_ca_pem }
      }
    }
  }
}

resource "kubernetes_manifest" "runai_services" {
  manifest = {
    apiVersion = "k0rdent.mirantis.com/v1beta1"
    kind       = "MultiClusterService"
    metadata = {
      name = "${var.hosted_cluster_name}-services"
    }
    spec = {
      clusterSelector = {
        matchLabels = { "k0rdent.mirantis.com/child" = var.hosted_cluster_name }
      }
      serviceSpec = {
        services = [
          {
            template  = "kyverno-${replace(var.catalog_service_templates["kyverno"], ".", "-")}"
            name      = "kyverno"
            namespace = "kyverno"
            values    = yamlencode(local.kyverno_values)
          },
          {
            template  = "gpu-operator-${replace(var.catalog_service_templates["gpu-operator"], ".", "-")}"
            name      = "gpu-operator"
            namespace = "gpu-operator"
            values    = yamlencode(local.gpu_operator_values)
          },
          {
            template  = kubernetes_manifest.runai_pull_template.manifest.metadata.name
            name      = "msr-pull"
            namespace = "kyverno"
            dependsOn = [{ name = "kyverno", namespace = "kyverno" }]
          },
          {
            template  = kubernetes_manifest.runai_restrict_template.manifest.metadata.name
            name      = "runai-restrict"
            namespace = "kyverno"
            dependsOn = [{ name = "msr-pull", namespace = "kyverno" }]
          },
          {
            template  = kubernetes_manifest.runai_nri_template.manifest.metadata.name
            name      = "containerd-nri"
            namespace = "kube-system"
            dependsOn = [{ name = "gpu-operator", namespace = "gpu-operator" }]
          },
          {
            template  = kubernetes_manifest.node_inotify_template.manifest.metadata.name
            name      = "node-inotify"
            namespace = "kube-system"
          },
        ]
      }
    }
  }

  depends_on = [helm_release.catalog_template]
}
