terraform {
  # S3 backend'in kendi kilidi (use_lockfile) için en az 1.11
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Bucket adı her hesapta farklıdır; init sırasında -backend-config ile verilir
  backend "s3" {
    key          = "lab12/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = "us-east-1"

  default_tags {
    tags = {
      Project = "NovaShop"
      Lab     = "LAB-12"
    }
  }
}
