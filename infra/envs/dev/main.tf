module "network" {
  source = "../../modules/network"
  prefix = var.prefix
}

module "messaging" {
  source = "../../modules/messaging"
  prefix = var.prefix
}

# Les sorties de messaging deviennent les entrées de functions
module "functions" {
  source = "../../modules/functions"
  prefix = var.prefix

  create_order_zip     = "${var.functions_dir}/create-order/create-order.zip"
  process_order_source = "${var.functions_dir}/process-order/handler.py"

  queue_url              = module.messaging.orders_queue_url
  queue_arn              = module.messaging.orders_queue_arn
  orders_table_name      = module.messaging.orders_table_name
  orders_table_arn       = module.messaging.orders_table_arn
  idempotency_table_name = module.messaging.idempotency_table_name
  idempotency_table_arn  = module.messaging.idempotency_table_arn
  stream_name            = module.messaging.stream_name
  stream_arn             = module.messaging.stream_arn
}
