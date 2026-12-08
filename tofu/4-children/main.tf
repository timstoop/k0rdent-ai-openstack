# Phase 4: the child clusters, as k0rdent ClusterDeployments on the
# mothership. k0rdent (Cluster API with the OpenStack provider) creates their
# servers, networks and load balancers with the Credential from phase 3.
#
#   - hosted: control plane as pods on the mothership (k0smotron), workers on
#     the mothership's network. Its API is a LoadBalancer Service on the
#     mothership, served by the phase 3 CCM.
#   - standalone: own control plane servers on a network CAPO creates, API on
#     an Octavia load balancer with a floating IP on the external network.
#
# tofu only submits the ClusterDeployments; `task children:status` shows how
# far k0rdent got. Removing one here deletes that cluster and its servers.

locals {
  ssh_key_name = "${var.name_prefix}-key"
  image        = { filter = { name = var.image_name } }
  identity     = { cloudName = "openstack", region = var.region }
}

# Fail at plan time when a template is missing or invalid, before k0rdent
# would reject the ClusterDeployment.
data "kubernetes_resource" "template" {
  for_each    = toset([var.hosted_template, var.standalone_template])
  api_version = "k0rdent.mirantis.com/v1beta1"
  kind        = "ClusterTemplate"
  metadata {
    name      = each.key
    namespace = var.k0rdent_namespace
  }
}

check "templates_valid" {
  assert {
    condition     = alltrue([for t in data.kubernetes_resource.template : try(t.object.status.valid, false)])
    error_message = "A ClusterTemplate is missing or not valid; list them with `task kubectl -- -n k0rdent get clustertemplates`."
  }
}

resource "kubernetes_manifest" "hosted" {
  manifest = {
    apiVersion = "k0rdent.mirantis.com/v1beta1"
    kind       = "ClusterDeployment"
    metadata = {
      name      = var.hosted_cluster_name
      namespace = var.k0rdent_namespace
      labels    = { "k0rdent.mirantis.com/child" = var.hosted_cluster_name }
    }
    spec = {
      template   = var.hosted_template
      credential = var.credential_name
      config = {
        workersNumber = var.hosted_worker_count
        flavor        = var.hosted_worker_flavor
        image         = local.image
        sshKeyName    = local.ssh_key_name
        identityRef   = local.identity
        # Without it CAPO looks the external network up itself and fails when
        # the project sees more than one.
        externalNetwork = { filter = { name = var.external_network_name } }
        network         = { filter = { name = var.network_name } }
        subnets         = [{ filter = { name = var.subnet_name } }]
        router          = { filter = { name = var.router_name } }
        ports           = [{ network = { filter = { name = var.network_name } } }]
        securityGroups  = [{ filter = { name = "default" } }]
      }
    }
  }

  depends_on = [data.kubernetes_resource.template]
}

resource "kubernetes_manifest" "standalone" {
  manifest = {
    apiVersion = "k0rdent.mirantis.com/v1beta1"
    kind       = "ClusterDeployment"
    metadata = {
      name      = var.standalone_cluster_name
      namespace = var.k0rdent_namespace
      labels    = { "k0rdent.mirantis.com/child" = var.standalone_cluster_name }
    }
    spec = {
      template   = var.standalone_template
      credential = var.credential_name
      config = {
        controlPlaneNumber = var.standalone_controller_count
        workersNumber      = var.standalone_worker_count
        identityRef        = local.identity
        externalNetwork    = { filter = { name = var.external_network_name } }
        managedSubnets = [merge(
          { cidr = var.standalone_subnet_cidr },
          length(var.standalone_dns_nameservers) > 0 ? { dnsNameservers = var.standalone_dns_nameservers } : {},
        )]
        controlPlane = {
          flavor     = var.standalone_controller_flavor
          image      = local.image
          sshKeyName = local.ssh_key_name
        }
        worker = {
          flavor     = var.standalone_worker_flavor
          image      = local.image
          sshKeyName = local.ssh_key_name
        }
      }
    }
  }

  depends_on = [data.kubernetes_resource.template]
}
