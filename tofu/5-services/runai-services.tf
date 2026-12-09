# The services Run:ai needs on the hosted child, in one MultiClusterService.
#
# Kyverno verifies the signatures of model images in MSR. Its
# caCertificates.data replaces the system CA bundle in Kyverno's pods, so it
# carries the private root CA only: Kyverno then reaches MSR, but no registry
# with a public certificate. That fits the PoC, where every signed artifact
# lives in MSR.

locals {
  kyverno_values = {
    kyverno = {
      global = {
        caCertificates = { data = var.root_ca_cert }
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
        ]
      }
    }
  }

  depends_on = [helm_release.catalog_template]
}
