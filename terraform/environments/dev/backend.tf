###############################################################################
# environments/dev/backend.tf
#
# Terraform remote state backend configuration for the dev environment.
#
# S3 backend provides:
#   - Shared state for team collaboration
#   - DynamoDB locking to prevent concurrent applies
#   - Server-side encryption for state file security
#
# One-time setup (run once per AWS account):
#   aws s3 mb s3://dx-netops-tfstate-123456789012 --region us-east-1
#   aws s3api put-bucket-versioning \
#     --bucket dx-netops-tfstate-123456789012 \
#     --versioning-configuration Status=Enabled
#   aws dynamodb create-table \
#     --table-name dx-netops-tfstate-locks \
#     --attribute-definitions AttributeName=LockID,AttributeType=S \
#     --key-schema AttributeName=LockID,KeyType=HASH \
#     --billing-mode PAY_PER_REQUEST \
#     --region us-east-1
###############################################################################

terraform {
  backend "s3" {
    bucket         = "dx-netops-tfstate-123456789012"
    key            = "dev/databases/terraform.tfstate"
    region         = "us-east-1"
    encrypt        = true
    dynamodb_table = "dx-netops-tfstate-locks"

    # Workspace prefix — used if you run 'terraform workspace new dev'
    # workspace_key_prefix = "env"
  }
}
