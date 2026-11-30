terraform {
  backend "s3" {
    bucket       = "eks-argocd-proto-tfstate-b99927cc" # created by infra/persistent/state.tf
    key          = "cluster/terraform.tfstate"
    region       = "us-east-2"
    encrypt      = true
    use_lockfile = true # S3-native state locking
  }
}
