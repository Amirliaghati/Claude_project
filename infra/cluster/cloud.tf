# State and runs live in HCP Terraform (CLI-driven workflow): you run terraform locally,
# the plan/apply executes in HCP and authenticates to AWS via OIDC.
# Organization comes from the TF_CLOUD_ORGANIZATION environment variable.
terraform {
  cloud {
    workspaces {
      project = "eks-argocd-prototype"
      name    = "proto-cluster"
    }
  }
}
