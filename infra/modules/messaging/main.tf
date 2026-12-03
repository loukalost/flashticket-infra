# File de lettres mortes : reçoit les messages qui ont échoué max_receive_count fois
resource "aws_sqs_queue" "dlq" {
  name = "${var.prefix}-orders-dlq"
}

# File principale, reliée à la DLQ (jsonencode remplace les échappements du script shell)
resource "aws_sqs_queue" "orders" {
  name                       = "${var.prefix}-orders"
  visibility_timeout_seconds = var.visibility_timeout
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = var.max_receive_count
  })
}

# Table des commandes : clé orderId
resource "aws_dynamodb_table" "orders" {
  name         = "orders"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "orderId"

  attribute {
    name = "orderId"
    type = "S"
  }
}

# Table d'idempotence : clé pk + expiration automatique sur le champ ttl
resource "aws_dynamodb_table" "idempotency" {
  name         = "idempotency"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "pk"

  attribute {
    name = "pk"
    type = "S"
  }

  ttl {
    attribute_name = var.idempotency_ttl_attribute
    enabled        = true
  }
}

# Flux des événements OrderConfirmed
resource "aws_kinesis_stream" "sales" {
  name        = "${var.prefix}-sales"
  shard_count = var.stream_shard_count
}
