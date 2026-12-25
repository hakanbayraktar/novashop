output "vpc_id" {
  description = "Modülün oluşturduğu VPC"
  value       = module.vpc.vpc_id
}

output "public_subnet_ids" {
  description = "Modülün oluşturduğu public subnet'ler"
  value       = module.vpc.public_subnets
}
