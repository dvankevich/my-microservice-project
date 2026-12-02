# IAM-роль для EC2-вузлів (Worker Nodes)
resource "aws_iam_role" "nodes" {
  # Ім'я ролі для вузлів
  name = "${var.cluster_name}-eks-nodes"

  # Політика, що дозволяє EC2 асумувати роль
  assume_role_policy = <<POLICY
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": "sts:AssumeRole",
      "Principal": {
        "Service": "ec2.amazonaws.com"
      }
    }
  ]
}
POLICY
}

# Прив'язка політики для EKS Worker Nodes
resource "aws_iam_role_policy_attachment" "amazon_eks_worker_node_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
  role       = aws_iam_role.nodes.name
}

# Прив'язка політики для Amazon VPC CNI плагіну
resource "aws_iam_role_policy_attachment" "amazon_eks_cni_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
  role       = aws_iam_role.nodes.name
}

# Прив'язка політики для читання з Amazon ECR
resource "aws_iam_role_policy_attachment" "amazon_ec2_container_registry_read_only" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
  role       = aws_iam_role.nodes.name
}

# Створення Node Group для EKS
resource "aws_eks_node_group" "general" {
  # Ім'я EKS-кластера
  cluster_name = aws_eks_cluster.eks.name

  # Ім'я групи вузлів
  node_group_name = "general"

  # IAM-роль для вузлів
  node_role_arn = aws_iam_role.nodes.arn

  # Вузли в приватних підмережах. Вихід в інтернет через NAT Gateway.
  subnet_ids = var.private_subnet_ids

  # Тип EC2-інстансів для вузлів
  capacity_type  = "ON_DEMAND"
  instance_types = ["${var.instance_type}"]

  # Конфігурація масштабування
  scaling_config {
    desired_size = var.desired_size # Бажана кількість вузлів
    max_size     = var.max_size     # Максимальна кількість вузлів
    min_size     = var.min_size     # Мінімальна кількість вузлів
  }

  # Конфігурація оновлення вузлів
  update_config {
    max_unavailable = 1 # Максимальна кількість вузлів, які можна оновлювати одночасно
  }

  # Додає мітки до вузлів
  labels = {
    role = "general" # Тег "role" зі значенням "general"
  }

  # Теги ASG для Cluster Autoscaler. Нова група після заміни subnet_ids інакше їх губить.
  tags = {
    "k8s.io/cluster-autoscaler/enabled"             = "true"
    "k8s.io/cluster-autoscaler/${var.cluster_name}" = "owned"
  }

  # Залежності для створення Node Group
  depends_on = [
    aws_iam_role_policy_attachment.amazon_eks_worker_node_policy,
    aws_iam_role_policy_attachment.amazon_eks_cni_policy,
    aws_iam_role_policy_attachment.amazon_ec2_container_registry_read_only,
  ]

  # Ігнорує зміни в desired_size, щоб уникнути конфліктів
  lifecycle {
    ignore_changes = [scaling_config[0].desired_size]
  }
}

# Окрема група для production-подів Django.
# Taint не пускає сюди dev, staging, Jenkins, Argo CD, Ingress і моніторинг.
# Теги Cluster Autoscaler стоять на групі нижче, окрема IAM-політика не потрібна.
resource "aws_eks_node_group" "prod" {
  cluster_name    = aws_eks_cluster.eks.name
  node_group_name = "prod"
  node_role_arn   = aws_iam_role.nodes.arn
  subnet_ids      = var.private_subnet_ids

  capacity_type  = "ON_DEMAND"
  instance_types = [var.instance_type]

  # min 2 тримає базові репліки на різних хостах.
  # max 4 вміщує HPA до 6 реплік і surge під час викату.
  scaling_config {
    desired_size = 2
    max_size     = 4
    min_size     = 2
  }

  update_config {
    max_unavailable = 1
  }

  labels = {
    role = "production"
  }

  taint {
    key    = "dedicated"
    value  = "production"
    effect = "NO_SCHEDULE"
  }

  tags = {
    "k8s.io/cluster-autoscaler/enabled"             = "true"
    "k8s.io/cluster-autoscaler/${var.cluster_name}" = "owned"
  }

  depends_on = [
    aws_iam_role_policy_attachment.amazon_eks_worker_node_policy,
    aws_iam_role_policy_attachment.amazon_eks_cni_policy,
    aws_iam_role_policy_attachment.amazon_ec2_container_registry_read_only,
  ]

  lifecycle {
    ignore_changes = [scaling_config[0].desired_size]
  }
}
