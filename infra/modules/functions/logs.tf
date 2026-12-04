# TD4 levier 2 : rétention des journaux des fonctions.
# Sans ce bloc, AWS crée le groupe automatiquement avec une rétention infinie.
# Si le groupe existe déjà (la fonction a déjà écrit des journaux), l'importer avant l'apply :
#   terraform import module.functions.aws_cloudwatch_log_group.create_order /aws/lambda/create-order
#   terraform import module.functions.aws_cloudwatch_log_group.process_order /aws/lambda/process-order
resource "aws_cloudwatch_log_group" "create_order" {
  name              = "/aws/lambda/create-order"
  retention_in_days = var.log_retention_days
}

resource "aws_cloudwatch_log_group" "process_order" {
  name              = "/aws/lambda/process-order"
  retention_in_days = var.log_retention_days
}
