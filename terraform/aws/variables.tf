variable "state_passphrase" {
  description = "Passphrase for OpenTofu state and plan encryption. Set via TF_VAR_state_passphrase."
  type        = string
  sensitive   = true
}

variable "ci" {
  description = "Which CI role to sign in as: plan (PRs, read-only) or apply (main). Set by the aws jobs."
  type        = string

  validation {
    condition     = contains(["plan", "apply"], var.ci)
    error_message = "Either plan or apply."
  }
}

variable "aws_jwt" {
  description = "GitHub Actions OIDC token with audience sts.amazonaws.com. Set by the aws jobs."
  type        = string
  sensitive   = true
  ephemeral   = true
}
