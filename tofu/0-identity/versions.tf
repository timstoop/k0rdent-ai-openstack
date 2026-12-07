terraform {
  # Write-only attributes and ephemeral variables need OpenTofu 1.11.
  required_version = ">= 1.11"

  required_providers {
    openstack = {
      source = "terraform-provider-openstack/openstack"
      # 3.5.1 adds secret_wo to the application credential resource.
      version = "~> 3.5, >= 3.5.1"
    }
  }
}

# Authentication comes from OS_* environment variables with your own project
# login (password), set by scripts/identity-env.sh. An application credential
# cannot create other application credentials unless it is unrestricted.
provider "openstack" {}
