terraform {
  required_version = ">= 1.8"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.38"
    }
  }
}

# Both read the kubeconfig path from KUBE_CONFIG_PATH (scripts/with-kubeconfig.sh),
# not from a variable: the path is temporary, and a variable would be stored in
# the saved plan and differ at apply time.
provider "helm" {}
provider "kubernetes" {}
