# Developer guide: working with branches, checks, and releases

> **Language:** English is the canonical version of this guide. Ukrainian: [uk/DEVELOPER_WORKFLOW.md](uk/DEVELOPER_WORKFLOW.md).

This guide describes the day-to-day process of developing, testing, and promoting changes in the `my-microservice-project` repository.

---

## 1. Branching model and environments

The project uses three long-lived branches (`dev`, `staging`, `main`), each tied to its own CI pipeline in Jenkins, a separate PostgreSQL database, a separate S3 bucket for media, and an isolated namespace in the EKS cluster:

| Git branch | Jenkins job | Image tag in ECR | Namespace in EKS | Public URL | Django mode, checks, and resources |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`feature/*`** | *(does not run)* | — | Locally (`manage.py runserver`) | `http://127.0.0.1:8000` | PostgreSQL in Docker, settings `mysite.settings.dev`. See `Django/LOCAL-RUN.md`. |
| **`dev`** | `django-wagtail-ci-dev` | `dev-<BUILD>` | `wagtail-dev` | `https://django-app-dev.dvankevich.pp.ua` | `DEBUG=True`, 1 replica, DB `wagtail_dev`, bucket `wagtail-media-lesson5-dev`. Fast CI by default; full scans + DAST with the `[with scans]` marker. |
| **`staging`** | `django-wagtail-ci-staging` | `staging-<BUILD>` | `wagtail-staging` | `https://django-app-staging.dvankevich.pp.ua` | `DEBUG=False`, 1 replica, DB `wagtail_staging`, bucket `wagtail-media-lesson5-staging`. Full SAST, Trivy Image, and OWASP ZAP DAST always. |
| **`main`** | `django-wagtail-ci` | `<BUILD>` and `latest` | `wagtail` | `https://django-app.dvankevich.pp.ua` | `DEBUG=False`, 2–6 replicas (HPA) on dedicated `prod` nodes, DB `wagtail`, bucket `wagtail-media-lesson5`. Full SAST and Trivy Image always (no DAST). |

Local development with `python manage.py runserver` is `http://127.0.0.1:8000`. The Compose file `Django/docker-compose.yml` is a different stack: nginx publishes port 80, so that site is `http://localhost/`. The `web` container is not published on port 8000 and uses `mysite.settings.docker`.

> **Important about the Helm chart (`charts/django-app/`):** All three applications in Argo CD (`django-app`, `django-app-dev`, `django-app-staging`) render Helm chart templates from the **`main`** branch. Changes to Python code (`Django/`) are picked up immediately on push to the corresponding branch (`dev` or `staging`), while changes to Kubernetes templates (`charts/django-app/templates/*.yaml`) or `values-*.yaml` are applied in the cluster after the merge into `main`.

---

## 2. Local security check before a commit

Because Jenkins runs automatic **SAST**, **Gitleaks**, and **Trivy IaC** checks, it is recommended to run them locally before sending code to GitHub, so you do not wait for a build to finish because of a small mistake.

### Installing the tools (one time)

```bash
pip install bandit semgrep
# On macOS (via Homebrew):
brew install gitleaks trivy

```

### Check commands before `git push`

```bash
# 1. Python code check (Bandit)
bandit -r Django/ -c Django/pyproject.toml --severity-level medium --confidence-level medium

# 2. Django, Wagtail, and Dockerfile rule check (Semgrep)
semgrep scan \
  --config p/python \
  --config p/django \
  --config p/dockerfile \
  --exclude "Django/mysite/settings/dev.py" \
  --exclude "Django/mysite/settings/test.py" \
  --severity ERROR \
  Django/

# 3. Check commits for accidental secrets (Gitleaks)
gitleaks detect --source . --config .gitleaks.toml --verbose

# 4. Helm, Terraform, and Dockerfile check (Trivy IaC)
trivy config \
  --ignorefile .trivyignore \
  --skip-dirs .terraform \
  --helm-set createSecrets=false \
  --severity HIGH,CRITICAL \
  .

```

---

## 3. Step-by-step process of working on a task

### Step 1. Create a `feature` branch from `dev`

Never develop directly on `main` or `staging`. Always branch off from the up-to-date `dev` branch:

```bash
git checkout dev
git pull origin dev
git checkout -b feature/my-new-feature

```

For local development and running migrations, use Docker Compose:

```bash
cd Django
docker compose up --build

```

### Step 2. Check on the `dev` environment

When the feature is ready and the local tests have passed, merge it into the `dev` branch and push it to GitHub:

```bash
git checkout dev
git pull origin dev
git merge feature/my-new-feature
git push origin dev

```

**What happens automatically:**

1. GitHub sends a webhook to Jenkins and starts **`django-wagtail-ci-dev`** in fast mode (~2–2.5 min plus unit tests): `Bandit`, `Gitleaks`, `Trivy IaC`, `manage.py test` in the `sast` container, and an image build via `Kaniko` (`lesson-5-ecr:dev-<N>`) run. A test failure stops the build before the image push.
2. Within 1–2 minutes, Argo CD Image Updater updates `django-app-dev`, and `entrypoint.sh` automatically applies migrations in the `wagtail_dev` database.
3. Check that the changes work at **`https://django-app-dev.dvankevich.pp.ua`** (and, if needed, the current tag of the deployed image at `/readyz/`).

**Running the full security check cycle on `dev` before a release:**
If you added new dependencies to `requirements.txt`, changed the `Dockerfile`, security settings, or public routes, before merging into `staging` run the full scan cycle (`Semgrep` + `Trivy Image` + `OWASP ZAP DAST`) by adding `[with scans]` to the commit message:

```bash
git commit -m "feat(pages): add new landing block [with scans]"
git push origin dev

```

### Step 3. Promote changes to `staging` (pre-release check)

When the changes have been verified on `dev` and are ready for testing under conditions as close as possible to production (`DEBUG=False`, real `ALLOWED_HOSTS` and `CSRF_TRUSTED_ORIGINS`):

```bash
git checkout staging
git pull origin staging
git merge dev
git push origin staging

```

**What happens automatically:**

1. Jenkins starts **`django-wagtail-ci-staging`** with the **full set of security checks** (no need for `[with scans]`): `Bandit`, `Semgrep`, `Gitleaks`, `Trivy IaC`, Django/Wagtail unit tests, `Kaniko` (`lesson-5-ecr:staging-<N>`), `Trivy Image Scan`.
2. After the pod in `wagtail-staging` is updated (checked via `/readyz/`), Jenkins automatically runs an **OWASP ZAP** dynamic scan against **`https://django-app-staging.dvankevich.pp.ua`**.
3. Make sure that static files (WhiteNoise), media uploads to S3, and login forms (CSRF) work without errors, and that the `zap-report.html` report in Jenkins contains no critical warnings.

### Step 4. Release to production (`main`)

After confirming that it works on `staging`, release to `main`:

```bash
git checkout main
git pull origin main
git merge staging
git push origin main

```

**What happens automatically:**

1. Jenkins starts **`django-wagtail-ci`**, runs static checks, Django/Wagtail unit tests, and `Trivy Image Scan`, and publishes the image with the tags `lesson-5-ecr:<N>` and `lesson-5-ecr:latest` (the DAST stage on `main` is skipped so the production environment is not loaded and not spidered).
2. Argo CD Image Updater updates `django-app` in the `wagtail` namespace.
3. Kubernetes performs a Zero-Downtime Rolling Update on the dedicated `prod` nodes (`https://django-app.dvankevich.pp.ua`).
4. Check the sync status in Argo CD (`https://argocd.dvankevich.pp.ua`) and the load metrics in Grafana (`https://grafana.dvankevich.pp.ua`).

---

## 4. Security rules and useful tips

### Working with secrets and environment variables

* **Never commit `secrets.yaml` files** (`charts/django-app/secrets.yaml`, `modules/jenkins/secrets.yaml`). Use only the `*.secrets.yaml.example` templates.
* **Do not put passwords or keys in `ENV` in `Django/Dockerfile`:** `ENV` variables are stored in Docker image metadata and are blocked by the Trivy rule `AVD-DS-0031` (`CRITICAL`). If a value is needed only at build time (as for `collectstatic`), pass it once before the `RUN` command:
```dockerfile
RUN SECRET_KEY="build-only-dummy-key" \
    POSTGRES_DB=build \
    POSTGRES_USER=build \
    POSTGRES_PASSWORD=build \
    POSTGRES_HOST=localhost \
    ALLOWED_HOSTS="*" \
    python manage.py collectstatic --noinput --clear

```



### Controlling the pipeline with commit markers (`[skip ci]` and `[with scans]`)

* **`[skip ci]`** — for an automatic run from a webhook, skips the image build and code checks. The marker must be in the commit subject. A manual **Build Now** still runs the pipeline. Use it **only** when the commit changes documentation alone (`README.md`, `docs/*.md`):
```bash
git commit -m "docs: update CI security pipeline documentation [skip ci]"

```


> **Warning:** Never add `[skip ci]` if the commit contains changes in `Django/`, `scripts/ci/`, `charts/`, `modules/`, `.gitleaks.toml`, `.trivyignore`, or `.zap/rules.tsv`.


* **`[with scans]`** — on the `dev` branch, enables the heavy checks (`Semgrep`, `Trivy Image Scan`, and `OWASP ZAP DAST`). On `staging`, Semgrep, Trivy Image, and DAST are already enabled. On `main`, Semgrep and Trivy Image are already enabled, and DAST never runs: the marker does not enable it on prod.
* **Editing `.zap/rules.tsv`:** the columns in this file (`id`, `action`, `description`) must be separated only by the tab character (`\t`); otherwise the OWASP ZAP parser finishes the DAST stage with error code `3`.

### What to do if a Jenkins build fails

1. Open the build in Jenkins (`https://jenkins.dvankevich.pp.ua`) and see exactly which stage execution stopped on.
2. Download the corresponding report from the **Build Artifacts** section:
* `bandit-report.json` / `semgrep-report.json` — point to the exact file and line of code with a potential vulnerability in Python/Django/Dockerfile.
* `gitleaks-report.json` — shows the commit and the line where a secret was found. If this is a false positive on a test key, add the path to `.gitleaks.toml`; if it is a real token, immediately revoke it in the service and issue a new one.
* `trivy-iac-report.json` — describes a configuration error in Terraform, Helm, or the `Dockerfile`, with a link to the documentation `https://avd.aquasec.com/...`.
* `trivy-image-report.json` — contains the list of fixable vulnerabilities in OS packages or Python dependencies of the built Docker image.
* `zap-report.html` / `zap-report.json` — OWASP ZAP dynamic scan reports with the list of findings (`WARN` / `FAIL`) and the URLs where they were recorded. If DAST failed because of a timeout waiting for the version on `/readyz/`, check the sync status of the corresponding `Application` in Argo CD.
