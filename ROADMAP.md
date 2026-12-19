# Roadmap

- done: Fix errors
- done: Fix the database encryption recommendation
- todo: Check the infrastructure for unneeded resources, such as an extra load balancer
- todo: Encrypt the Django-to-database connection (sslmode, RDS CA verification)
- in progress: Make a full `terraform plan` work on an empty account (EKS data source read before the cluster exists; see PRD open question 6)
