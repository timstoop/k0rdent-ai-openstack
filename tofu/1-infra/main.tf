# Phase 1: the mothership's OpenStack resources. Nodes on an existing
# network, a security group that admits only that subnet, boot volumes, and an
# Octavia load balancer for the Kubernetes API, the join API and the MKE 4
# ingress. No floating IPs on nodes; operators reach them through a jumphost
# in the same subnet.

data "openstack_networking_network_v2" "nodes" {
  name = var.network_name
}

data "openstack_networking_subnet_v2" "nodes" {
  name       = var.subnet_name
  network_id = data.openstack_networking_network_v2.nodes.id
}

data "openstack_compute_flavor_v2" "controller" {
  name = var.controller_flavor
}

data "openstack_compute_flavor_v2" "worker" {
  name = var.worker_flavor
}

locals {
  node_cidr = data.openstack_networking_subnet_v2.nodes.cidr

  nodes = merge(
    { for i in range(var.controller_count) : "controller-${i + 1}" => { role = "controller", flavor_id = data.openstack_compute_flavor_v2.controller.id } },
    { for i in range(var.worker_count) : "worker-${i + 1}" => { role = "worker", flavor_id = data.openstack_compute_flavor_v2.worker.id } },
  )
  controllers = [for name, node in local.nodes : name if node.role == "controller"]

  # Load balancer listeners: listener port => member port on the controllers.
  lb_ports = {
    api     = { port = 6443, member_port = 6443 }
    join    = { port = 9443, member_port = 9443 }
    ingress = { port = 443, member_port = 33001 }
  }
  lb_members = {
    for pair in setproduct(keys(local.lb_ports), local.controllers) :
    "${pair[0]}-${pair[1]}" => { listener = pair[0], node = pair[1] }
  }
}

resource "openstack_compute_keypair_v2" "nodes" {
  name       = "${var.name_prefix}-key"
  public_key = var.ssh_public_key
}

# Everything the cluster needs arrives from the node subnet: node-to-node
# traffic, the jumphost, and the Octavia amphora that forwards load-balanced
# connections. Nothing else is admitted.
resource "openstack_networking_secgroup_v2" "nodes" {
  name        = "${var.name_prefix}-nodes"
  description = "MKE 4 mothership nodes: ingress from the node subnet only"
}

resource "openstack_networking_secgroup_rule_v2" "from_subnet" {
  direction         = "ingress"
  ethertype         = "IPv4"
  remote_ip_prefix  = local.node_cidr
  security_group_id = openstack_networking_secgroup_v2.nodes.id
}

resource "openstack_compute_instance_v2" "node" {
  for_each        = local.nodes
  name            = "${var.name_prefix}-${each.key}"
  flavor_id       = each.value.flavor_id
  key_pair        = openstack_compute_keypair_v2.nodes.name
  security_groups = [openstack_networking_secgroup_v2.nodes.name]

  network {
    uuid = data.openstack_networking_network_v2.nodes.id
  }

  # Without a boot volume, Nova boots the image on the flavor's local root disk.
  image_id = var.boot_from_volume ? null : var.image_id

  # Nova creates the boot volume from the image itself, so tofu never calls the
  # Cinder API (which need not be reachable from where tofu runs).
  dynamic "block_device" {
    for_each = var.boot_from_volume ? [1] : []
    content {
      uuid                  = var.image_id
      source_type           = "image"
      destination_type      = "volume"
      volume_size           = var.volume_size
      volume_type           = var.volume_type
      boot_index            = 0
      delete_on_termination = true
    }
  }

  user_data = templatefile("${path.module}/templates/cloud-init.yaml.tftpl", {
    hostname            = "${var.name_prefix}-${each.key}"
    ssh_authorized_keys = concat([var.ssh_public_key], var.extra_ssh_authorized_keys)
  })

  metadata = {
    cluster = var.name_prefix
    role    = each.value.role
  }

  lifecycle {
    ignore_changes = [user_data]
  }
}

resource "openstack_lb_loadbalancer_v2" "api" {
  name          = "${var.name_prefix}-api"
  description   = "MKE 4 mothership: Kubernetes API, join API, ingress"
  vip_subnet_id = data.openstack_networking_subnet_v2.nodes.id
}

resource "openstack_networking_floatingip_v2" "api" {
  count = var.lb_floating_ip_pool == null ? 0 : 1
  pool  = var.lb_floating_ip_pool
}

resource "openstack_networking_floatingip_associate_v2" "api" {
  count       = var.lb_floating_ip_pool == null ? 0 : 1
  floating_ip = openstack_networking_floatingip_v2.api[0].address
  port_id     = openstack_lb_loadbalancer_v2.api.vip_port_id
}

resource "openstack_lb_listener_v2" "this" {
  for_each        = local.lb_ports
  name            = "${var.name_prefix}-${each.key}"
  protocol        = "TCP"
  protocol_port   = each.value.port
  loadbalancer_id = openstack_lb_loadbalancer_v2.api.id
}

resource "openstack_lb_pool_v2" "this" {
  for_each    = local.lb_ports
  name        = "${var.name_prefix}-${each.key}"
  protocol    = "TCP"
  lb_method   = "ROUND_ROBIN"
  listener_id = openstack_lb_listener_v2.this[each.key].id
}

# Short intervals so a controller is marked ONLINE soon after its API starts:
# joining controllers reach the first one through this load balancer.
resource "openstack_lb_monitor_v2" "this" {
  for_each    = local.lb_ports
  name        = "${var.name_prefix}-${each.key}"
  pool_id     = openstack_lb_pool_v2.this[each.key].id
  type        = "TCP"
  delay       = 5
  timeout     = 3
  max_retries = 2
}

resource "openstack_lb_member_v2" "this" {
  for_each      = local.lb_members
  name          = "${var.name_prefix}-${each.value.node}-${each.value.listener}"
  pool_id       = openstack_lb_pool_v2.this[each.value.listener].id
  address       = openstack_compute_instance_v2.node[each.value.node].access_ip_v4
  protocol_port = local.lb_ports[each.value.listener].member_port
  subnet_id     = data.openstack_networking_subnet_v2.nodes.id
}

locals {
  lb_address  = var.lb_floating_ip_pool == null ? openstack_lb_loadbalancer_v2.api.vip_address : openstack_networking_floatingip_v2.api[0].address
  api_address = var.external_address != "" ? var.external_address : local.lb_address
}
