# Phase 3: cluster add-ons on the mothership. Kept in its own state, apart
# from tofu/1-infra that creates the nodes, so the helm provider never depends
# on a cluster created in the same apply.
#
# The cloud-config Secret both charts read (kube-system/openstack-cloud-config)
# is created beforehand by `task addons:secret`, outside tofu, so the
# application credential never enters tofu state.

terraform {
  required_version = ">= 1.8"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
  }
}

variable "kubeconfig" {
  description = "Path to the cluster-admin kubeconfig; the Taskfile passes a temporary copy from 1Password."
  type        = string
}

variable "cpo_chart_version" {
  description = "Version of the cloud-provider-openstack charts. Its minor version follows the Kubernetes minor version (MKE 4.2.2: Kubernetes 1.35)."
  type        = string
  default     = "2.35.0"
}

provider "helm" {
  kubernetes = {
    config_path = var.kubeconfig
  }
}

locals {
  cpo_repository = "https://kubernetes.github.io/cloud-provider-openstack"
}

resource "helm_release" "ccm" {
  name       = "openstack-ccm"
  namespace  = "kube-system"
  repository = local.cpo_repository
  chart      = "openstack-cloud-controller-manager"
  version    = var.cpo_chart_version
  values     = [file("${path.module}/values-ccm.yaml")]
}

resource "helm_release" "cinder_csi" {
  name       = "openstack-cinder-csi"
  namespace  = "kube-system"
  repository = local.cpo_repository
  chart      = "openstack-cinder-csi"
  version    = var.cpo_chart_version
  values     = [file("${path.module}/values-cinder-csi.yaml")]
}
