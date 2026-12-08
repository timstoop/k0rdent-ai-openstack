variable "k0rdent_namespace" {
  description = "Namespace of k0rdent on the mothership. MKE 4 uses \"k0rdent\" (upstream k0rdent uses \"kcm-system\")."
  type        = string
  default     = "k0rdent"
}

variable "credential_name" {
  description = "The k0rdent Credential for OpenStack, created by `task addons:k0rdent`."
  type        = string
  default     = "openstack-cluster-identity-cred"
}

# --- Site settings (from the settings item through .env.op)

variable "name_prefix" {
  description = "Prefix of the mothership's resources. The child clusters reuse its Nova keypair, \"<name_prefix>-key\"."
  type        = string
}

variable "region" {
  description = "OpenStack region."
  type        = string
}

variable "network_name" {
  description = "Existing network the hosted-control-plane child's workers attach to (the mothership's network)."
  type        = string
}

variable "subnet_name" {
  description = "Existing subnet on that network."
  type        = string
}

variable "router_name" {
  description = "Existing router of that network."
  type        = string
}

variable "image_name" {
  description = "Name of the Ubuntu 24.04 image for the child nodes. The templates select images by name, so it must match exactly one image."
  type        = string
}

variable "external_network_name" {
  description = "External network for the standalone child: its router's gateway and the floating IP of its API load balancer."
  type        = string
}

# --- Hosted control plane child (control plane as pods on the mothership)

variable "hosted_cluster_name" {
  description = "Name of the hosted-control-plane child cluster."
  type        = string
  default     = "runai"
}

variable "hosted_template" {
  description = "ClusterTemplate for the hosted-control-plane child (`kubectl -n k0rdent get clustertemplates`)."
  type        = string
  default     = "openstack-hosted-cp-1-0-31"
}

variable "hosted_worker_flavor" {
  description = "Flavor of the hosted child's workers. The template has one worker pool, so every worker gets this flavor."
  type        = string
}

variable "hosted_worker_count" {
  description = "Number of workers of the hosted child."
  type        = number
  default     = 1
}

variable "hosted_cpu_worker_flavor" {
  description = "Flavor of an extra CPU-only worker pool for the hosted child (cpu_pool.tf). Empty: no extra pool."
  type        = string
  default     = ""
}

variable "hosted_cpu_worker_count" {
  description = "Number of workers in that extra pool."
  type        = number
  default     = 1
}

# --- Standalone child (own control plane VMs, own network)

variable "standalone_cluster_name" {
  description = "Name of the standalone child cluster."
  type        = string
  default     = "msr"
}

variable "standalone_template" {
  description = "ClusterTemplate for the standalone child (`kubectl -n k0rdent get clustertemplates`)."
  type        = string
  default     = "openstack-standalone-cp-1-0-37"
}

variable "standalone_controller_flavor" {
  description = "Flavor of the standalone child's control plane nodes."
  type        = string
}

variable "standalone_controller_count" {
  description = "Number of control plane nodes of the standalone child (1, or 3 for an HA etcd)."
  type        = number
  default     = 1
}

variable "standalone_worker_flavor" {
  description = "Flavor of the standalone child's workers."
  type        = string
}

variable "standalone_worker_count" {
  description = "Number of workers of the standalone child; 0 runs workloads on the control plane nodes."
  type        = number
  default     = 1
}

variable "standalone_subnet_cidr" {
  description = "CIDR of the network CAPO creates for the standalone child. Pick a range that does not overlap anything the child must reach."
  type        = string
  default     = "10.6.0.0/24"
}

variable "standalone_dns_nameservers" {
  description = "DNS servers for that network. Empty leaves the subnet without DNS servers, and then the nodes cannot download k0s; use the ones of the mothership's subnet."
  type        = list(string)
  default     = []
}
