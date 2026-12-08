# Phase 0: the two application credentials the later phases log in with.
# The secrets are generated in the password manager and passed in through
# write-only attributes, so they are kept out of tofu state and plan files.
# The IDs are outputs; `task identity:apply` writes them back to the password
# manager.

locals {
  secrets = {
    tofu = var.tofu_appcred_secret
    ccm  = var.ccm_appcred_secret
  }
  descriptions = {
    tofu = "tofu: mothership OpenStack resources"
    ccm  = "OpenStack CCM and Cinder CSI on the mothership"
  }
}

resource "openstack_identity_application_credential_v3" "this" {
  for_each = toset(["tofu", "ccm"])

  name              = "${var.name_prefix}-${each.key}"
  description       = local.descriptions[each.key]
  roles             = var.roles
  expires_at        = var.expires_at
  unrestricted      = false
  secret_wo         = local.secrets[each.key]
  secret_wo_version = var.secret_version
}
