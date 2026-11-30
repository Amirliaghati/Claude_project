variable "region" {
  type    = string
  default = "us-east-2"
}

variable "cluster_name" {
  type    = string
  default = "proto-eks"
}

variable "kubernetes_version" {
  description = "Keep on a STANDARD_SUPPORT version (extended support costs 6x). Check: aws eks describe-cluster-versions"
  type        = string
  default     = "1.36"
}

variable "admin_principal_arns" {
  description = "IAM users/roles that get cluster-admin (e.g. your IAM user). Set in the HCP workspace, not in git."
  type        = list(string)
  validation {
    condition     = length(var.admin_principal_arns) > 0
    error_message = "Set at least one admin principal ARN, or nobody can use kubectl on the cluster."
  }
}

variable "node_instance_type" {
  type    = string
  default = "t3.medium"
}
