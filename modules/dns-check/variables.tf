variable "host" {
  description = "Публічне ім'я, яке має вести на ingress LB"
  type        = string
}

variable "ingress_hostname" {
  description = "DNS-ім'я ingress LB, на яке має вказувати CNAME"
  type        = string
}
