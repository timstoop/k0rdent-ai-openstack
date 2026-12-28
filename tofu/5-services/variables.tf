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
    # Run:ai open-source 3.0.28: control plane and cluster (public NGC repo, no API key).
    runai-control-plane = {
      repository = "https://helm.ngc.nvidia.com/nvidia/runai-oss"
      chart      = "control-plane"
      version    = "3.0.28"
    }
    runai-cluster = {
      repository = "https://helm.ngc.nvidia.com/nvidia/runai-oss"
      chart      = "runai-cluster"
      version    = "3.0.28"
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

variable "msr_runai_content_trust" {
  description = "Cosign content trust on the MSR project runai (msr-config.tf): true makes MSR refuse to serve unsigned artifacts from that project. Switch it on only when every image in the project is signed."
  type        = bool
  default     = false
}

variable "msr_proxy_cache_project" {
  description = "Name of a private MSR proxy-cache project for Docker Hub (msr-config.tf), or empty for none. Images from it are refused in Run:ai project namespaces (runai-restrict.tf), because MSR cannot limit what a proxy cache fetches."
  type        = string
  default     = ""

  validation {
    condition     = can(regex("^([a-z0-9]+([._-][a-z0-9]+)*)?$", var.msr_proxy_cache_project))
    error_message = "msr_proxy_cache_project must be a Harbor project name (lower case letters, digits, and . _ - between them) or empty."
  }
}

variable "msr_proxy_cache_quota_gib" {
  description = "Storage quota of the MSR proxy-cache project, in GiB."
  type        = number
  default     = 10
}

variable "msr_proxy_cache_guests" {
  description = "MSR user names that get the Guest role (pull only) on the proxy-cache project. The users must exist."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for u in var.msr_proxy_cache_guests : can(regex("^[A-Za-z0-9._-]+$", u))])
    error_message = "msr_proxy_cache_guests may hold only letters, digits, and . _ - per user name."
  }
}

variable "msr_gc_cron" {
  description = "Schedule for MSR garbage collection as a six-field cron (seconds first, UTC), for example \"0 0 3 * * 0\" for Sundays 03:00, or empty for no schedule. Untagged artifacts are kept."
  type        = string
  default     = ""

  validation {
    condition     = can(regex("^([0-9*/,-]+( [0-9*/,-]+){5})?$", var.msr_gc_cron))
    error_message = "msr_gc_cron must be six cron fields of digits and * / , - or empty."
  }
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

# --- Run:ai on the hosted child (runai-platform.tf)

variable "runai_admin_user" {
  description = "Run:ai admin login (an e-mail address), the username of the 1P item runai-admin."
  type        = string
  default     = "admin@k0rdent-poc.medicsh.de"
}

variable "runai_admin_password" {
  description = "Run:ai admin password (1P item runai-admin): at least 8 characters with upper case, lower case, a digit and one of !@#$%^&* (tenants-manager rejects other symbols such as . - _ as the special character)."
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("[A-Z]", var.runai_admin_password)) && can(regex("[a-z]", var.runai_admin_password)) && can(regex("[0-9]", var.runai_admin_password)) && can(regex("[!@#$%^&*]", var.runai_admin_password)) && length(var.runai_admin_password) >= 8
    error_message = "runai_admin_password needs upper case, lower case, a digit, one of !@#$%^&* and at least 8 characters."
  }
}

variable "runai_registry_policy_action" {
  description = "Action of the policy that limits Pods in Run:ai project namespaces to images from MSR (runai-restrict.tf): Audit reports violations, Deny refuses the Pod."
  type        = string
  default     = "Audit"

  validation {
    condition     = contains(["Audit", "Deny"], var.runai_registry_policy_action)
    error_message = "runai_registry_policy_action must be Audit or Deny."
  }
}

variable "runai_thanos_size" {
  description = "Volume size of the control plane's Thanos receiver (chart default 100Gi)."
  type        = string
  default     = "50Gi"
}

variable "runai_cluster_uid" {
  description = "uid of the cluster \"runai\" registered on the Run:ai control plane (scripts/runai-register.sh). Empty: the runai-cluster service is left out (and uninstalled if it was there)."
  type        = string
  default     = "0a11e90d-e52e-4f05-b5bf-3cb991771330"
}

variable "runai_bootstrap_token" {
  description = "Run:ai cluster bootstrap token (valid 2 h). The runai-cluster chart's hooks use it on every install and upgrade, so every plan needs a fresh one from scripts/runai-register.sh; never stored."
  type        = string
  default     = ""
  sensitive   = true
}

variable "cosign_public_key" {
  description = "Public key (PEM) of the cosign key pair that signs the images in MSR project runai (1P item cosign-runai-models)."
  type        = string
}
