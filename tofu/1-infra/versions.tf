terraform {
  required_version = ">= 1.8"

  required_providers {
    openstack = {
      source  = "terraform-provider-openstack/openstack"
      version = "~> 3.5"
    }
  }
}

# Authentication comes from the OS_* environment variables (an application
# credential), resolved from 1Password by `op run`. See docs/secrets.md.
provider "openstack" {}
