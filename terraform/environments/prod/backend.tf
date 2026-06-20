terraform {
  backend "s3" {
    bucket         = "nbajpai-dx-netops-tfstate"
    key            = "dbdops/prod/terraform.tfstate"
    region         = "us-east-1"
    encrypt        = true
    dynamodb_table = "terraform-state-lock"
  }
}
