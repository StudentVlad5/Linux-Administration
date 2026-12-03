terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.12"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.27"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "aws" {
  region = "us-west-2"
}

resource "random_password" "django_secret_key" {
  length  = 50
  special = false
}

locals {
  effective_django_secret_key = var.django_secret_key != "" ? var.django_secret_key : random_password.django_secret_key.result
}

module "vpc" {
  source             = "./modules/vpc"
  vpc_cidr_block     = "10.0.0.0/16"
  public_subnets     = ["10.0.1.0/24", "10.0.2.0/24", "10.0.3.0/24"]
  private_subnets    = ["10.0.4.0/24", "10.0.5.0/24", "10.0.6.0/24"]
  availability_zones = ["us-west-2a", "us-west-2b", "us-west-2c"]
  vpc_name           = "lesson-8-vpc"
  cluster_name       = "lesson-8-eks"
}

module "ecr" {
  source       = "./modules/ecr"
  ecr_name     = "django-app"
  scan_on_push = true
}

module "eks" {
  source         = "./modules/eks"
  cluster_name   = "lesson-8-eks"
  subnet_ids     = module.vpc.private_subnet_ids
  instance_types = ["m7i-flex.large"]
}

module "rds" {
  source = "./modules/rds"

  project_name = "django-app"
  environment  = "dev"
  use_aurora   = false

  vpc_id                     = module.vpc.vpc_id
  subnet_ids                 = module.vpc.private_subnet_ids
  allowed_cidr_blocks        = []
  allowed_security_group_ids = [module.eks.cluster_security_group_id]

  engine           = "postgres"
  engine_version   = "15"
  parameter_family = "postgres15"
  instance_class   = "db.t3.micro"
  multi_az         = false

  db_name         = "djangodb"
  master_username = "dbadmin"
  master_password = var.db_password

  db_parameters = {
    max_connections = "100"
    log_statement   = "all"
    work_mem        = "4096"
  }

  depends_on = [module.vpc, module.eks]
}

module "jenkins" {
  source                 = "./modules/jenkins"
  cluster_name           = module.eks.cluster_name
  cluster_endpoint       = module.eks.cluster_endpoint
  cluster_ca_certificate = module.eks.cluster_ca_certificate
  jenkins_ecr_role_arn   = module.eks.jenkins_ecr_role_arn
  ecr_repository_url     = module.ecr.ecr_repository_url
  github_token           = var.github_token
}

module "argo_cd" {
  source                 = "./modules/argo_cd"
  cluster_name           = module.eks.cluster_name
  cluster_endpoint       = module.eks.cluster_endpoint
  cluster_ca_certificate = module.eks.cluster_ca_certificate
  repo_url               = "https://github.com/StudentVlad5/Linux-Administration.git"
  target_revision        = "final-project"
  chart_path             = "final-project/charts/django-app"
  ecr_repository_url     = module.ecr.ecr_repository_url
  db_host                = module.rds.db_endpoint
  db_port                = tostring(module.rds.db_port)
  db_name                = module.rds.db_name
  db_user                = "dbadmin"
  db_password            = var.db_password
  django_secret_key      = local.effective_django_secret_key
}

module "monitoring" {
  source                 = "./modules/monitoring"
  cluster_name           = module.eks.cluster_name
  cluster_endpoint       = module.eks.cluster_endpoint
  cluster_ca_certificate = module.eks.cluster_ca_certificate
}
