output "ecr_repository_url" {
  value = aws_ecr_repository.app.repository_url
}

output "gha_role_arn" {
  description = "Put this in the GitHub Actions workflow (aws-actions/configure-aws-credentials role-to-assume)"
  value       = aws_iam_role.gha_ecr_push.arn
}
