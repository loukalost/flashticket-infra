variable "prefix" {
  type = string
}

variable "vpc_cidr" {
  type    = string
  default = "10.0.0.0/16"
}

variable "zones" {
  description = "Deux zones de disponibilité"
  type        = list(string)
  default     = ["eu-west-3a", "eu-west-3b"]
}

variable "app_port" {
  type    = number
  default = 8443
}

variable "data_port" {
  description = "Port du magasin de données"
  type        = number
  default     = 5432
}
