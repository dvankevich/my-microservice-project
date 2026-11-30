# CI/CD and DevSecOps pipeline architecture

> **Language:** English is the canonical version of this guide. Ukrainian: [uk/CI_SECURITY_PIPELINE.md](uk/CI_SECURITY_PIPELINE.md).

This document describes the structure, execution stages, security gates, and the GitOps delivery mechanism for the Django/Wagtail application in the Amazon EKS cluster.

---

## 1. Overall pipeline flow

The pipeline is built on the principles of **Shift-Left Security**, **Commit-free GitOps**, and adaptive check speed:
1. Static checks of code, secrets, and infrastructure configuration, plus Django/Wagtail unit tests, run **before** the Docker image is built. If a critical problem is found, the pipeline stops, without spending node resources on Kaniko and without pushing a vulnerable image to Amazon ECR.
2. After the image is published to ECR, the container image itself is analyzed (**Trivy Image Scan**) and the live environment is dynamically tested (**OWASP ZAP DAST**) after the pod is updated automatically through Argo CD.
3. On the `dev` branch, a **fast baseline set of checks** (~2–2.5 min) runs by default, and the heavy checks (**Semgrep**, **Trivy Image Scan**, **OWASP ZAP**) are enabled by the `[with scans]` marker in the commit message. On `staging` and `main`, the full security set of checks always runs (except DAST on `main`, so production is not scanned).
4. Jenkins **never commits to Git** to update image tags. Delivery of new versions into the cluster is controlled by **Argo CD Image Updater**.

```mermaid
flowchart TD
    Push(["git push to GitHub<br/>(dev / staging / main)"]) --> Webhook["GitHub Webhook<br/>POST /github-webhook/"]
    Webhook --> Jenkins["Jenkins Controller<br/>(jenkins-0 in namespace jenkins)"]

    Jenkins -->|"Creates a Pod agent<br/>(Django/jenkins-agent.yaml)"| Stage1["Stage 1: Verify Environment<br/>Check branch, Job, [skip ci], [with scans]"]

    Stage1 --> Stage2["Stage 2: SAST (scripts/ci/sast.sh)<br/>Container sast: Bandit + Semgrep*"]
    Stage2 -->|"PASS"| Stage3["Stage 3: Secret & IaC Scan (scripts/ci/sec-scan.sh)<br/>Container sec-scan: Gitleaks + Trivy IaC"]
    Stage3 -->|"PASS"| Stage4["Stage 4: Unit Tests (scripts/ci/unit-tests.sh)<br/>Container sast: manage.py test"]
    Stage4 -->|"PASS"| Stage5["Stage 5: Build & Push (scripts/ci/build-push.sh)<br/>Container kaniko + IRSA"]

    Stage5 -->|"Push tags:<br/>dev-N / staging-N / N + latest"| ECR[("Amazon ECR<br/>lesson-5-ecr")]
    Stage5 -->|"PASS (staging / main / [with scans])"| Stage6["Stage 6: Container Image Scan (scripts/ci/image-scan.sh)<br/>Container sec-scan: Trivy Image"]

    ECR -->|"Polling every minute<br/>(newest-build)"| IU["Argo CD Image Updater<br/>(namespace argocd)"]
    IU -->|"Updates the image.tag parameter<br/>(write-back-method: argocd)"| Argo["Argo CD Application"]
    Argo -->|"Rolling Update"| EKS["EKS Workloads<br/>wagtail-dev / wagtail-staging / wagtail"]

    Stage6 -->|"PASS (staging / dev + [with scans])"| Stage7["Stage 7: DAST (scripts/ci/dast.sh)<br/>Container dast: wait for /readyz/ + OWASP ZAP"]
    EKS -.->|"GET /readyz/ -> version == IMAGE_TAG"| Stage7

    Stage2 -.->|"ALWAYS"| Reports["Archive JSON/HTML reports<br/>in Jenkins Build Artifacts"]
    Stage3 -.->|"ALWAYS"| Reports
    Stage6 -.->|"ALWAYS"| Reports
    Stage7 -.->|"ALWAYS"| Reports

```

---

## 2. Check run matrix by branch

| Stage / Tool | `dev` (default) | `dev` with `[with scans]` | `staging` | `main` (prod) |
| --- | --- | --- | --- | --- |
| **Bandit** (Python AST SAST) | Yes | Yes | Yes | Yes |
| **Semgrep** (deep SAST) | No | Yes | Yes | Yes |
| **Gitleaks** (secret scanning) | Yes | Yes | Yes | Yes |
| **Trivy Config** (Terraform / Helm / Dockerfile) | Yes | Yes | Yes | Yes |
| **Django/Wagtail unit tests** (`manage.py test`) | Yes | Yes | Yes | Yes |
| **Kaniko Build & Push** | Yes | Yes | Yes | Yes |
| **Trivy Image** (vulnerabilities in the ECR image) | No | Yes | Yes | Yes |
| **OWASP ZAP** (DAST after deploy to EKS) | No | Yes | Yes | No |
| **Approximate build time** | **~2–2.5 min** | **~8.5 min** | **~8.5 min** | **~4 min** |

The times in the table were measured before the unit-test stage. That stage additionally installs `Django/requirements.txt` in the `sast` container and is therefore longer than this estimate.

---

## 3. Pipeline file structure

To avoid bulky code in the `Jenkinsfile` and to make it possible to run the checks locally, the configuration is split into separate files:

| File | Purpose |
| --- | --- |
| `Django/Jenkinsfile` | Declarative description of the stages, run rules (`[skip ci]`, `[with scans]`), branch checks, and artifact archival. |
| `Django/jenkins-agent.yaml` | Manifest of the temporary Kubernetes Pod agent with `requests` tuned for `t3.small` nodes and `podAntiAffinity` of type `preferred` (weight 100). The scheduler tries not to place the agent on the `jenkins-0` node, but this is not a hard prohibition. |
| `scripts/ci/sast.sh` | POSIX-compatible static code analysis script: always runs `Bandit`, and when `RUN_FULL_SCANS=true` also runs `Semgrep`. |
| `scripts/ci/unit-tests.sh` | POSIX-compatible unit-test script: installs `Django/requirements.txt` and runs `manage.py test` on SQLite (`mysite.settings.test`). |
| `scripts/ci/sec-scan.sh` | POSIX-compatible script for secret detection (`Gitleaks`) and infrastructure checks (`Trivy Config`). |
| `scripts/ci/build-push.sh` | POSIX-compatible script that builds the image with `Kaniko` and pushes it to Amazon ECR. |
| `scripts/ci/image-scan.sh` | POSIX-compatible script that scans the built image in ECR for fixable `CRITICAL` vulnerabilities (`Trivy Image`). |
| `scripts/ci/dast.sh` | POSIX-compatible dynamic testing script: waits for the image tag to update on `/readyz/` and runs `zap-baseline.py`. |
| `.zap/rules.tsv` | OWASP ZAP Baseline rule configuration (separated by tab characters `\t`). |
| `Django/pyproject.toml` | `Bandit` configuration: `migrations`, `venv`, `.venv`, `settings/dev.py`, and `settings/test.py` are excluded. Rule `B101` (assert in tests) is disabled. |
| `.gitleaks.toml` | Exceptions for `*.secrets.yaml.example`, `mysite/settings/dev.py`, and `Django/Dockerfile`. |
| `.trivyignore` | Documented architectural exceptions for `Trivy IaC` (public access to the EKS API, free SSE-S3 encryption, and so on). |

---

## 4. Pod agent containers (`Django/jenkins-agent.yaml`)

For each build, Jenkins brings up a separate Pod with the service account `jenkins-sa` (which has an IAM role via IRSA for read/write access to ECR) and five containers:

1. **`jnlp`** — the standard agent that communicates with the Jenkins controller (`requests: 50m CPU / 128Mi RAM`, `limits: 300m CPU / 256Mi RAM`).
2. **`sast`** (`python:3.13-slim-trixie`) — environment for the Python analyzers and unit tests (`requests: 50m / 128Mi`, `limits: 500m / 1150Mi`).
3. **`sec-scan`** (`public.ecr.aws/docker/library/alpine:3.21`) — lightweight base image for `gitleaks v8.21.2` and `trivy v0.76.2` (`requests: 50m / 128Mi`, `limits: 500m / 512Mi`).
4. **`kaniko`** (`gcr.io/kaniko-project/executor:v1.23.2-debug`) — Docker image builder in userspace without a privileged Docker daemon (`requests: 150m / 256Mi`, `limits: 1000m / 1450Mi`).
5. **`dast`** (`ghcr.io/zaproxy/zaproxy:stable`) — OWASP ZAP environment for dynamic scanning of live environments (`requests: 50m / 192Mi`, `limits: 500m / 768Mi`). There is no separate JVM limit in the container spec. `scripts/ci/dast.sh` passes `-Xmx512m` only to the `zap-baseline.py` process.

> **Memory management on `t3.small` nodes:** Pipeline stages run sequentially, and idle containers are held by the `sleep 99d` command (~2 MiB RAM). The pod's total request is **350m CPU** and **832Mi RAM**, which fits in the free memory of a single `t3.small` node (~1.2 GiB allocatable) without triggering extra Cluster Autoscaler scaling. The scheduler looks at `requests`, so the `sast` memory limit of `1150Mi` (needed for `pip install` of dependencies and `manage.py test`) does not change pod placement. While this stage is running, the `kaniko` container with a `1450Mi` limit is asleep.

---

## 5. Detailed stage description

### Stage 1: `Verify Environment`

* Determines the current branch (`GIT_BRANCH` or via `git rev-parse`) and normalizes its name (`dev`, `staging`, `main`).
* Matches the branch against the Jenkins job name (`JOB_NAME`), to prevent an accidental deploy of code from `dev` into `main`:
* `django-wagtail-ci` ↔ `main` → forms the tag `<BUILD_NUMBER>` and updates `:latest` (`PUSH_LATEST=true`).
* `django-wagtail-ci-staging` ↔ `staging` → forms the tag `staging-<BUILD_NUMBER>` (`PUSH_LATEST=false`).
* `django-wagtail-ci-dev` ↔ `dev` → forms the tag `dev-<BUILD_NUMBER>` (`PUSH_LATEST=false`).


* Checks the `[skip ci]` marker in the subject of the latest commit (`git log -1 --pretty=%s`), not in the body. For an automatic run from a webhook the build becomes `NOT_BUILT` and the following stages do not run. A manual run (`Build Now`) is not stopped by this marker.
* Determines the check mode `RUN_FULL_SCANS`: `'true'` for `staging` and `main`, and for `dev` only if the commit subject contains `[with scans]`. If `[skip ci]` has already taken effect, this marker is no longer read.

### Stage 2: `SAST (Bandit & Semgrep)` (`scripts/ci/sast.sh`)

Runs in the `sast` container:

* **Bandit** (always runs) analyzes the AST of the Python code in the `Django/` directory according to `Django/pyproject.toml`. The command that fails the build requires severity `MEDIUM` and confidence `MEDIUM` at the same time. A medium finding with low confidence does not stop the build.
* **Semgrep** (runs when `RUN_FULL_SCANS=true`) checks the project against the rule sets `p/python`, `p/django`, and `p/dockerfile`. It blocks the build on errors of level `ERROR`.
* **Artifacts:** stores `bandit-report.json` and `semgrep-report.json` in the **Build Artifacts** section.

### Stage 3: `Secret & IaC Scan (Gitleaks & Trivy)` (`scripts/ci/sec-scan.sh`)

Runs in the `sec-scan` container:

* **Gitleaks (`v8.21.2`)** scans the Git repository commit history for API keys, AWS/GitHub tokens, private keys, and passwords, taking the exceptions in `.gitleaks.toml` into account.
* **Trivy Config (`v0.76.2`)** checks Terraform (`*.tf`), Helm charts (`charts/`, `modules/**/charts/` with `--helm-set createSecrets=false`), and `Django/Dockerfile`. It stores the full `HIGH,CRITICAL` report in `trivy-iac-report.json` and blocks the build when `CRITICAL` configuration errors are found.
* **Artifacts:** stores `gitleaks-report.json` and `trivy-iac-report.json`.

### Stage 4: `Unit Tests (Django / Wagtail)` (`scripts/ci/unit-tests.sh`)

Runs in the `sast` container on every branch (`dev`, `staging`, `main`), immediately after the static checks and before Kaniko:

* Installs dependencies from `Django/requirements.txt` into the same interpreter where Bandit has already run.
* Runs `DJANGO_SETTINGS_MODULE=mysite.settings.test python manage.py test --noinput home search mysite`. The `mysite.settings.test` module keeps the tests on SQLite and does not touch PostgreSQL or S3.
* The labels `home search mysite` are set explicitly so that discovery does not walk into unrelated `test*.py` files.
* A test failure stops the pipeline before the image is built and pushed to ECR.

### Stage 5: `Build & Push Docker Image to ECR` (`scripts/ci/build-push.sh`)

Runs in the `kaniko` container only after the static checks and unit tests have passed:

* Runs `/kaniko/executor` with context `${WORKSPACE}/Django` and the flags `--snapshot-mode=redo --use-new-run --compressed-caching=false`, in order to fit within the `1450Mi` memory limit on `t3.small` nodes.
* Authenticates to Amazon ECR automatically through the IAM role of the `jenkins-sa` service account (IRSA) and publishes the built image.

### Stage 6: `Container Image Scan (Trivy)` (`scripts/ci/image-scan.sh`)

Runs in the `sec-scan` container when `RUN_FULL_SCANS=true`:

* Scans the built image directly from Amazon ECR (`${ECR_REPO_URL}:${IMAGE_TAG}`), authenticating via IRSA.
* Prints to the Jenkins log a table of only **fixable** vulnerabilities of level `HIGH` and `CRITICAL` (`--ignore-unfixed`), filtering out background CVEs in the base distribution that have no patches.
* Stores the JSON report `trivy-image-report.json` and blocks the build (`--exit-code 1`) if a fixable vulnerability of level `CRITICAL` is found in the image.

### Stage 7: `DAST (OWASP ZAP)` (`scripts/ci/dast.sh`)

Runs in the `dast` container for the `staging` branch (always) and for the `dev` branch (when `[with scans]` is present):

* **Deploy synchronization:** for 300 seconds the script polls `https://django-app-<env>.dvankevich.pp.ua/readyz/` until Argo CD Image Updater has rolled out the new image version and the endpoint returns `"status": "ready"` with `"version": "${IMAGE_TAG}"` (passed into the container through the `APP_VERSION` variable in the Helm template `deployment.yaml`).
* **Passive scan (`zap-baseline.py`):** crawls the site's public routes (spider) and checks security HTTP headers, cookie flags, stack-trace leaks, and CORS configuration without sending destructive payloads into the database or Wagtail forms.
* **Artifacts:** stores the detailed web report `zap-report.html` and the structured `zap-report.json`.

---

## 6. Continuous delivery (Argo CD Image Updater)

After the image is published to ECR, the GitOps loop in the `argocd` namespace takes over:

1. **Argo CD Image Updater** polls the `lesson-5-ecr` registry every minute.
2. Each `ImageUpdater` is configured for the `newest-build` strategy (sorting by image creation time in ECR) and its own regular expression for filtering tags:
* `django-app-dev-updater` → `regexp:^dev-[0-9]+$` → updates `django-app-dev` (`wagtail-dev`).
* `django-app-staging-updater` → `regexp:^staging-[0-9]+$` → updates `django-app-staging` (`wagtail-staging`).
* `django-app-updater` → `regexp:^[0-9]+$` → updates `django-app` (`wagtail`).


3. When it finds a new tag, Image Updater changes the `image.tag` parameter directly in the Argo CD `Application` resource (`write-back-method: argocd`), after which Argo CD performs a Zero-Downtime Rolling Update of the pods in EKS and passes the new tag into the `APP_VERSION` variable.
