terraform {
  required_version = ">= 1.8"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.38"
    }
  }
}

# The kubeconfig path comes from KUBE_CONFIG_PATH (scripts/with-kubeconfig.sh),
# not from a variable: the path is temporary, and a variable would be stored in
# the saved plan and differ at apply time.
provider "kubernetes" {}
