# Automated Infrastructure & Load Testing Script (`run-tests.sh`)

> **Language:** English is the canonical version of this guide. Ukrainian: [uk/AUTOMATED_TESTING.md](uk/AUTOMATED_TESTING.md).

`tests/run-tests.sh` is an end-to-end check of the production `django-app` deployment on Amazon EKS. It checks TLS, high availability and self-healing, a zero-downtime rolling update, external HTTPS load with Horizontal Pod Autoscaler (HPA) monitoring, and, with `--with-db`, the managed Amazon RDS instance. Results go into a timestamped Markdown report.

Django and Wagtail unit tests are a separate command. They run on SQLite and are described in [`../Django/LOCAL-RUN.md`](../Django/LOCAL-RUN.md).

## Prerequisites

### 1. Required CLI Tools

Ensure the following command-line utilities are installed and available in your `PATH`:

| Tool | Purpose | Installation Example (Ubuntu / Debian) |
| :--- | :--- | :--- |
| `kubectl` | Inspecting pods, HPA metrics, and triggering rollouts | `sudo snap install kubectl --classic` |
| `curl` | Probing HTTP redirects and endpoint availability | `sudo apt install -y curl` |
| `openssl` | Inspecting the live Let's Encrypt TLS certificate chain | `sudo apt install -y openssl` |
| `hey` | Generating concurrent external HTTPS load | `sudo apt install -y hey` |

### 2. Cluster & Application Requirements

* `kubectl` context configured to point to the `eks-cluster-demo` cluster (`aws eks update-kubeconfig --region eu-central-1 --name eks-cluster-demo`).
* `metrics-server` running in `kube-system` (installed by `module.cluster_addons`) so HPA reports live CPU utilization.
* `ingress-nginx` and `cert-manager` deployed with an active TLS certificate for the target domain.

## Configuration

The script reads `APP_DOMAIN` and builds the production host as `django-app.$APP_DOMAIN`. That is `host_prefixes.django` plus `terraform output -raw domain`. Namespace, deployment, and region stay in the script.

```bash
APP_DOMAIN=$(terraform output -raw domain) ./run-tests.sh
```

## Usage

### 1. Grant Execute Permissions

```bash
cd tests
chmod +x run-tests.sh
```

### 2. Run Modes

* **Standard Full Suite (~9–10 minutes):**
  Runs all application checks, executes the 3-minute `hey` load test, and waits up to 7 minutes for Kubernetes HPA to complete its 5-minute scale-down stabilization cooldown back to `2` replicas:
  ```bash
  APP_DOMAIN=$(terraform output -raw domain) ./run-tests.sh
  ```

* **Fast Mode (`--fast`, ~4 minutes):**
  Runs all checks and the 3-minute load test, but skips waiting for the post-load HPA scale-down window:
  ```bash
  APP_DOMAIN=$(terraform output -raw domain) ./run-tests.sh --fast
  ```

* **Include the Amazon RDS check (`--with-db`):**
  Adds stage 5. From inside the Django pod it runs `python manage.py check --database default`, and if the AWS CLI is available it records the status of the RDS instance `wagtail-db`. The script does not restart a database pod. In-cluster PostgreSQL is off (`postgres.enabled: false` in `charts/django-app/values.yaml`).
  ```bash
  APP_DOMAIN=$(terraform output -raw domain) ./run-tests.sh --with-db
  ```

Any other flag, including `--help`, is rejected. The script prints the two supported options and exits with status 1.

## Test Stages Breakdown

1. **TLS Certificate & HTTP Redirect Check:**
   Sends an unencrypted request to `http://<DOMAIN>/` to confirm an automatic `301`/`308` redirect to HTTPS, and queries port `443` via `openssl s_client` to record the certificate issuer, subject, and expiration dates.
2. **High Availability & Self-Healing:**
   Checks `kubectl get pods -o wide` to confirm that `django-app-django` replicas are scheduled across multiple worker nodes, then deletes one active pod and measures the time required for the ReplicaSet controller to restore full readiness.
3. **Zero-Downtime Rolling Update:**
   Starts a background HTTP probe loop polling the HTTPS endpoint every `0.5s` while executing `kubectl rollout restart deployment/django-app-django`, verifying that `0` non-`200` responses occur during pod replacement.
4. **External HTTPS Load Test & HPA Scaling:**
   Captures baseline HPA metrics, runs `hey -z 3m -c 30` against the public HTTPS URL, polls `currentReplicas` every `15s` to record peak scale-out, and (unless `--fast` is set) monitors scale-down back to `minReplicas: 2`.
5. **Managed Amazon RDS check (optional, `--with-db`):**
   Reads `POSTGRES_HOST` and `POSTGRES_PORT` from the Django deployment, runs `python manage.py check --database default` in the pod, and appends `aws rds describe-db-instances` output for `wagtail-db` when the AWS CLI is installed.

## Output Report

Upon completion, the script writes a self-contained Markdown report to the current directory named:

```text
test-report-YYYY-MM-DD_HH-MM.md
```

The repository `.gitignore` does not ignore `test-report-*.md`. Commit a report only when you mean to keep that run.