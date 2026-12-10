# Phase 5: services on the child clusters, delivered by k0rdent.
#
# Each service is a k0rdent ServiceTemplate on the mothership, created with the
# kgst chart (the k0rdent catalog's generic service template). A
# MultiClusterService then selects child clusters by label and k0rdent
# (Sveltos) installs the services there. The ClusterDeployments of phase 4 stay
# untouched.
#
# kgst runs a verify job on the mothership that renders the referenced chart
# before it creates the ServiceTemplate, so a wrong name or version fails here.

locals {
  kgst_repository = "oci://ghcr.io/k0rdent/catalog/charts"

  # PEM values from 1Password, each ending in exactly one newline, so the plan does not change with
  # how the field's trailing newline comes through.
  root_ca_pem       = "${trimspace(var.root_ca_cert)}\n"
  root_ca_key_pem   = "${trimspace(var.root_ca_key)}\n"
  cosign_public_pem = "${trimspace(var.cosign_public_key)}\n"
}

resource "helm_release" "catalog_template" {
  for_each   = var.catalog_service_templates
  name       = "st-${each.key}"
  namespace  = var.k0rdent_namespace
  repository = local.kgst_repository
  chart      = "kgst"
  version    = var.kgst_version
  set = [
    { name = "chart", value = "${each.key}:${each.value}" },
  ]
}

resource "helm_release" "upstream_template" {
  for_each   = var.upstream_service_templates
  name       = "st-${each.key}"
  namespace  = var.k0rdent_namespace
  repository = local.kgst_repository
  chart      = "kgst"
  version    = var.kgst_version
  set = [
    { name = "chart", value = "${each.value.chart}:${each.value.version}" },
    { name = "repo.name", value = each.key },
    { name = "repo.spec.url", value = each.value.repository },
    { name = "repo.spec.type", value = "default" },
  ]
}
