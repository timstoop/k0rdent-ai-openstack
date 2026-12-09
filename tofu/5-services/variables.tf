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
