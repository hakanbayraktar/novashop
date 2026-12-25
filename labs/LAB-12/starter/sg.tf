# AWS CLI ile elle açılan security group'un Terraform karşılığı
resource "aws_security_group" "manual" {
  name        = "novashop-lab12-app"
  description = "LAB-12 uygulama security group"
  vpc_id      = module.vpc.vpc_id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = [module.vpc.vpc_cidr_block]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "novashop-lab12-app"
  }
}
