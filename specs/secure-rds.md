# Spec: encrypt database storage at rest

Roadmap task: "Fix the database encryption recommendation".

## Goal

The shared database that serves prod, dev and staging stores its data, automated backups and snapshots encrypted at rest. The Trivy IaC report stops carrying the database storage-encryption finding (AVD-AWS-0080, confirmed by the author). No new AWS spend: encryption uses the AWS-managed key (`aws/rds`), the same free-tier choice the project made for S3 (SSE-S3 over paid KMS CMKs).

## Done when

1. The standard RDS instance (`use_aurora = false`, today's mode) is declared with encrypted storage under the AWS-managed key.
2. The Aurora cluster (`use_aurora = true`) is declared with encrypted storage under the same key, so either mode yields an encrypted database.
3. A Trivy IaC scan run as CI runs it (`scripts/ci/sec-scan.sh`, with `.trivyignore`) reports no database storage-encryption finding.
4. `.trivyignore` gains no entry for database encryption.
5. Rule 12 of `PRD.md` is unchanged: Trivy IaC still fails the build on CRITICAL only and reports HIGH.
6. `terraform validate` and `terraform fmt -check -recursive` pass.
7. Every doc that describes the RDS instance says its storage is encrypted, in both `README.md`/`docs/*.md` and their Ukrainian counterparts.
8. The final report of this task, and only it, hands the author a numbered list of the steps the author runs to replace the live database and bring all three environments back, covering:
   - checking `scripts/cluster-pause.sh status` first, because `terraform apply` during a pause undoes it;
   - a `terraform plan` that shows the database being replaced, read before apply;
   - `terraform apply`;
   - recreating databases `wagtail_dev` and `wagtail_staging` (owner `wagtail_user`);
   - recreating the prod superuser;
   - `readyz` returning 200 on prod, dev and staging.

## Edge cases

- **Existing data is lost.** Encryption cannot be switched on for an existing instance, so the live instance is replaced with an empty one, without a final snapshot. The author accepted this: no environment holds valuable data (`PRD.md` rule 2). Preserving data is out of scope.
- **Dev and staging after replacement.** Their databases were created by hand, so their pods stay unready until the author recreates them. Prod migrates itself at pod start (`Django/entrypoint.sh`).
- **Cluster paused at apply time.** The author decides when to apply. The step list makes the pause check the first step.
- **Pause tooling.** `scripts/cluster-pause.sh` finds the instance by its identifier `wagtail-db`. The `pause`, `resume` and `status` commands work on the replaced instance as they did before.
- **Apps reach the new instance.** After replacement, all three environments connect to the new database with the existing credentials and the existing endpoint delivery from Terraform, with no new manual step beyond the list in Done when 8.
- **Aurora never deployed.** Turning Aurora on later gives an encrypted cluster from the first apply; nothing exists to replace today.
- **Encryption removed later.** If a future change drops encryption, the finding comes back as HIGH in the report and the build still passes (rule 12 unchanged, by the author's choice).

## Out of scope

- Encrypting the Django-to-database connection (`sslmode`, RDS CA verification): a separate `ROADMAP.md` task.
- Customer-managed KMS keys.
- Keeping existing data (snapshot, encrypted copy, restore).
- Making any Trivy check fail the build outside rule 12.
- Running `terraform plan`/`apply`, creating databases or the superuser, or touching the live cluster: the author does these.
- Other database settings covered by `PRD.md` rule 1 (single-AZ, 1-day backups, no final snapshot).
- Other Trivy findings on the database (seen in a local scan with Trivy v0.76.2):
  - AVD-AWS-0077 (backup retention 1 day): a deliberate choice under `PRD.md` rule 1.
  - AVD-AWS-0176 (IAM database authentication), AVD-AWS-0177 (deletion protection), AVD-AWS-0133 (Performance Insights): MEDIUM or LOW, so they stay out of the CI report.
- Other `ROADMAP.md` tasks.
- Writing the replacement and recovery steps into the docs: they live only in the final report.

## Open questions

None.
