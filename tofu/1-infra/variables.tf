# Every site-specific value is a variable without a default. Set them as
# TF_VAR_<name> in .env.op (see .env.op.example and docs/secrets.md).

variable "name_prefix" {
  description = "Prefix for every resource name, for example 'k0ai-mothership'."
  type        = string
}

variable "network_name" {
  description = "Name of the existing OpenStack network the nodes attach to."
  type        = string
}

variable "subnet_name" {
  description = "Name of the existing subnet on that network. Its CIDR is the only source the security group admits."
  type        = string
}

variable "image_id" {
  description = "ID of the Ubuntu 24.04 image for the nodes."
  type        = string
}

variable "controller_flavor" {
  description = "Flavor for controller nodes (MKE 4 minimum: 4 vCPU, 16 GB RAM)."
  type        = string
}

variable "worker_flavor" {
  description = "Flavor for worker nodes (MKE 4 minimum: 2 vCPU, 8 GB RAM)."
  type        = string
}

variable "controller_count" {
  description = "Number of controllers: 1, or 3 for an HA etcd quorum."
  type        = number
  default     = 3

  validation {
    condition     = contains([1, 3], var.controller_count)
    error_message = "controller_count must be 1 or 3."
  }
}

variable "worker_count" {
  description = "Number of worker nodes (0-10)."
  type        = number
  default     = 3

  validation {
    condition     = var.worker_count >= 0 && var.worker_count <= 10
    error_message = "worker_count must be between 0 and 10."
  }
}

variable "boot_from_volume" {
  description = "Boot every node from a Cinder volume (volume_size, volume_type). False boots from the flavor's local root disk instead and uses no Cinder volume per node. Changing it replaces every node."
  type        = bool
  default     = true
}

variable "volume_size" {
  description = "Boot volume size in GB for every node (boot_from_volume): the OS, container images, etcd on the controllers and logs."
  type        = number
  default     = 60
}

variable "volume_type" {
  description = "Cinder volume type for the boot volumes; null uses the project default."
  type        = string
  default     = null
}

variable "ssh_public_key" {
  description = "Public SSH key registered as the Nova keypair. The private key stays in 1Password or an SSH agent."
  type        = string
}

variable "extra_ssh_authorized_keys" {
  description = "Further public keys allowed on the nodes through cloud-init, for example a hardware key."
  type        = list(string)
  default     = []
}

variable "ssh_bastion_address" {
  description = "SSH jump host mkectl uses to reach the nodes; empty when they are reachable directly."
  type        = string
  default     = ""
}

variable "ssh_bastion_user" {
  description = "Login on the SSH jump host."
  type        = string
  default     = "ubuntu"
}

variable "lb_floating_ip_pool" {
  description = "External network for a floating IP on the API load balancer; null keeps the load balancer internal."
  type        = string
  default     = null
}

variable "ccm_floating_network_name" {
  description = "External network the cloud controller manager takes floating IPs from for LoadBalancer Services; null keeps those load balancers internal."
  type        = string
  default     = null
}

variable "external_address" {
  description = "DNS name of the API/dashboard endpoint; empty uses the load balancer address."
  type        = string
  default     = ""
}

variable "mke_version" {
  description = "MKE 4 version written into the mkectl config. Check the latest release in the MKE 4 release notes."
  type        = string
  default     = "v4.2.2"
}
