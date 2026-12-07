variable "name_prefix" {
  description = "Prefix for the credential names: <prefix>-tofu and <prefix>-ccm."
  type        = string
}

variable "tofu_appcred_secret" {
  description = "Secret for the tofu application credential, generated in the password manager."
  type        = string
  sensitive   = true
  ephemeral   = true
}

variable "ccm_appcred_secret" {
  description = "Secret for the CCM and Cinder CSI application credential, generated in the password manager."
  type        = string
  sensitive   = true
  ephemeral   = true
}

variable "secret_version" {
  description = "Raise this after changing a secret in the password manager; both credentials are then recreated with new IDs."
  type        = number
  default     = 1
}

variable "roles" {
  description = "Project roles each credential gets. Your login must hold all of them."
  type        = list(string)
  default     = ["member", "load-balancer_member"]
}

variable "expires_at" {
  description = "Expiry of both credentials (RFC 3339, UTC)."
  type        = string
  default     = "2027-01-15T00:00:00Z"
}
