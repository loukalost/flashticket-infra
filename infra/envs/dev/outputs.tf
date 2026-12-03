output "create_order_url" { value = module.functions.create_order_url }
output "queue_url" { value = module.messaging.orders_queue_url }
output "dlq_url" { value = module.messaging.dlq_url }
output "vpc_id" { value = module.network.vpc_id }
