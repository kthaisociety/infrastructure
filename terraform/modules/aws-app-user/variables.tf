variable "name" {
  description = "The app's name, as in terraform/openbao/projects.yaml. Also its IAM user's name."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]*$", var.name))
    error_message = "Lowercase letters, digits and hyphens, starting with a letter."
  }
}

variable "sender" {
  description = "The address the app sends email as, and the only one it may send as."
  type        = string

  validation {
    condition     = endswith(var.sender, "@kthais.com")
    error_message = "An address at kthais.com, the domain SES sends for."
  }
}
