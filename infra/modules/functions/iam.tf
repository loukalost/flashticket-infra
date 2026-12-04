# Rôles du jour 1 (corrige-td1/iam), un par fonction, complétés pour le jour 2.
data "aws_iam_policy_document" "assume_lambda" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

# ---------- create-order : publier dans la file, rien d'autre ----------
resource "aws_iam_role" "create_order" {
  name               = "${var.prefix}-create-order"
  assume_role_policy = data.aws_iam_policy_document.assume_lambda.json
}

data "aws_iam_policy_document" "create_order" {
  statement {
    sid       = "PublishOrderToQueue"
    actions   = ["sqs:SendMessage"]
    resources = [var.queue_arn]
  }
  statement {
    sid       = "Logs"
    actions   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "create_order" {
  name   = "${var.prefix}-create-order"
  role   = aws_iam_role.create_order.id
  policy = data.aws_iam_policy_document.create_order.json
}

# ---------- process-order : consommer la file, écrire tables et flux ----------
resource "aws_iam_role" "process_order" {
  name               = "${var.prefix}-process-order"
  assume_role_policy = data.aws_iam_policy_document.assume_lambda.json
}

data "aws_iam_policy_document" "process_order" {
  statement {
    sid       = "ConsumeOrdersQueue"
    actions   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
    resources = [var.queue_arn]
  }
  statement {
    sid       = "WriteOrdersTable"
    actions   = ["dynamodb:PutItem"]
    resources = [var.orders_table_arn]
  }
  statement {
    sid       = "IdempotencyTable"
    actions   = ["dynamodb:PutItem", "dynamodb:GetItem", "dynamodb:UpdateItem"]
    resources = [var.idempotency_table_arn]
  }
  statement {
    sid       = "PublishSales"
    actions   = ["kinesis:PutRecord"]
    resources = [var.stream_arn]
  }
  statement {
    sid       = "Logs"
    actions   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "process_order" {
  name   = "${var.prefix}-process-order"
  role   = aws_iam_role.process_order.id
  policy = data.aws_iam_policy_document.process_order.json
}
