# How clients reach MSR on the msr child: one floating IP, one DNS name, TLS
# from a private CA.
#
# The floating IP is reserved here, not by the cloud controller, so the DNS
# record exists before the load balancer does and the address survives a
# rebuilt load balancer or Service. ingress-nginx asks for it through
# loadBalancerIP; keep-floatingip stops the cloud controller from releasing an
# address it did not allocate.

data "openstack_networking_network_v2" "external" {
  name = var.external_network_name
}

resource "openstack_networking_floatingip_v2" "msr" {
  pool        = var.external_network_name
  description = "MSR ingress on the ${var.msr_cluster_name} child (tofu/5-services)"
}

data "openstack_dns_zone_v2" "poc" {
  name = "${var.dns_zone}."
}

resource "openstack_dns_recordset_v2" "msr" {
  zone_id = data.openstack_dns_zone_v2.poc.id
  name    = "${local.msr_fqdn}."
  type    = "A"
  ttl     = 300
  records = [openstack_networking_floatingip_v2.msr.address]
}

locals {
  msr_fqdn = "msr.${var.dns_zone}"

  ingress_nginx_values = {
    controller = {
      service = {
        type           = "LoadBalancer"
        loadBalancerIP = openstack_networking_floatingip_v2.msr.address
        # Local plus a health monitor: Octavia sends traffic only to the node
        # that runs ingress-nginx. Without them every node is a member, and a
        # connection that lands on one that does not answer waits for
        # Octavia's 5 s member-connect timeout first. Local also keeps the
        # client's source address.
        externalTrafficPolicy = "Local"
        annotations = {
          "loadbalancer.openstack.org/floating-network-id"   = data.openstack_networking_network_v2.external.id
          "loadbalancer.openstack.org/keep-floatingip"       = "true"
          "loadbalancer.openstack.org/enable-health-monitor" = "true"
        }
      }
    }
  }
}

resource "kubernetes_manifest" "msr_access" {
  manifest = {
    apiVersion = "k0rdent.mirantis.com/v1beta1"
    kind       = "MultiClusterService"
    metadata = {
      name = "${var.msr_cluster_name}-access"
    }
    spec = {
      clusterSelector = {
        matchLabels = { "k0rdent.mirantis.com/child" = var.msr_cluster_name }
      }
      serviceSpec = {
        services = [
          {
            template  = var.cert_manager_template
            name      = "cert-manager"
            namespace = "cert-manager"
            values    = yamlencode({ crds = { enabled = true } })
          },
          {
            template  = var.ingress_nginx_template
            name      = "ingress-nginx"
            namespace = "ingress-nginx"
            values    = yamlencode(local.ingress_nginx_values)
          },
          {
            template  = kubernetes_manifest.msr_child_secrets_template.manifest.metadata.name
            name      = "msr-child-secrets"
            namespace = "msr"
            dependsOn = [{ name = "cert-manager", namespace = "cert-manager" }]
          },
          {
            template  = "msr-${replace(var.catalog_service_templates["msr"], ".", "-")}"
            name      = "msr"
            namespace = "msr"
            values    = yamlencode(local.msr_values)
            dependsOn = [
              { name = "cert-manager", namespace = "cert-manager" },
              { name = "ingress-nginx", namespace = "ingress-nginx" },
              { name = "msr-child-secrets", namespace = "msr" },
            ]
          },
          {
            template  = kubernetes_manifest.msr_config_template.manifest.metadata.name
            name      = "msr-config"
            namespace = "msr"
            dependsOn = [{ name = "msr", namespace = "msr" }]
          },
        ]
      }
    }
  }

  depends_on = [helm_release.catalog_template, kubernetes_manifest.msr_child_secrets_template, kubernetes_manifest.msr_config_template]
}
