variable "region" {
  type    = string
  default = "eu-west-3"
}

variable "localstack_endpoint" {
  type    = string
  default = "http://localhost:4566"
}

variable "prefix" {
  type    = string
  default = "flashticket"
}

variable "functions_dir" {
  description = "Dossier qui contient create-order/ et process-order/"
  type        = string
}
