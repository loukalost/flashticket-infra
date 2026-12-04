# ---------- create-order (Node.js) ----------
resource "aws_lambda_function" "create_order" {
  function_name    = "create-order"
  role             = aws_iam_role.create_order.arn
  runtime          = "nodejs20.x"
  handler          = "index.handler"
  filename         = var.create_order_zip
  source_code_hash = filebase64sha256(var.create_order_zip) # redéploie si le code change
  timeout          = var.lambda_timeout
  memory_size      = var.lambda_memory_mb # TD4 levier 1 : 128 -> 512 Mo (moins cher ET plus rapide)

  environment {
    variables = {
      QUEUE_URL = var.queue_url
    }
  }
}

# Adresse HTTP publique (local uniquement : aucune authentification)
resource "aws_lambda_function_url" "create_order" {
  function_name      = aws_lambda_function.create_order.function_name
  authorization_type = "NONE"
}

# ---------- process-order (Python) ----------
data "archive_file" "process_order" {
  type        = "zip"
  source_file = var.process_order_source
  output_path = "${path.module}/build/process-order.zip"
}

resource "aws_lambda_function" "process_order" {
  function_name    = "process-order"
  role             = aws_iam_role.process_order.arn
  runtime          = "python3.12"
  handler          = "handler.handler"
  filename         = data.archive_file.process_order.output_path
  source_code_hash = data.archive_file.process_order.output_base64sha256
  timeout          = var.lambda_timeout
  memory_size      = var.lambda_memory_mb # TD4 levier 1 : 128 -> 512 Mo (moins cher ET plus rapide)

  environment {
    variables = {
      TABLE_ORDERS      = var.orders_table_name
      TABLE_IDEMPOTENCY = var.idempotency_table_name
      STREAM_NAME       = var.stream_name
    }
  }
}

# Lien file -> fonction : lots de 10, seuls les messages en échec sont rejoués
resource "aws_lambda_event_source_mapping" "orders" {
  event_source_arn        = var.queue_arn
  function_name           = aws_lambda_function.process_order.arn
  batch_size              = var.batch_size
  function_response_types = ["ReportBatchItemFailures"]
}
