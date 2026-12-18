terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

variable "aws_region" {
  default = "ap-south-1"
}

variable "db_password" {
  type      = string
  sensitive = true
}

variable "image_tag" {
  default = "v2"
}

# Automatically fetches your existing ECR repository URI from AWS
data "aws_ecr_repository" "app_repo" {
  name = "fastapi-tasks"
}

# 1. VPC & Networking (Public + Private Subnets across 2 AZs)
resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "fastapi-tf-vpc" }
}

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.main.id
}

resource "aws_subnet" "public_1" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.1.0/24"
  availability_zone       = "${var.aws_region}a"
  map_public_ip_on_launch = true
}

resource "aws_subnet" "private_1" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.0.11.0/24"
  availability_zone = "${var.aws_region}a"
}

resource "aws_subnet" "private_2" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.0.12.0/24"
  availability_zone = "${var.aws_region}b"
}

resource "aws_route_table" "public_rt" {
  vpc_id = aws_vpc.main.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }
}

resource "aws_route_table_association" "public_assoc" {
  subnet_id      = aws_subnet.public_1.id
  route_table_id = aws_route_table.public_rt.id
}

# 2. Chained Security Groups (Least Privilege)
resource "aws_security_group" "app_sg" {
  name   = "fastapi-tf-app-sg"
  vpc_id = aws_vpc.main.id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "db_sg" {
  name   = "fastapi-tf-db-sg"
  vpc_id = aws_vpc.main.id

  ingress {
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.app_sg.id]
  }
}

# 3. Managed RDS PostgreSQL (Private Subnets)
resource "aws_db_subnet_group" "db_subnets" {
  name       = "fastapi-tf-db-subnets"
  subnet_ids = [aws_subnet.private_1.id, aws_subnet.private_2.id]
}

resource "aws_db_instance" "postgres" {
  identifier             = "fastapi-tf-db"
  db_name                = "tasks_db"
  engine                 = "postgres"
  engine_version         = "16"
  instance_class         = "db.t4g.micro"
  allocated_storage      = 20
  username               = "dbadmin"
  password               = var.db_password
  db_subnet_group_name   = aws_db_subnet_group.db_subnets.name
  vpc_security_group_ids = [aws_security_group.db_sg.id]
  publicly_accessible    = false
  skip_final_snapshot    = true
}

# 4. IAM Role for EC2 -> ECR Access
resource "aws_iam_role" "ec2_ecr_role" {
  name = "fastapi-tf-ec2-ecr-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "https://amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ecr_read" {
  role       = aws_iam_role.ec2_ecr_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

resource "aws_iam_instance_profile" "ec2_profile" {
  name = "fastapi-tf-ec2-profile"
  role = aws_iam_role.ec2_ecr_role.name
}

# 5. EC2 Compute Instance with Full Nginx + FastAPI Bootstrap
data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]
  filter {
    name   = "name"
    values = ["al2023-ami-2023*-x86_64"]
  }
}

resource "aws_instance" "app_server" {
  ami                    = data.aws_ami.al2023.id
  instance_type          = "t3.micro"
  subnet_id              = aws_subnet.public_1.id
  vpc_security_group_ids = [aws_security_group.app_sg.id]
  iam_instance_profile   = aws_iam_instance_profile.ec2_profile.name

  user_data = <<-EOF
    #!/bin/bash
    set -e
    dnf install -y docker
    systemctl enable --now docker

    mkdir -p /opt/app
    cat << 'NGINX' > /opt/app/nginx.conf
    events { worker_connections 1024; }
    http {
        limit_req_zone $binary_remote_addr zone=api_limit:10m rate=10r/s;
        upstream fastapi_backends {
            server api1:8000;
            server api2:8000;
        }
        server {
            listen 80;
            location / {
                limit_req zone=api_limit burst=20 nodelay;
                proxy_pass http://fastapi_backends;
                proxy_set_header Host $host;
                proxy_set_header X-Real-IP $remote_addr;
            }
        }
    }
    NGINX

    docker network create app-net

    REPO_URI="${data.aws_ecr_repository.app_repo.repository_url}"
    IMAGE="$REPO_URI:${var.image_tag}"
    DB_URL="postgresql+asyncpg://dbadmin:${var.db_password}@${aws_db_instance.postgres.address}:5432/tasks_db"

    aws ecr get-login-password --region ${var.aws_region} | docker login --username AWS --password-stdin "$REPO_URI"
    docker pull "$IMAGE"

    docker run -d --name api1 --network app-net --restart unless-stopped \
      -e DATABASE_URL="$DB_URL" -e API_KEY="interview-secret-key" "$IMAGE"

    docker run -d --name api2 --network app-net --restart unless-stopped \
      -e DATABASE_URL="$DB_URL" -e API_KEY="interview-secret-key" "$IMAGE"

    docker run -d --name gateway --network app-net --restart unless-stopped \
      -p 80:80 -v /opt/app/nginx.conf:/etc/nginx/nginx.conf:ro nginx:alpine
  EOF

  tags = { Name = "fastapi-tf-server" }
}

# 6. API Gateway (HTTPS Edge Proxy + Throttling)
resource "aws_apigatewayv2_api" "edge" {
  name          = "fastapi-tf-gateway"
  protocol_type = "HTTP"
}

resource "aws_apigatewayv2_integration" "ec2_proxy" {
  api_id             = aws_apigatewayv2_api.edge.id
  integration_type   = "HTTP_PROXY"
  integration_method = "ANY"
  integration_uri    = "http://${aws_instance.app_server.public_ip}/{proxy}"
}

resource "aws_apigatewayv2_route" "proxy_route" {
  api_id    = aws_apigatewayv2_api.edge.id
  route_key = "ANY /{proxy+}"
  target    = "integrations/${aws_apigatewayv2_integration.ec2_proxy.id}"
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.edge.id
  name        = "$default"
  auto_deploy = true
  default_route_settings {
    throttling_rate_limit  = 10
    throttling_burst_limit = 20
  }
}

output "api_gateway_url" {
  value = aws_apigatewayv2_api.edge.api_endpoint
}
