variable "k0rdent_namespace" {
  description = "Namespace of k0rdent on the mothership. MKE 4 uses \"k0rdent\" (upstream k0rdent uses \"kcm-system\")."
  type        = string
  default     = "k0rdent"
}

variable "kgst_version" {
  description = "Version of the k0rdent generic service template chart (kgst) that creates each ServiceTemplate."
  type        = string
  default     = "2.0.3"
}

variable "catalog_service_templates" {
  description = <<-EOT
    ServiceTemplates from the k0rdent catalog (oci://ghcr.io/k0rdent/catalog/charts), as chart name => version.
    MKE 4 already ships cert-manager, ingress-nginx, the GPU Operator and an older kube-prometheus-stack
    (`kubectl -n k0rdent get servicetemplates`); these are the ones it lacks or ships too old.
  EOT
  type        = map(string)
  default = {
    # Kyverno: signature checks on the model images.
    kyverno = "3.10.0"
    # Knative Operator; it installs Knative Serving of the same version. Run:ai 3.0 needs Serving 1.21-1.23.
    knative-operator = "1.23.1"
    # Run:ai 3.0 needs kube-prometheus-stack 88.6.5 or later; MKE 4.2.2 ships 86.2.3.
    kube-prometheus-stack = "94.4.2"
    # Mirantis Secure Registry (Harbor) for the standalone child.
    msr = "4.13.9"
    # NVIDIA GPU Operator; Run:ai GPU fractions need 26.7.1 or later (MKE 4.2.2 ships 26.7.0).
    gpu-operator = "26.7.3"
  }
}

variable "upstream_service_templates" {
  description = "ServiceTemplates from upstream Helm repositories that are not in the k0rdent catalog: key => repository, chart and version."
  type = map(object({
    repository = string
    chart      = string
    version    = string
  }))
  default = {
    # An NFS server backed by a Cinder volume, with a provisioner for ReadWriteMany volumes
    # (Run:ai workloads need shared storage; Cinder is ReadWriteOnce only).
    nfs = {
      repository = "https://kubernetes-sigs.github.io/nfs-ganesha-server-and-external-provisioner"
      chart      = "nfs-server-provisioner"
      version    = "1.8.0"
    }
  }
}

# --- MSR access (msr-access.tf)

variable "external_network_name" {
  description = "External network that holds the MSR floating IP; the same network as the msr child's API floating IP."
  type        = string
}

variable "dns_zone" {
  description = "Designate zone for the service names, without the trailing dot."
  type        = string
  default     = "k0rdent-poc.medicsh.de"
}

variable "msr_cluster_name" {
  description = "Name of the standalone child that runs MSR (its ClusterDeployment label k0rdent.mirantis.com/child)."
  type        = string
  default     = "msr"
}

variable "cert_manager_template" {
  description = "ServiceTemplate for cert-manager; MKE 4.2.2 ships it."
  type        = string
  default     = "cert-manager-1-21-2"
}

variable "ingress_nginx_template" {
  description = "ServiceTemplate for ingress-nginx; MKE 4.2.2 ships it."
  type        = string
  default     = "ingress-nginx-4-14-5"
}

variable "msr_retain_storage_class" {
  description = "StorageClass on the msr child for MSR's registry and database volumes (kept when the PVC goes). The other MSR volumes use the child's default class."
  type        = string
  default     = "csi-cinder-sc-retain"
}

# --- Secrets for the msr child (msr-secrets.tf), from 1Password via .env.op

variable "root_ca_cert" {
  description = "PEM certificate of the private root CA (1P item k0rdent-poc-root-ca, field tls.crt)."
  type        = string
}

variable "root_ca_key" {
  description = "PEM private key of the private root CA (1P item k0rdent-poc-root-ca, field tls.key)."
  type        = string
  sensitive   = true
}

variable "msr_admin_password" {
  description = "Password of MSR's local admin user (1P item msr-admin)."
  type        = string
  sensitive   = true
}

variable "msr_secret_key" {
  description = "MSR secret key for encrypting stored secrets: exactly 16 characters (1P item msr-admin)."
  type        = string
  sensitive   = true

  validation {
    condition     = length(var.msr_secret_key) == 16
    error_message = "msr_secret_key must be exactly 16 characters."
  }
}

variable "msr_config_image" {
  description = "Image with sh and curl for the Job that applies Harbor settings on the msr child."
  type        = string
  default     = "quay.io/curl/curl:8.11.1"
}

variable "hosted_cluster_name" {
  description = "Name of the hosted-control-plane child cluster (tofu/4-children), which gets the registry trust."
  type        = string
  default     = "runai"
}

variable "node_trust_image" {
  description = "Image with a POSIX shell (cmp, cp, mv) for the DaemonSet that writes the containerd trust files."
  type        = string
  default     = "quay.io/curl/curl:8.11.1"
}

variable "gpu_driver_version" {
  description = "NVIDIA driver container version (nvcr.io/nvidia/driver, <version>-ubuntu24.04). Run:ai GPU fractions need branch r615 or later."
  type        = string
  default     = "615.71.10"
}

variable "msr_runai_robot_secret" {
  description = "Secret of the MSR robot robot$runai+pull (1P item msr-robot-runai): 8 to 128 characters with upper case, lower case and a digit."
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("[A-Z]", var.msr_runai_robot_secret)) && can(regex("[a-z]", var.msr_runai_robot_secret)) && can(regex("[0-9]", var.msr_runai_robot_secret)) && length(var.msr_runai_robot_secret) >= 8
    error_message = "msr_runai_robot_secret needs upper case, lower case and a digit, and at least 8 characters."
  }
}
