locals {
  services = {
    users-api = {
      port  = 8000
      table = "users_table"
    }
    auth-api = {
      port  = 8001
      table = "auth_table"
    }
    orders-api = {
      port  = 8002
      table = "orders_table"
    }
    products-api = {
      port  = 8003
      table = "products_table"
    }
  }
}

data "aws_availability_zones" "available" {
  state = "available"
}

resource "aws_vpc" "services" {
  cidr_block           = "10.40.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true
  tags                 = { Name = "microservices-vpc" }
}

resource "aws_internet_gateway" "services" {
  vpc_id = aws_vpc.services.id
  tags   = { Name = "microservices-igw" }
}

resource "aws_subnet" "public" {
  count                   = 2
  vpc_id                  = aws_vpc.services.id
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  cidr_block              = cidrsubnet(aws_vpc.services.cidr_block, 8, count.index)
  map_public_ip_on_launch = true
  tags                    = { Name = "microservices-public-${count.index + 1}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.services.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.services.id
  }
  tags = { Name = "microservices-public" }
}

resource "aws_route_table_association" "public" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

resource "aws_security_group" "service" {
  for_each    = local.services
  name        = "microservices-${each.key}"
  description = "Public ingress for ${each.key}."
  vpc_id      = aws_vpc.services.id

  ingress {
    description = "Public ${each.key} API"
    from_port   = each.value.port
    to_port     = each.value.port
    protocol    = "tcp"
    cidr_blocks = [var.allowed_cidr]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = { Name = "microservices-${each.key}" }
}

resource "aws_ecr_repository" "service" {
  for_each             = local.services
  name                 = each.key
  image_tag_mutability = "MUTABLE"
  force_delete         = true
  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_dynamodb_table" "service" {
  for_each     = local.services
  name         = each.value.table
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"
  attribute {
    name = "id"
    type = "N"
  }
  tags = { Service = each.key }
}

resource "aws_cloudwatch_log_group" "service" {
  for_each          = local.services
  name              = "/ecs/${each.key}"
  retention_in_days = 7
}

data "aws_iam_policy_document" "ecs_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "execution" {
  name               = "microservices-ecs-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_assume_role.json
}

resource "aws_iam_role_policy_attachment" "execution" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy" "secret_read" {
  name = "microservices-auth-secret-read"
  role = aws_iam_role.execution.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = var.auth_secret_arn
    }]
  })
}

resource "aws_iam_role" "task" {
  for_each           = local.services
  name               = "microservices-${each.key}-task"
  assume_role_policy = data.aws_iam_policy_document.ecs_assume_role.json
}

resource "aws_iam_role_policy" "dynamodb" {
  for_each = local.services
  name     = "dynamodb-${each.key}-only"
  role     = aws_iam_role.task[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "dynamodb:GetItem",
        "dynamodb:PutItem",
        "dynamodb:UpdateItem",
        "dynamodb:DeleteItem",
        "dynamodb:Scan"
      ]
      Resource = aws_dynamodb_table.service[each.key].arn
    }]
  })
}

resource "aws_ecs_cluster" "services" {
  name = "microservices-fargate"
}

resource "aws_ecs_task_definition" "service" {
  for_each                 = local.services
  family                   = each.key
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task[each.key].arn

  container_definitions = jsonencode([{
    name      = each.key
    image     = "${aws_ecr_repository.service[each.key].repository_url}:${var.image_tag}"
    essential = true
    portMappings = [{
      containerPort = each.value.port
      hostPort      = each.value.port
      protocol      = "tcp"
    }]
    environment = [
      { name = "DB_MODE", value = "dynamodb" },
      { name = "DYNAMODB_TABLE", value = each.value.table },
      { name = "AWS_REGION", value = var.aws_region }
    ]
    secrets = each.key == "auth-api" ? [
      { name = "AUTH_USERNAME", valueFrom = "${var.auth_secret_arn}:AUTH_USERNAME::" },
      { name = "AUTH_PASSWORD", valueFrom = "${var.auth_secret_arn}:AUTH_PASSWORD::" }
    ] : []
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.service[each.key].name
        "awslogs-region"        = var.aws_region
        "awslogs-stream-prefix" = "ecs"
      }
    }
  }])
}

resource "aws_ecs_service" "service" {
  for_each        = local.services
  name            = each.key
  cluster         = aws_ecs_cluster.services.id
  task_definition = aws_ecs_task_definition.service[each.key].arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = aws_subnet.public[*].id
    security_groups  = [aws_security_group.service[each.key].id]
    assign_public_ip = true
  }

  depends_on = [
    aws_iam_role_policy_attachment.execution,
    aws_iam_role_policy.secret_read,
    aws_iam_role_policy.dynamodb,
    aws_route_table_association.public
  ]
}
