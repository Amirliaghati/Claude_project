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

variable "node_instance_type" {
  type    = string
  default = "t3.medium"
}
