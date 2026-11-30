# Why a DynamoDB table is no longer needed for Terraform state

> **Language:** English is the canonical version of this guide. Ukrainian: [uk/dynamodb_terraform_state.md](uk/dynamodb_terraform_state.md).

## Context

Previously, safely storing the state file (`terraform.tfstate`) in AWS S3 used two services together:
- **Amazon S3** — to store the state file itself;
- **Amazon DynamoDB** — for state locking, so that two Terraform processes would not change the infrastructure at the same time.

Terraform **1.10** added experimental file locking in S3 (`use_lockfile`). In Terraform **1.11** that locking became generally available, and the `dynamodb_table` parameter in the `backend "s3"` block was declared deprecated.

## How it works now

`backend.tf` enables this parameter:

```hcl
terraform {
  backend "s3" {
    bucket       = "tfstate-bucket-lesson5"
    key          = "lesson-5/terraform.tfstate"
    region       = "eu-central-1"
    use_lockfile = true
    encrypt      = true
  }
}
```

When `use_lockfile = true`, during `terraform plan` or `terraform apply` Terraform automatically creates a temporary lock file (`.tflock`) next to the state file in the same S3 bucket and deletes it after the operation finishes.

## Benefits of dropping DynamoDB

1. **Less infrastructure:** there is no need to create, maintain, and pay for a separate DynamoDB table.
2. **Simpler access rights (IAM):** it is enough to configure access for a single service — S3 — with no extra DynamoDB policies.
3. **The current Terraform standard:** the configuration does not raise `Warning: Deprecated Parameter` during initialization (`terraform init`).
4. **Full protection against conflicts:** locking for parallel runs still works, thanks to S3 consistency and conditional writes.
