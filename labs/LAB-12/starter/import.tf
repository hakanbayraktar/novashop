variable "manual_sg_id" {
  type        = string
  description = "State'e alınacak security group'un ID'si"
}

# Var olan kaynağı koddaki adrese bağlar; yeni kaynak oluşturmaz
import {
  to = aws_security_group.manual
  id = var.manual_sg_id
}
