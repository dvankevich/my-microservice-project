# Підключаємо модуль для S3 та DynamoDB
module "s3_backend" {
  source      = "./modules/s3-backend"   # Шлях до модуля
  bucket_name = "tfstate-bucket-lesson5" # Ім'я S3-бакета
}

# Підключаємо модуль для VPC
module "vpc" {
  source             = "./modules/vpc"                                     # Шлях до модуля VPC
  vpc_cidr_block     = "10.0.0.0/16"                                       # CIDR блок для VPC
  public_subnets     = ["10.0.1.0/24", "10.0.2.0/24", "10.0.3.0/24"]       # Публічні підмережі
  private_subnets    = ["10.0.4.0/24", "10.0.5.0/24", "10.0.6.0/24"]       # Приватні підмережі
  availability_zones = ["eu-central-1a", "eu-central-1b", "eu-central-1c"] # Зони доступності
  vpc_name           = "vpc"                                               # Ім'я VPC
  cluster_name       = "eks-cluster-demo"                                  # Теги kubernetes.io/cluster на підмережах
}

# Підключаємо модуль ECR
module "ecr" {
  source      = "./modules/ecr" # Шлях до модуля
  environment = "dev"           # Середовище
}

# Підключаємо модуль EKS
module "eks" {
  source             = "./modules/eks"
  cluster_name       = "eks-cluster-demo"         # Назва кластера
  private_subnet_ids = module.vpc.private_subnets # ENI control plane і node group, вихід через NAT
  instance_type      = "t3.small"                 # Тип інстансів
  desired_size       = 4                          # Бажана кількість нодів
  max_size           = 9                          # Максимальна кількість нодів
  min_size           = 3                          # Мінімальна кількість нодів
}

# Отримуємо дані кластера EKS для провайдерів Helm та Kubernetes
# Без depends_on на весь модуль: інакше будь-яка зміна в module.eks
# відкладає читання endpoint, і провайдери Helm та Kubernetes падають на localhost.
data "aws_eks_cluster" "eks" {
  name = module.eks.eks_cluster_name
}

data "aws_eks_cluster_auth" "eks" {
  name = module.eks.eks_cluster_name
}

provider "kubernetes" {
  host                   = data.aws_eks_cluster.eks.endpoint
  cluster_ca_certificate = base64decode(data.aws_eks_cluster.eks.certificate_authority[0].data)
  token                  = data.aws_eks_cluster_auth.eks.token
}

provider "helm" {
  kubernetes {
    host                   = data.aws_eks_cluster.eks.endpoint
    cluster_ca_certificate = base64decode(data.aws_eks_cluster.eks.certificate_authority[0].data)
    token                  = data.aws_eks_cluster_auth.eks.token
  }
}

locals {
  hosts = {
    django         = "${var.host_prefixes.django}.${var.domain}"
    django_dev     = "${var.host_prefixes.django_dev}.${var.domain}"
    django_staging = "${var.host_prefixes.django_staging}.${var.domain}"
    jenkins        = "${var.host_prefixes.jenkins}.${var.domain}"
    argocd         = "${var.host_prefixes.argocd}.${var.domain}"
    grafana        = "${var.host_prefixes.grafana}.${var.domain}"
    prometheus     = "${var.host_prefixes.prometheus}.${var.domain}"
  }
  acme_email = "${var.acme_account}@${var.domain}"

  # Імена, для яких автор вручну створює DNS-записи на ingress LB (prometheus назовні не публікується)
  dns_hosts = { for name, host in local.hosts : name => host if name != "prometheus" }
}

# Перевірка DNS у звичайних plan/apply: лише попередження, apply не блокує.
# Поки ім'я LB невідоме (порожній акаунт), перевірка не виконується.
module "dns_check" {
  source   = "./modules/dns-check"
  for_each = local.dns_hosts

  host             = each.value
  ingress_hostname = module.cluster_addons.ingress_elb_hostname
}

# Підключаємо кластерні аддони (Multi-AZ ingress-nginx + cert-manager + ClusterIssuer)
module "cluster_addons" {
  source                = "./modules/cluster-addons"
  ingress_replica_count = 2
  acme_email            = local.acme_email
  cluster_issuer_name   = "letsencrypt-prod"

  cluster_name      = module.eks.eks_cluster_name
  oidc_provider_arn = module.eks.oidc_provider_arn
  oidc_provider_url = module.eks.oidc_provider_url

  depends_on = [module.eks]
}

# Підключаємо модуль Jenkins з IRSA та динамічною адресою ECR
module "jenkins" {
  source             = "./modules/jenkins"
  cluster_name       = module.eks.eks_cluster_name
  oidc_provider_arn  = module.eks.oidc_provider_arn
  oidc_provider_url  = module.eks.oidc_provider_url
  ecr_repository_url = module.ecr.repository_url
  storage_class_name = "ebs-gp3"
  jenkins_host       = local.hosts.jenkins
  app_domain         = var.domain

  depends_on = [
    module.eks,
    module.cluster_addons
  ]
}

# Підключаємо модуль Argo CD (GitOps CD)
module "argo_cd" {
  source              = "./modules/argo-cd"
  cluster_name        = module.eks.eks_cluster_name
  oidc_provider_arn   = module.eks.oidc_provider_arn
  oidc_provider_url   = module.eks.oidc_provider_url
  namespace           = "argocd"
  argocd_host         = local.hosts.argocd
  ecr_repository_url  = module.ecr.repository_url
  rds_endpoint        = module.rds.db_endpoint
  django_host         = local.hosts.django
  django_dev_host     = local.hosts.django_dev
  django_staging_host = local.hosts.django_staging

  depends_on = [
    module.eks,
    module.cluster_addons
  ]
}

# Підключаємо модуль моніторингу (Prometheus)
module "monitoring" {
  source             = "./modules/monitoring"
  namespace          = "monitoring"
  storage_class_name = "ebs-gp3"
  storage_size       = "5Gi"
  retention          = "3d"
  ingress_enabled    = false
  grafana_host       = local.hosts.grafana
  prometheus_host    = local.hosts.prometheus

  depends_on = [module.eks, module.cluster_addons]
}

locals {
  django_secrets = try(
    yamldecode(file("${path.module}/charts/django-app/secrets.yaml")).secrets,
    {}
  )
  db_password = coalesce(
    try(local.django_secrets["POSTGRES_PASSWORD"], null),
    var.db_password
  )
}

# Бакет медіа Wagtail і IRSA-роль для ServiceAccount django у namespace wagtail
module "media_s3" {
  source = "./modules/media-s3"

  bucket_name       = "wagtail-media-lesson5"
  cluster_name      = module.eks.eks_cluster_name
  oidc_provider_arn = module.eks.oidc_provider_arn
  oidc_provider_url = module.eks.oidc_provider_url
  namespace         = "wagtail"
  service_account   = "django"
  cors_allowed_origins = [
    "https://${local.hosts.django}",
    "http://localhost:8000",
    "http://127.0.0.1:8000",
  ]

  depends_on = [module.eks]
}

module "media_s3_dev" {
  source = "./modules/media-s3"

  bucket_name       = "wagtail-media-lesson5-dev"
  cluster_name      = module.eks.eks_cluster_name
  oidc_provider_arn = module.eks.oidc_provider_arn
  oidc_provider_url = module.eks.oidc_provider_url
  namespace         = "wagtail-dev"
  service_account   = "django"
  name_suffix       = "dev"
  environment       = "dev"
  cors_allowed_origins = [
    "https://${local.hosts.django_dev}",
    "http://localhost:8000",
    "http://127.0.0.1:8000",
  ]

  depends_on = [module.eks]
}

module "media_s3_staging" {
  source = "./modules/media-s3"

  bucket_name       = "wagtail-media-lesson5-staging"
  cluster_name      = module.eks.eks_cluster_name
  oidc_provider_arn = module.eks.oidc_provider_arn
  oidc_provider_url = module.eks.oidc_provider_url
  namespace         = "wagtail-staging"
  service_account   = "django"
  name_suffix       = "staging"
  environment       = "staging"
  cors_allowed_origins = [
    "https://${local.hosts.django_staging}",
  ]

  depends_on = [module.eks]
}

module "rds" {
  source = "./modules/rds"

  name                 = "wagtail-db"
  use_aurora           = false # false = стандартна RDS (Free Tier); true = Aurora Cluster + writer
  aurora_replica_count = 0

  # --- RDS-only ---
  engine                     = "postgres"
  engine_version             = "16"
  parameter_group_family_rds = "postgres16"
  allocated_storage          = 20

  # --- Aurora-only ---
  engine_cluster                = "aurora-postgresql"
  engine_version_cluster        = "16.4"
  parameter_group_family_aurora = "aurora-postgresql16"
  # Aurora PostgreSQL не підтримує db.t3.micro. db.t3.medium не входить у Free Tier.
  aurora_instance_class = "db.t3.medium"

  # --- Спільні параметри ---
  instance_class          = "db.t3.micro"
  db_name                 = "wagtail"
  username                = "wagtail_user"
  password                = local.db_password
  vpc_id                  = module.vpc.vpc_id
  subnet_private_ids      = module.vpc.private_subnets
  subnet_public_ids       = module.vpc.public_subnets
  publicly_accessible     = false
  allowed_cidr_blocks     = ["10.0.0.0/16"]
  multi_az                = false
  backup_retention_period = 1
  skip_final_snapshot     = true

  parameters = {
    max_connections = "100"
    log_statement   = "ddl"
    work_mem        = "8192" # 8 МБ (значення в кілобайтах для PostgreSQL)
  }

  tags = {
    Environment = "dev"
    Project     = "wagtail-eks"
  }
}
