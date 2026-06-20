###############################################################################
# environments/staging/backend.tf
#
# Terraform remote state backend for the staging environment.
###############################################################################

terraform {
  backend "s3" {
    bucket         = "dx-netops-tfstate-123456789012"
    key            = "staging/databases/terraform.tfstate"
    region         = "us-east-1"
    encrypt        = true
    dynamodb_table = "dx-netops-tfstate-locks"
  }
}
