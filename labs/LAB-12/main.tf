# Terraform Registry'deki hazır VPC modülü
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.0"

  name = "novashop-lab12-vpc"
  cidr = "10.12.0.0/16"

  azs            = ["us-east-1a", "us-east-1b"]
  public_subnets = ["10.12.1.0/24", "10.12.2.0/24"]

  # NAT Gateway saatlik ücretlidir; bu labda gerekmez
  enable_nat_gateway = false
}
