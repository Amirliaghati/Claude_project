# S3 bucket that holds Terraform state for both stacks (infra/persistent and infra/cluster).
# Locking uses S3 conditional writes (backend "s3" use_lockfile = true); no DynamoDB table needed.
#
# Bootstrap: this bucket is created with local state first, then this stack's own state is
# migrated into it (terraform init -migrate-state). See docs/ARCHITECTURE.md.

resource "aws_s3_bucket" "tfstate" {
  bucket = "eks-argocd-proto-tfstate-b99927cc" # random suffix: bucket names are global

  lifecycle {
    prevent_destroy = true # losing state = Terraform forgets what it created
  }
}

resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  versioning_configuration {
    status = "Enabled" # every state write is kept as a version -> easy rollback
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket                  = aws_s3_bucket.tfstate.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  rule {
    id     = "expire-old-state-versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }
}

output "tfstate_bucket" {
  value = aws_s3_bucket.tfstate.bucket
}
