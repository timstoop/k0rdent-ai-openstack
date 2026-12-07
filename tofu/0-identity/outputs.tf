output "ids" {
  description = "Application credential IDs by purpose (tofu, ccm). Not secret."
  value       = { for k, c in openstack_identity_application_credential_v3.this : k => c.id }
}
