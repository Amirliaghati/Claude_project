variable "region" {
  type    = string
  default = "us-east-2"
}

variable "app_name" {
  type    = string
  default = "demo-app"
}

variable "github_repo" {
  description = "owner/name of the GitHub repo whose Actions may push to ECR"
  type        = string
  default     = "Amirliaghati/Claude_project"
}
