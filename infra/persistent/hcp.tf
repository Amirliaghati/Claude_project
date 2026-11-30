# Lets HCP Terraform runs authenticate to AWS with short-lived OIDC credentials
# ("dynamic provider credentials") instead of stored access keys.
#
# Bootstrap order (chicken-and-egg): apply this stack ONCE from your laptop with local state,
# then add the cloud block and migrate state to HCP Terraform. See docs/ARCHITECTURE.md.

variable "hcp_tf_organization" {
  description = "HCP Terraform organization name"
  type        = string
  default     = "a-liaghati-org"
}

variable "hcp_tf_project" {
  description = "HCP Terraform project whose workspaces may assume the role"
  type        = string
  default     = "eks-argocd-prototype"
}

resource "aws_iam_openid_connect_provider" "hcp_terraform" {
  url            = "https://app.terraform.io"
  client_id_list = ["aws.workload.identity"]
}

data "aws_iam_policy_document" "hcp_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.hcp_terraform.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "app.terraform.io:aud"
      values   = ["aws.workload.identity"]
    }
    # Any workspace in this one project of this one organization, plan and apply phases.
    condition {
      test     = "StringLike"
      variable = "app.terraform.io:sub"
      values   = ["organization:${var.hcp_tf_organization}:project:${var.hcp_tf_project}:workspace:*:run_phase:*"]
    }
  }
}

resource "aws_iam_role" "hcp_terraform" {
  name                 = "hcp-terraform-${var.hcp_tf_project}"
  assume_role_policy   = data.aws_iam_policy_document.hcp_trust.json
  max_session_duration = 7200
}

# Prototype shortcut: these stacks create VPCs, EKS and IAM roles, which needs broad rights.
# In a real setup, scope this down (separate plan/apply roles, permission boundaries).
resource "aws_iam_role_policy_attachment" "hcp_terraform_admin" {
  role       = aws_iam_role.hcp_terraform.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

output "hcp_run_role_arn" {
  description = "Set as TFC_AWS_RUN_ROLE_ARN in the HCP Terraform variable set"
  value       = aws_iam_role.hcp_terraform.arn
}
