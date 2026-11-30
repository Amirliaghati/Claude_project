# Ephemeral stack: create at the start of a session, destroy at the end (~$0.25/hr while up).
#   - VPC: 2 AZs, public + private subnets, ONE NAT gateway
#   - EKS cluster with a managed node group (2 x t3.medium)
#   - IAM role (via EKS Pod Identity) for the AWS Load Balancer Controller

terraform {
  required_version = ">= 1.9"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project   = "eks-argocd-prototype"
      Stack     = "cluster"
      ManagedBy = "terraform"
    }
  }
}

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 2)
}

# ---------- VPC ----------

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.0"

  name = var.cluster_name
  cidr = "10.0.0.0/16"
  azs  = local.azs

  public_subnets  = ["10.0.0.0/24", "10.0.1.0/24"]
  private_subnets = ["10.0.10.0/24", "10.0.11.0/24"]

  enable_nat_gateway = true
  single_nat_gateway = true # cost saver: one NAT for both AZs (not HA)

  # Tags the AWS Load Balancer Controller uses to discover where to place load balancers
  public_subnet_tags  = { "kubernetes.io/role/elb" = 1 }
  private_subnet_tags = { "kubernetes.io/role/internal-elb" = 1 }
}

# ---------- EKS ----------

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.0"

  name               = var.cluster_name
  kubernetes_version = var.kubernetes_version

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  # Reach the API server from your laptop. Prototype only; restrict CIDRs or go private in real setups.
  endpoint_public_access = true

  # Access entries (not aws-auth ConfigMap). Terraform runs on your laptop, so you (the creator)
  # get cluster-admin; admin_principal_arns can add more admins (e.g. a teammate or CI role).
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = true

  access_entries = {
    for i, arn in var.admin_principal_arns : "admin-${i}" => {
      principal_arn = arn
      policy_associations = {
        admin = {
          policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = { type = "cluster" }
        }
      }
    }
  }

  # Cost savers for a throwaway cluster:
  # - no customer-managed KMS key (EKS still encrypts secrets with an AWS-owned key by default);
  #   a new CMK every session would leave a key pending deletion each time.
  # - no control-plane logs to CloudWatch (audit logs add ingestion cost).
  create_kms_key              = false
  encryption_config           = null
  enabled_log_types           = []
  create_cloudwatch_log_group = false

  addons = {
    vpc-cni                = { before_compute = true }
    eks-pod-identity-agent = { before_compute = true }
    kube-proxy             = {}
    coredns                = {}
  }

  eks_managed_node_groups = {
    default = {
      ami_type       = "AL2023_x86_64_STANDARD"
      instance_types = [var.node_instance_type]
      capacity_type  = "ON_DEMAND" # switch to "SPOT" for ~60-70% cheaper nodes

      min_size     = 1
      max_size     = 3
      desired_size = 2
    }
  }
}

# ---------- AWS Load Balancer Controller IAM (Pod Identity) ----------
# The controller itself is installed with Helm by scripts/up.ps1; this only creates its AWS permissions.

module "lb_controller_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.0"

  name                            = "${var.cluster_name}-aws-lbc"
  attach_aws_lb_controller_policy = true

  associations = {
    this = {
      cluster_name    = module.eks.cluster_name
      namespace       = "kube-system"
      service_account = "aws-load-balancer-controller"
    }
  }
}
