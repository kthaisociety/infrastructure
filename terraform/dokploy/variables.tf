variable "state_passphrase" {
  description = "Passphrase for OpenTofu state and plan encryption. Set via TF_VAR_state_passphrase."
  type        = string
  sensitive   = true
}

variable "openbao_initialized" {
  # True since OpenBao was initialized on 2026-10-01. On a fresh host (empty data volume, disaster recovery)
  # both are false until it's initialized or restored again: tofu.yml's disaster recovery stage
  # 1-install-private sets them. An uninitialized OpenBao on dokploy-network can be initialized by any
  # container there.
  description = "OpenBao has been initialized by hand (runbook Part B). False keeps it off dokploy-network."
  type        = bool
  default     = true
}

variable "openbao_public" {
  description = "Route bao.kthais.com to OpenBao. Needs openbao_initialized."
  type        = bool
  default     = true
}

variable "openbao_configured" {
  # False in the very first build's early passes, before terraform/openbao has ever applied: there's no
  # terraform/openbao state to read then, and reading a missing state is an error. Also false in both
  # disaster recovery stages (tofu.yml): the state is there, but its provider token may be newer than the
  # restored snapshot, so it waits for the normal run's terraform/openbao apply.
  description = "terraform/openbao has applied at least once, so snapshots.tf can read its state."
  type        = bool
  default     = true
}
