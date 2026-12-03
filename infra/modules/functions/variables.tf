variable "prefix" { type = string }

variable "create_order_zip" {
  description = "Chemin du zip de create-order (construit par npm run package)"
  type        = string
}

variable "process_order_source" {
  description = "Chemin du fichier handler.py de process-order"
  type        = string
}

variable "lambda_timeout" {
  type    = number
  default = 10
}

variable "batch_size" {
  type    = number
  default = 10
}

# Valeurs reçues du module messaging (sorties branchées dans envs/dev)
variable "queue_url" { type = string }
variable "queue_arn" { type = string }
variable "orders_table_name" { type = string }
variable "orders_table_arn" { type = string }
variable "idempotency_table_name" { type = string }
variable "idempotency_table_arn" { type = string }
variable "stream_name" { type = string }
variable "stream_arn" { type = string }
