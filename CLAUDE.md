# CLAUDE.md

Teaching project: an AWS EKS GitOps platform (Terraform, Helm, Jenkins, Argo CD) whose workload is a stub Wagtail site in `Django/`. The infrastructure is the product; the app exists to be deployed. Product scope and rules: see Docs.

## Docs

- `PRD.md`: read before changing behaviour, scope, environments, the deploy flow, or anything that costs money in AWS; it holds the business rules and open questions.
- `docs/DEPLOYMENT.md`: read before a fresh `terraform apply` or any change to bring-up order.
- `scripts/README.md`: read before touching `scripts/cluster-pause.sh`, `cicd.sh`, `dev-staging.sh`, `bring-up.sh`.
- `specs/`: read the feature's spec before working on a `ROADMAP.md` task that has one; it holds the agreed behaviour, edge cases and scope.
- `ROADMAP.md`: read before picking the next task or when asked what is planned; it lists open tasks in priority order.

## Reuse before you write

- S3 media: call `apply_s3_media_storage(...)` from `Django/mysite/settings/s3.py`; every settings module that needs S3 already does.
- Probes: `healthz`/`readyz` in `Django/mysite/health.py`. CI (`scripts/ci/dast.sh`) and the chart probes rely on their JSON shape, including `version` = `APP_VERSION`.
- Cluster settings live in `Django/mysite/settings/docker.py` (image and chart both use `mysite.settings.docker`; `production.py` is unused). Required env vars there use `os.environ[...]` so a missing one fails at start: keep that pattern.
- Validation is Django/Wagtail built-ins only: `AUTH_PASSWORD_VALIDATORS`, `WAGTAILDOCS_EXTENSIONS`, `WAGTAILDOCS_MAX_UPLOAD_SIZE` in `Django/mysite/settings/base.py`. Extend these rather than adding a validation library.
- Helm: required secrets go through `required` in `charts/django-app/templates/secret.yaml`; per-env differences go in `values-dev.yaml` / `values-staging.yaml`; env-specific hosts arrive as Argo Helm parameters from `modules/argo-cd/charts/values.yaml`.
- Public hostnames: `local.hosts` in `main.tf`, built from `var.domain` + `var.host_prefixes`. Pass a host from there into modules.
- CI steps: one script per stage in `scripts/ci/`; security results merge through `scripts/ci/generate-report.py`.

## Checks

Run from the repo root. No local venv is committed: create one outside the repo and install `Django/requirements.txt` plus `bandit`.

```sh
# Unit tests (SQLite in memory, no S3): 21 tests, passing
cd Django && DJANGO_SETTINGS_MODULE=mysite.settings.test python manage.py test --noinput home search mysite

# Django system check and migration drift, both read-only
cd Django && DJANGO_SETTINGS_MODULE=mysite.settings.test python manage.py check
cd Django && DJANGO_SETTINGS_MODULE=mysite.settings.test python manage.py makemigrations --check --dry-run

# Bandit, as CI runs it
bandit -r Django/ -c Django/pyproject.toml --severity-level medium --confidence-level medium

# Terraform (needs the existing .terraform/ from init)
terraform validate
terraform fmt -check -recursive   # passing
```

## Traps

- **DNS is manual.** Records are created by hand (CNAME to `terraform output -raw ingress_elb_hostname`); there is no Route53. A fresh bring-up must stop after the ingress LB exists and wait for DNS before cert-manager issues certificates and before checking hosts. Any automation of bring-up must keep that pause.
- Empty account: a plain full plan fails (no cluster, no cert-manager CRDs). Bring-up goes through the phases of `scripts/bring-up.sh` (`docs/DEPLOYMENT.md`); the state bucket is created and imported by hand first.
- `terraform apply` during a cluster pause restores node-group min sizes and undoes the pause. Check `scripts/cluster-pause.sh status` first.
- All three Argo Applications read the chart from `main`; a chart change reaches dev, staging and prod together.
- Image tags drive deploys: `N` (prod), `dev-N`, `staging-N`, set in `Django/Jenkinsfile` and matched by Image Updater regexes. Image Updater writes tags into the Application, never into Git.
- Commit subject markers: `[skip ci]` skips webhook builds; `[with scans]` enables full scans on `dev`.
- Hosts still hard-coded outside `local.hosts`: `Django/Jenkinsfile`, `scripts/cicd.sh`, `tests/run-tests.sh`, and docs. AWS account ID, IRSA role ARNs and bucket names are hard-coded in `charts/django-app/values*.yaml` and `scripts/cluster-pause.sh`; keep them in step with Terraform outputs when names change.
- `local.db_password` reads `charts/django-app/secrets.yaml`; app Secrets in the cluster are created by hand (Argo runs with `createSecrets=false`). `secrets.yaml` files are gitignored; copy from `*.example`.
- `Django/entrypoint.sh` runs `migrate` in every pod at start. Run migrations and seed scripts only when asked.
- `tests/run-tests.sh` acts on the live cluster (deletes pods, restarts rollouts, load test): run it only when asked.
- Docs are bilingual: an edit to `README.md` or `docs/*.md` needs the same edit in `README.uk.md` or `docs/uk/`. Code comments in this repo are Ukrainian.
