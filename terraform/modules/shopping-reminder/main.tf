terraform {
  required_version = ">= 1.2.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.74"
    }
  }
}

# Data sources
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  permissions_boundary_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/shopping-reminder-boundary"
}

# Grafana Cloud に OTLP で送るための Authorization ヘッダーの値（Basic <base64(スタックの ID:トークン)>）。
# 環境ごとに SSM Parameter Store に置かれている（このリポジトリの外で管理する）。
# Lambda の Collector レイヤーは SSM を読めないため、ここで読んで Lambda の環境変数に渡す。
# この値は Terraform の state と Lambda の環境変数に残る（docs/DEPLOYMENT.md 参照）
data "aws_ssm_parameter" "grafana_otlp_auth" {
  name = var.grafana_otlp_auth_parameter
}

# CloudWatch Log Group for Lambda
resource "aws_cloudwatch_log_group" "lambda_log_group" {
  name              = "/aws/lambda/${var.lambda_function_name}"
  retention_in_days = var.cloudwatch_log_retention_days

  tags = var.tags
}

# OTel Lambdaレイヤー: Python計装レイヤー + コレクターレイヤー（どちらもコミュニティ製）。
# 変数の既定値に書くと terraform-docs が README にも ARN を書き、自動で ARN を上げたときに README とずれるので、
# locals に書く
locals {
  otel_layer_arns = [
    # バージョンは https://github.com/open-telemetry/opentelemetry-lambda/releases で確認
    # （layer-python/<version>・layer-collector/<version> のタグ）
    # 新しいバージョンが出たら、.github/workflows/update-otel-lambda-layers.yml がこの ARN と
    # pyproject.toml・uv.lock の OTel の依存を一緒に上げる PR を作る（ローカルと本番をそろえる。
    # 自前の計装のレイヤーも uv.lock のバージョンで作る）。手で上げるときも、両方を同じバージョンにする
    "arn:aws:lambda:ap-northeast-1:184161586896:layer:opentelemetry-python-0_23_0:1",
    "arn:aws:lambda:ap-northeast-1:184161586896:layer:opentelemetry-collector-amd64-0_24_0:1",
  ]
}

# コミュニティの Python 計装レイヤーに無い計装を、自前で足すレイヤー。
#   - opentelemetry-instrumentation-urllib: Notion API と通知 API の呼び出しの span を出し、通知 API に traceparent を付ける
#   - opentelemetry-instrumentation-logging: logging のログを OTel のログとして送る
# zip は scripts/build-otel-instrumentations-layer.py で作る（CI の terraform-plan と CD で、terraform の前に実行する）。
# 同じバージョンなら zip のハッシュは変わらないので、レイヤーは作り直されない
resource "aws_lambda_layer_version" "otel_instrumentations" {
  layer_name          = "${var.lambda_function_name}-otel-instrumentations"
  description         = "OTel instrumentations missing from the community layer (urllib, logging) for ${var.lambda_function_name}"
  filename            = var.otel_instrumentations_layer_zip_path
  source_code_hash    = filebase64sha256(var.otel_instrumentations_layer_zip_path)
  compatible_runtimes = ["python3.14"]
}

# Lambda function
resource "aws_lambda_function" "shopping_reminder" {
  filename      = var.lambda_zip_path
  function_name = var.lambda_function_name
  role          = aws_iam_role.lambda_role.arn
  handler       = "lambda_handler.handler"
  runtime       = "python3.14"
  timeout       = var.lambda_timeout
  memory_size   = var.lambda_memory_size

  source_code_hash = var.lambda_source_code_hash

  # OTel Lambdaレイヤー: Python計装レイヤー + コレクターレイヤー（どちらもコミュニティ製）
  # zipには opentelemetry パッケージが含まれないため、Layerから提供する
  # AWS_LAMBDA_EXEC_WRAPPER（下記environment）でPython計装レイヤーがhandlerをラップする
  # 自前の計装のレイヤーは、コミュニティのレイヤーのあとに重ねる（どれも /opt/python に展開される）
  layers = concat(local.otel_layer_arns, [aws_lambda_layer_version.otel_instrumentations.arn])

  environment {
    variables = {
      NOTION_API_KEY     = var.notion_api_key
      NOTION_DATABASE_ID = var.notion_database_id
      NOTIFY_API_KEY     = var.notify_api_key
      NOTIFY_API_URL     = var.notify_api_url

      AWS_LAMBDA_EXEC_WRAPPER = "/opt/otel-handler"
      # zipに同梱した collector.yaml を使う（/var/task はLambdaのコード展開先）
      OPENTELEMETRY_COLLECTOR_CONFIG_URI = "/var/task/collector.yaml"
      OTEL_SERVICE_NAME                  = "shopping-reminder"
      # 環境（dev・prod）。Grafana で環境ごとに絞り込むために付ける。
      # deployment.environment.name は新しいセマンティック規約の名前で、古い名前も一緒に付けておく
      OTEL_RESOURCE_ATTRIBUTES = "deployment.environment.name=${var.environment},deployment.environment=${var.environment}"
      OTEL_TRACES_EXPORTER     = "otlp"
      OTEL_METRICS_EXPORTER    = "otlp"
      # logging のログを OTel のログとして送る（自前のレイヤーの opentelemetry-instrumentation-logging が
      # ルートロガーにハンドラーを付ける）。ログは実行の終わりに lambda_handler.py で flush する
      OTEL_LOGS_EXPORTER = "otlp"
      # メトリクスは SDK の既定の cumulative（累積値）で送る（Grafana Cloud は Prometheus 互換で累積値を前提にする）。
      # 1日1回の実行でほぼ毎回コールドスタートになり、カウンタは毎回 0 から数え直すため、
      # Grafana では increase() ではなく、その日の値（例: max_over_time(...[1d])）で見る
      # collector.yaml が読む、Grafana Cloud の OTLP の送信先と Authorization ヘッダーの値
      GRAFANA_CLOUD_OTLP_ENDPOINT = var.grafana_otlp_endpoint
      GRAFANA_CLOUD_OTLP_AUTH     = data.aws_ssm_parameter.grafana_otlp_auth.value
    }
  }

  depends_on = [
    aws_iam_role_policy_attachment.lambda_basic_execution,
    aws_cloudwatch_log_group.lambda_log_group,
  ]

  tags = var.tags
}

# EventBridge rule for daily reminder
resource "aws_cloudwatch_event_rule" "daily_reminder" {
  name                = "${var.lambda_function_name}-schedule"
  description         = "Trigger shopping reminder daily at 17:00 JST (08:00 UTC)"
  schedule_expression = var.schedule_expression
  state               = var.schedule_enabled ? "ENABLED" : "DISABLED"

  tags = var.tags
}

# EventBridge target pointing to Lambda function
resource "aws_cloudwatch_event_target" "lambda_target" {
  rule      = aws_cloudwatch_event_rule.daily_reminder.name
  target_id = "ShoppingReminderLambdaTarget"
  arn       = aws_lambda_function.shopping_reminder.arn
}

# Lambda permission for EventBridge to invoke
resource "aws_lambda_permission" "allow_eventbridge" {
  statement_id  = "AllowExecutionFromEventBridge"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.shopping_reminder.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.daily_reminder.arn
}

# IAM role for Lambda function
resource "aws_iam_role" "lambda_role" {
  name = "${var.lambda_function_name}-role"

  # 権限の上限。上限のポリシーはこのリポジトリの外で管理する
  permissions_boundary = local.permissions_boundary_arn

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "lambda.amazonaws.com"
        }
      }
    ]
  })

  tags = var.tags
}

# IAM policy for Lambda basic execution
resource "aws_iam_role_policy_attachment" "lambda_basic_execution" {
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
  role       = aws_iam_role.lambda_role.name
}

# Custom IAM policy for Lambda function
resource "aws_iam_role_policy" "lambda_policy" {
  name = "${var.lambda_function_name}-policy"
  role = aws_iam_role.lambda_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "arn:aws:logs:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:*"
      }
    ]
  })
}

# Resource Groups
resource "aws_resourcegroups_group" "shopping_reminder" {
  name = var.resource_group_name

  resource_query {
    query = jsonencode({
      ResourceTypeFilters = [
        "AWS::Lambda::Function",
        "AWS::Events::Rule",
        "AWS::Logs::LogGroup"
      ]
      TagFilters = [
        {
          Key    = "Project"
          Values = [var.tags.Project]
        }
      ]
    })
  }

  tags = var.tags
}

# Comprehensive resource group (optional)
resource "aws_resourcegroups_group" "shopping_reminder_all" {
  count = var.create_comprehensive_resource_group ? 1 : 0
  name  = "${var.resource_group_name}-all"

  resource_query {
    query = jsonencode({
      ResourceTypeFilters = ["AWS::AllSupported"]
      TagFilters = [
        {
          Key    = "Project"
          Values = [var.tags.Project]
        }
      ]
    })
  }

  tags = var.tags
}
