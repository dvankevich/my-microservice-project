# Amazon Aurora Cluster
resource "aws_rds_cluster" "aurora" {
  count                           = var.use_aurora ? 1 : 0
  cluster_identifier              = "${var.name}-cluster"
  engine                          = var.engine_cluster
  engine_version                  = var.engine_version_cluster
  master_username                 = var.username
  master_password                 = var.password
  database_name                   = var.db_name
  port                            = var.db_port
  db_subnet_group_name            = aws_db_subnet_group.default.name
  vpc_security_group_ids          = [aws_security_group.rds.id]
  backup_retention_period         = var.backup_retention_period
  skip_final_snapshot             = var.skip_final_snapshot
  final_snapshot_identifier       = var.skip_final_snapshot ? null : "${var.name}-final-snapshot"
  db_cluster_parameter_group_name = aws_rds_cluster_parameter_group.aurora[0].name
  # Безкоштовний AWS-managed ключ aws/rds замість платного KMS CMK (як SSE-S3 для бакетів)
  storage_encrypted = true

  tags = var.tags
}

# Primary Writer Instance
resource "aws_rds_cluster_instance" "aurora_writer" {
  count              = var.use_aurora ? 1 : 0
  identifier         = "${var.name}-writer"
  cluster_identifier = aws_rds_cluster.aurora[0].id
  # db.t3.medium: найменший клас Aurora PostgreSQL. db.t3.micro не підтримується і це не Free Tier.
  instance_class       = var.aurora_instance_class
  engine               = var.engine_cluster
  engine_version       = var.engine_version_cluster
  db_subnet_group_name = aws_db_subnet_group.default.name
  publicly_accessible  = var.publicly_accessible

  tags = var.tags
}

# Read-Only Replicas (опціонально)
resource "aws_rds_cluster_instance" "aurora_readers" {
  count              = var.use_aurora ? var.aurora_replica_count : 0
  identifier         = "${var.name}-reader-${count.index}"
  cluster_identifier = aws_rds_cluster.aurora[0].id
  # db.t3.medium: найменший клас Aurora PostgreSQL. db.t3.micro не підтримується і це не Free Tier.
  instance_class       = var.aurora_instance_class
  engine               = var.engine_cluster
  engine_version       = var.engine_version_cluster
  db_subnet_group_name = aws_db_subnet_group.default.name
  publicly_accessible  = var.publicly_accessible

  tags = var.tags
}

# Aurora Cluster Parameter Group
resource "aws_rds_cluster_parameter_group" "aurora" {
  count       = var.use_aurora ? 1 : 0
  name        = "${var.name}-aurora-params"
  family      = var.parameter_group_family_aurora
  description = "Aurora cluster parameter group for ${var.name}"

  dynamic "parameter" {
    for_each = var.parameters
    content {
      name         = parameter.key
      value        = parameter.value
      apply_method = "pending-reboot"
    }
  }

  tags = var.tags
}
