data "openstack_networking_network_v2" "ccm_floating" {
  count = var.ccm_floating_network_name == null ? 0 : 1
  name  = var.ccm_floating_network_name
}

output "api_address" {
  description = "Address of the Kubernetes API and the MKE 4 dashboard."
  value       = local.api_address
}

output "nodes" {
  description = "Node name => private address."
  value       = { for name, node in openstack_compute_instance_v2.node : node.name => node.access_ip_v4 }
}

output "mke4_yaml" {
  description = "mkectl configuration (no secrets in it)."
  value = templatefile("${path.module}/templates/mke4.yaml.tftpl", {
    name             = var.name_prefix
    version          = var.mke_version
    external_address = local.api_address
    no_taints        = var.worker_count == 0
    bastion_address  = var.ssh_bastion_address
    bastion_user     = var.ssh_bastion_user
    controllers = [for name in local.controllers : {
      name    = openstack_compute_instance_v2.node[name].name
      address = openstack_compute_instance_v2.node[name].access_ip_v4
    }]
    workers = [for name, node in local.nodes : {
      name    = openstack_compute_instance_v2.node[name].name
      address = openstack_compute_instance_v2.node[name].access_ip_v4
    } if node.role == "worker"]
  })
}

output "cloud_conf" {
  description = "cloud.conf for the CCM and Cinder CSI, with $${...} placeholders for the credentials."
  value = templatefile("${path.module}/templates/cloud.conf.tftpl", {
    network_name        = var.network_name
    subnet_id           = data.openstack_networking_subnet_v2.nodes.id
    floating_network_id = var.ccm_floating_network_name == null ? "" : data.openstack_networking_network_v2.ccm_floating[0].id
  })
}
