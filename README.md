# AWS EKS Microservice Infrastructure & GitOps Platform (Terraform, Helm, Jenkins, Argo CD, Prometheus & Grafana)

> **Language:** English is the canonical version. [README українською](README.uk.md). The other guides in Ukrainian are in [docs/uk/](docs/uk/).

This repository contains Terraform configurations, Helm charts, and the Django/Wagtail application source code to provision and operate a complete cloud-native platform on AWS (`eu-central-1`):

* **Core AWS Infrastructure**: Remote S3 Terraform state with native S3 locking and public access blocking, a multi-AZ VPC, a private Amazon ECR registry, an Amazon EKS cluster (`t3.small`: node group `general` min 3 / max 9, and a tainted `prod` group min 2 / max 4 for production Django only), and a reusable Amazon RDS / Aurora PostgreSQL module isolated in private subnets.

* **Cluster Add-ons & Storage**: Multi-AZ `ingress-nginx` controller, `cert-manager` with a production Let's Encrypt `ClusterIssuer`, and a cluster-scoped encrypted `ebs-gp3` `StorageClass`.

* **GitOps & DevSecOps CI/CD Pipeline**: A declarative Jenkins CI server using externalized Kubernetes Pod agent templates (`Django/jenkins-agent.yaml`) and modular POSIX scripts (`scripts/ci/`) with Shift-Left security gates (**Bandit** & **Semgrep** SAST, **Gitleaks** secret scanning, **Trivy** IaC scanning), Django/Wagtail unit tests on SQLite, and passwordless **Kaniko** ECR builds via IRSA, paired with Argo CD and **Argo CD Image Updater** for automated, commit-free GitOps continuous delivery. See [`docs/CI_SECURITY_PIPELINE.md`](./docs/CI_SECURITY_PIPELINE.md) and [`docs/DEVELOPER_WORKFLOW.md`](./docs/DEVELOPER_WORKFLOW.md).

* **Observability Stack**: A lightweight Prometheus and **Grafana** monitoring module (`prometheus-server`, `kube-state-metrics`, `prometheus-node-exporter`, and Grafana over HTTPS at `https://grafana.dvankevich.pp.ua`, backed by persistent `ebs-gp3` volumes) tuned for `t3.small` resource limits.

* **Application Workload**: A Django/Wagtail Helm chart (`charts/django-app`) backed by managed AWS RDS PostgreSQL and S3 media via IRSA. Production (`wagtail-media-lesson5`) keeps the L4 `LoadBalancer`, HTTPS Ingress, HPA, and `topologySpreadConstraints`. Pushes to `dev` and `staging` deploy one replica each, without HPA, to their own host, database, and bucket. See [`docs/DEV_STAGING.md`](./docs/DEV_STAGING.md).

## Project Structure

```
my-microservice-project/
├── .gitignore                        # Ignores Terraform state/cache, IDE files, and local secrets.yaml files
├── .gitleaks.toml                    # Gitleaks allowlist rules for example templates and non-production dev settings
├── .trivyignore                      # Documented Trivy IaC baseline exceptions for project architecture trade-offs
├── README.md                         # Overview, module map, and quick start. Deployment steps: docs/DEPLOYMENT.md
├── backend.tf                        # S3 remote state backend configuration (native S3 lockfile)
├── main.tf                           # Root module wiring s3_backend, vpc, ecr, eks, cluster_addons, jenkins, argo_cd, monitoring, media_s3, and rds
├── variables.tf                      # Root input variables (including fallback db_password)
├── outputs.tf                        # Root outputs (S3, VPC, ECR, EKS, Ingress ELB, Jenkins, Argo CD, Prometheus, Grafana, media S3, and RDS)
├── .terraform.lock.hcl               # Provider dependency lock file
├── Django/                           # Django / Wagtail application source code and CI pipeline definition
│   ├── .dockerignore
│   ├── .gitignore                    # Ignores Python cache, virtualenvs, local SQLite, and media artifacts
│   ├── Dockerfile                    # Multi-stage production Docker image (Python 3.13 + Gunicorn, non-root user wagtail)
│   ├── docker-compose.yml            # Local development stack (PostgreSQL + Django + Nginx)
│   ├── entrypoint.sh                 # Runs Django database migrations and starts Gunicorn
│   ├── Jenkinsfile                   # Declarative CI pipeline: SAST, secret/IaC scans, unit tests, Kaniko ECR push, image scan, DAST
│   ├── jenkins-agent.yaml            # Kubernetes Pod agent (jnlp, sast, sec-scan, kaniko, dast) with podAntiAffinity
│   ├── pyproject.toml                # Bandit SAST configuration and exclusion rules
│   ├── manage.py
│   ├── requirements.txt
│   ├── home/
│   ├── mysite/
│   ├── nginx/
│   └── search/
├── scripts/                          # Operational and CI automation scripts
│   ├── bring-up.sh                   # Phased bring-up on an empty account, with the DNS pause
│   ├── cicd.sh                       # Start/stop/status helper for Jenkins and Argo CD workloads
│   ├── cluster-pause.sh              # Pause and resume the EKS cluster without deleting it
│   ├── dev-staging.sh                # Helper for provisioning/managing dev and staging environments
│   └── ci/                           # Modular POSIX sh scripts executed by Jenkins agent containers
│       ├── sast.sh                   # Runs Bandit and Semgrep SAST scans and generates JSON reports
│       ├── sec-scan.sh               # Runs Gitleaks secret detection and Trivy IaC checks (Helm, Terraform, Dockerfile)
│       ├── unit-tests.sh             # Installs Django/requirements.txt and runs manage.py test on SQLite
│       ├── build-push.sh             # Executes Kaniko build and pushes immutable/branch image tags to Amazon ECR
│       ├── image-scan.sh             # Trivy scan of the pushed ECR image (full scans only)
│       ├── dast.sh                   # Waits for /readyz/ then runs OWASP ZAP baseline
│       └── generate-report.py        # Builds the combined security report archived by Jenkins
├── docs/                             # Architectural diagrams, CI/CD guides, and operational references
│   ├── ARCHITECTURE.md               # Overall AWS & Kubernetes architecture diagram
│   ├── DEPLOYMENT.md                 # Step-by-step deploy: ECR, DNS, RDS, Jenkins, Argo CD, Grafana, cleanup
│   ├── uk/                           # Guides in Ukrainian for this directory
│   ├── ARGOCD_IMAGE_UPDATER.md       # Guide on eliminating CI commits to main via Argo CD Image Updater
│   ├── CI_SECURITY_PIPELINE.md       # Detailed breakdown of the DevSecOps CI/CD pipeline and security gates
│   ├── DEVELOPER_WORKFLOW.md         # Developer guide for branch promotion (dev -> staging -> main) and local checks
│   ├── DEV_STAGING.md                # Dev and staging environments: branches, image tags, namespaces, buckets
│   ├── AUTOMATED_TESTING.md          # Documentation for the automated infrastructure test suite
│   ├── GRAFANA.md                    # Guide to Grafana setup, dashboards, and EKS PromQL visualizations
│   ├── LOAD_TESTING.md               # Load testing guide and HPA scaling verification scenarios
│   ├── PROMETHEUS_PROMQL.md          # Practical guide to Prometheus UI, Target Health, and PromQL queries
│   └── dynamodb_terraform_state.md
├── tests/
│   └── run-tests.sh                  # Automated TLS, HA, rolling update, and load testing script
├── modules/
│   ├── argo-cd/
│   │   ├── argo_cd.tf                # Helm releases for Argo CD, Image Updater, IRSA ECR token refresher, and argo-apps chart
│   │   ├── image-updater-values.yaml # Argo CD Image Updater registry and resource configuration
│   │   ├── outputs.tf                # Outputs Argo CD HTTPS URL and initial admin password command
│   │   ├── values.yaml               # Argo CD server configuration (Ingress TLS, server.insecure, resource limits)
│   │   ├── variables.tf              # Release name, namespace, chart versions, OIDC, ECR, and hostname variables
│   │   ├── versions.tf               # Required Helm and Kubernetes provider version constraints
│   │   └── charts/
│   │       ├── Chart.yaml            # Local Helm chart metadata for Argo CD Applications and ImageUpdaters
│   │       ├── values.yaml           # Declarative Application (django-app) and ImageUpdater CR definitions
│   │       └── templates/
│   │           ├── application.yaml   # Argo CD Application CRD template
│   │           ├── image-updater.yaml # Argo CD ImageUpdater (v1alpha1) CRD template
│   │           └── repository.yaml    # Argo CD Git repository Secret template
│   ├── cluster-addons/
│   │   ├── main.tf                   # Multi-AZ ingress-nginx, metrics-server, ebs-gp3 StorageClass, cert-manager, and ClusterIssuer
│   │   ├── outputs.tf                # Exports ingress_elb_hostname and cluster_issuer_name
│   │   ├── variables.tf              # Ingress replica count, ACME email, and ClusterIssuer variables
│   │   └── versions.tf               # Required Helm and Kubernetes provider version constraints
│   ├── ecr/
│   │   ├── ecr.tf
│   │   ├── outputs.tf
│   │   └── variables.tf
│   ├── eks/
│   │   ├── ebs-csi.tf                # OIDC provider, IAM role, and AWS EBS CSI driver add-on
│   │   ├── eks.tf                    # EKS cluster, cluster IAM role, and access configuration
│   │   ├── node.tf                   # Managed node groups (general, prod) and node IAM role
│   │   ├── outputs.tf                # Exports cluster endpoint, name, node role ARN, and OIDC provider outputs
│   │   ├── subnet_tags.tf            # Forgets old aws_ec2_tag resources; subnet tags live in the vpc module
│   │   └── variables.tf
│   ├── jenkins/
│   │   ├── jenkins.tf                # IAM role (IRSA), Kubernetes Namespace/SA, and Jenkins Helm release
│   │   ├── outputs.tf                # Outputs release name, namespace, and HTTPS URL
│   │   ├── values.yaml               # Jenkins controller, plugins (including ansicolor), Ingress, persistence, and JCasC seed-job
│   │   ├── secrets.yaml.example      # Template for Jenkins admin password and GitHub PAT (committed to Git)
│   │   ├── secrets.yaml              # Local sensitive JCasC credentials and admin password (gitignored)
│   │   ├── variables.tf              # Module input variables (including OIDC and dynamic ECR repository URL)
│   │   └── versions.tf               # Required Helm and Kubernetes provider version constraints
│   ├── monitoring/
│   │   ├── grafana-values.yaml       # Grafana persistence, Ingress TLS, resource limits, and Prometheus datasource config
│   │   ├── monitoring.tf             # Kubernetes namespace, Prometheus, Grafana, and monitoring-extras Helm releases
│   │   ├── outputs.tf                # Outputs namespace, Prometheus service URL, Grafana URL, and password commands
│   │   ├── values.yaml               # Prometheus server, node-exporter, and kube-state-metrics resource tuning
│   │   ├── variables.tf              # Release name, namespace, storage class/size, retention, and Grafana variables
│   │   ├── versions.tf               # Required Helm and Kubernetes provider version constraints
│   │   └── charts/
│   │       ├── Chart.yaml            # Local Helm chart metadata for custom scrape targets
│   │       ├── values.yaml           # Custom external/service scrape target definitions
│   │       └── templates/
│   │           └── custom-targets.yaml # Service & Endpoints template for custom Prometheus targets
│   ├── rds/
│   │   ├── aurora.tf                 # Amazon Aurora Cluster, writer/reader instances, and cluster parameter group
│   │   ├── outputs.tf                # Unified writer/reader endpoints, port, DB name, SG ID, and subnet group outputs
│   │   ├── rds.tf                    # Standard aws_db_instance and aws_db_parameter_group
│   │   ├── shared.tf                 # Shared aws_db_subnet_group and aws_security_group
│   │   ├── variables.tf              # Input variables for RDS, Aurora, networking, and DB engine parameters
│   │   └── versions.tf               # Required Terraform and AWS provider version constraints
│   ├── s3-backend/
│   │   ├── outputs.tf                # Outputs S3 bucket name
│   │   ├── s3.tf                     # S3 state bucket, versioning, ownership controls, and public access block
│   │   └── variables.tf              # Bucket name variable
│   ├── media-s3/
│   │   ├── s3.tf                     # Private-write public-read media bucket, encryption, versioning, CORS
│   │   ├── iam.tf                    # IRSA role for the Wagtail ServiceAccount
│   │   ├── outputs.tf                # Bucket name, domain, and role ARN
│   │   ├── variables.tf              # Bucket, OIDC, namespace, and CORS inputs
│   │   └── versions.tf               # Required Terraform and AWS provider version constraints
│   └── vpc/
│       ├── outputs.tf
│       ├── routes.tf
│       ├── variables.tf
│       └── vpc.tf
└── charts/
    └── django-app/
        ├── Chart.yaml
        ├── values.yaml               # Production application configuration (DEBUG=False, empty POSTGRES_HOST, Service, Ingress, HPA)
        ├── values-dev.yaml           # Dev environment overrides (DEBUG=True, ClusterIP, 1 replica, wagtail_dev DB)
        ├── values-staging.yaml       # Staging environment overrides (DEBUG=False, ClusterIP, 1 replica, wagtail_staging DB)
        ├── secrets.yaml.example      # Template for sensitive credentials (committed to Git)
        └── templates/
            ├── serviceaccount.yaml  # ServiceAccount django with the media IRSA role annotation
            ├── configmap.yaml        # Non-sensitive environment variables (including POSTGRES_HOST, CSRF_TRUSTED_ORIGINS, and the media bucket)
            ├── secret.yaml           # Conditional Kubernetes Secret (controlled via createSecrets flag)
            ├── deployment.yaml       # Django/Wagtail Deployment with PostgreSQL readiness initContainer and topologySpreadConstraints
            ├── postgres.yaml         # Optional in-cluster PostgreSQL 16 Deployment and ClusterIP Service (postgres.enabled)
            ├── pvc.yaml              # PersistentVolumeClaim (5Gi) for optional in-cluster PostgreSQL data
            ├── service.yaml          # Configurable Service (LoadBalancer by default, switchable to ClusterIP)
            ├── ingress.yaml          # NGINX Ingress resource with cert-manager TLS annotations
            └── hpa.yaml              # HorizontalPodAutoscaler (2–6 replicas at >70% CPU utilization)

```

For a complete visual overview of the network topology, AWS resources, and Kubernetes workloads, see [`docs/ARCHITECTURE.md`](./docs/ARCHITECTURE.md). The same guides in Ukrainian are in [`docs/uk/`](./docs/uk/).

## Modules Overview

### `s3-backend` (`./modules/s3-backend`)

Provisions remote state storage in AWS using native S3 backend locking:

* **S3 Bucket (`s3.tf`)**: Creates the state bucket (`tfstate-bucket-lesson5`), enables **Versioning** to preserve state history, enforces `BucketOwnerEnforced` object ownership, and configures `aws_s3_bucket_public_access_block` (`block_public_acls`, `block_public_policy`, `ignore_public_acls`, `restrict_public_buckets` all set to `true`) to prevent any public exposure of state files.

* **State Locking**: Locking is handled natively by the S3 backend via `use_lockfile = true` in `backend.tf`. No separate DynamoDB table is required or provisioned.

### `media-s3` (`./modules/media-s3`)

Stores Wagtail images and documents. Each environment has its own bucket and IRSA role:

* **Production (`module.media_s3`)**: Bucket `wagtail-media-lesson5`, role `eks-cluster-demo-django-media`, trusted by `system:serviceaccount:wagtail:django`.

* **Dev (`module.media_s3_dev`)**: Bucket `wagtail-media-lesson5-dev`, role `eks-cluster-demo-django-media-dev`, trusted by `system:serviceaccount:wagtail-dev:django`.

* **Staging (`module.media_s3_staging`)**: Bucket `wagtail-media-lesson5-staging`, role `eks-cluster-demo-django-media-staging`, trusted by `system:serviceaccount:wagtail-staging:django`.

Every bucket has versioning, AES-256 encryption, `BucketOwnerEnforced` ownership, and a public `s3:GetObject` policy. Listing stays private. CORS on each bucket allows that environment's HTTPS origin (and localhost on prod and dev) so the focal-point editor can read images. A role can write only to its own bucket. Pods do not receive static access keys.

`name_suffix` is empty for production, so Terraform keeps the existing role name. Helm `media.bucket` and `serviceAccount.annotations` must match the module for that environment. `terraform output media_s3_role_arn` prints the production role ARN. Dev and staging ARNs are `media_s3_dev_role_arn` and `media_s3_staging_role_arn`.

### `vpc` (`./modules/vpc`)

Provisions core networking in `eu-central-1` (`10.0.0.0/16` by default in `main.tf`) across three availability zones (`eu-central-1a`, `eu-central-1b`, `eu-central-1c`):

* **VPC, Subnets & NAT Gateway (`vpc.tf`)**: Creates a VPC with DNS support and DNS hostnames enabled, three public subnets (`10.0.1.0/24`, `10.0.2.0/24`, `10.0.3.0/24`) with `map_public_ip_on_launch = true`, three private subnets (`10.0.4.0/24`, `10.0.5.0/24`, `10.0.6.0/24`), an Internet Gateway (`igw`), and a single shared NAT Gateway (`nat`) with an Elastic IP (`aws_eip.nat`) placed in the first public subnet (`public[0]`) to keep environment costs low.

* **Routing (`routes.tf`)**: Creates a public route table with a `0.0.0.0/0` route pointing to the Internet Gateway associated with all public subnets, and a shared private route table with a `0.0.0.0/0` route pointing to the NAT Gateway associated with all private subnets.

### `ecr` (`./modules/ecr`)

Provisions a private Amazon ECR repository for container images:

* **Repository (`ecr.tf`)**: Creates an `aws_ecr_repository` (default name `lesson-5-ecr`) with `MUTABLE` image tags, `force_delete = true` (allowing deletion even when images are present), and `scan_on_push = true` enabled for vulnerability scanning.

* **Repository Policy (`ecr.tf`)**: Attaches an `aws_ecr_repository_policy` scoped to the current AWS account (`data.aws_caller_identity.current`) to allow image push and pull operations for account principals and workloads.

### `eks` (`./modules/eks`)

Provisions a managed Amazon EKS cluster in `eu-central-1`. Control plane ENIs and both node groups use the private subnets from the `vpc` module and send outbound traffic through the shared NAT Gateway. Public subnets remain for that NAT Gateway and for internet-facing load balancers.

* **Cluster & IAM Role (`eks.tf`)**: Creates an IAM role for the EKS control plane with `AmazonEKSClusterPolicy` attached, then creates the `aws_eks_cluster` resource (`eks-cluster-demo`). Control plane ENIs are placed only in the private subnets. The cluster is configured with both public and private API endpoint access and uses `authentication_mode = "API"` together with `bootstrap_cluster_creator_admin_permissions = true`.

* **Managed Node Groups (`node.tf`)**: Two `t3.small` groups share the node IAM role and the private subnets. `general` (`main.tf`: `desired_size = 4`, `min_size = 3`, `max_size = 9`, label `role=general`, no taint) runs system add-ons, Ingress, cert-manager, Jenkins, Argo CD, monitoring, and the dev/staging apps. `prod` (`desired_size = 2`, `min_size = 2`, `max_size = 4`, label `role=production`, taint `dedicated=production:NoSchedule`) runs only the production Django pods. DaemonSets that tolerate every taint (`kube-proxy`, `aws-node`, `ebs-csi-node`, `prometheus-node-exporter`) still run on `prod` nodes; without them the node has no network.

  * **Pod density:** The VPC CNI plugin restricts each `t3.small` (2 GiB RAM) to **11 pods**. Production requests are 100m CPU / 200Mi, so two or three Django pods fit on one `prod` node next to those DaemonSets. `max_size = 4` leaves room for the HPA ceiling of 6 replicas plus a rolling-update surge.

  * **Autoscaler Lifecycle Rule:** Both groups set `lifecycle { ignore_changes = [scaling_config[0].desired_size] }` so Terraform does not fight Cluster Autoscaler. Change `desired_size` later with `aws eks update-nodegroup-config`. The managed group is tagged `k8s.io/cluster-autoscaler/eks-cluster-demo=owned`, so the existing autoscaler IAM policy covers `prod` without a new role. `balance-similar-node-groups` does not mix the groups: their labels and taints differ.

* **Subnet tags (`modules/vpc/vpc.tf`)**: Public subnets carry `kubernetes.io/role/elb=1` and `kubernetes.io/cluster/eks-cluster-demo=shared`. Private subnets carry `kubernetes.io/role/internal-elb=1` and the same cluster tag. `ingress-nginx` and the production Django `LoadBalancer` stay on the public subnets. These tags belong to `aws_subnet`, not to a separate `aws_ec2_tag`.

* **EBS CSI Driver & IRSA (`ebs-csi.tf` & `outputs.tf`)**: Provisions an IAM OIDC identity provider for the cluster, creates a dedicated IAM role with `AmazonEBSCSIDriverPolicy` bound to `kube-system:ebs-csi-controller-sa`, installs the `aws-ebs-csi-driver` EKS add-on, and exports `oidc_provider_arn` and `oidc_provider_url` for downstream IRSA roles.

* **IAM Permissions:** The node IAM role is attached with `AmazonEKSWorkerNodePolicy`, `AmazonEKS_CNI_Policy`, and `AmazonEC2ContainerRegistryReadOnly`.

### `cluster-addons` (`./modules/cluster-addons`)

Provisions cluster-wide ingress, metrics for HPA, storage class, and TLS certificate management via the Terraform `helm` and `kubernetes` providers:

* **Multi-AZ `ingress-nginx` (`main.tf`)**: Installs `ingress-nginx` with `replicaCount = 2` and `topologySpreadConstraints` keyed on `topology.kubernetes.io/zone` (`maxSkew = 1`, `whenUnsatisfiable = "ScheduleAnyway"`), sharing a single AWS LoadBalancer without single-AZ failure points.

* **`metrics-server` (`main.tf`)**: Installs chart `3.14.0` into `kube-system` with `--kubelet-insecure-tls`. EKS kubelet certificates do not match the node address, and without this argument the server cannot scrape CPU and memory. `HorizontalPodAutoscaler` uses these metrics.

* **Cluster StorageClass (`main.tf`)**: Provisions `kubernetes_storage_class_v1.ebs_gp3` (`ebs.csi.aws.com`, `volume_binding_mode = "WaitForFirstConsumer"`, `allow_volume_expansion = true`, encrypted `gp3` volumes) at the cluster level so persistent volumes for Jenkins, Prometheus, and Grafana remain decoupled from application Helm charts.

* **`cert-manager` & `ClusterIssuer` (`main.tf`)**: Installs `cert-manager` (`crds.enabled = true`) and provisions the production Let's Encrypt `ClusterIssuer` (`letsencrypt-prod`) using HTTP-01 challenge validation via the `nginx` ingress class.

* **ELB Hostname Output (`outputs.tf`)**: Exports `ingress_elb_hostname`. Public names come from `var.domain` (default `dvankevich.pp.ua`) and `var.host_prefixes`, and `terraform output app_hosts` lists them. Point a `CNAME` for every name except `prometheus` (its Ingress is off) at that ELB hostname. `terraform output -raw acme_email` is the Let's Encrypt address (`admin@<domain>`).

### `jenkins` (`./modules/jenkins`)

Deploys Jenkins into the `jenkins` namespace using the Terraform `helm` and `kubernetes` providers authenticated via short-lived EKS IAM tokens (`data.aws_eks_cluster_auth`):

* **IRSA for Kaniko ECR Builds (`jenkins.tf`)**: Creates an IAM role (`eks-cluster-demo-jenkins-kaniko-role`) with ECR push/pull permissions and binds it to the `jenkins-sa` Kubernetes `ServiceAccount` (`eks.amazonaws.com/role-arn`). Ephemeral Kaniko build pods assume this role automatically without static AWS keys or privileged Docker-in-Docker daemons.

* **Helm Release & Ingress (`jenkins.tf` & `values.yaml`)**: Installs the official `jenkinsci/jenkins` chart (with `ansicolor` plugin enabled for clean ANSI log rendering) as a `ClusterIP` service and exposes it over HTTPS (`https://jenkins.dvankevich.pp.ua`) through `ingress-nginx` and `cert-manager` (`letsencrypt-prod`).

* **Persistent Storage**: Provisions a dedicated `10Gi` AWS EBS volume via the `ebs-gp3` `StorageClass` (`persistence.storageClass = "ebs-gp3"`) to persist `/var/jenkins_home` across pod restarts.

* **Declarative JCasC & Seed Job (`values.yaml` & `secrets.yaml`)**:

  * Injects `module.ecr.repository_url` dynamically via `templatefile` as a global Jenkins environment variable (`ECR_REPO_URL`). The same block sets `APP_DOMAIN` from `var.domain`. The DAST stage in `Django/Jenkinsfile` builds `https://django-app-dev.$APP_DOMAIN` and `https://django-app-staging.$APP_DOMAIN` from it.

  * Loads the Jenkins admin password and GitHub Fine-grained Personal Access Token (`github-token`) from the gitignored `modules/jenkins/secrets.yaml` file.

  * Automatically configures `seed-job` using the `job-dsl` plugin to generate three pipelines with `triggers { githubPush() }` against `https://github.com/dvankevich/my-microservice-project.git` (`Django/Jenkinsfile`): `django-wagtail-ci` (`main`, tags `:<build>` and `:latest`), `django-wagtail-ci-dev` (`dev`, tag `:dev-<build>`), and `django-wagtail-ci-staging` (`staging`, tag `:staging-<build>`).

  * Uses an externalized Pod template (`Django/jenkins-agent.yaml`) and modular POSIX shell scripts (`scripts/ci/sast.sh`, `scripts/ci/sec-scan.sh`, `scripts/ci/build-push.sh`) to run SAST, secret/IaC scanning, and Kaniko image builds.

### `argo-cd` (`./modules/argo-cd`)

Deploys Argo CD and **Argo CD Image Updater** into the `argocd` namespace as the GitOps Continuous Delivery engine:

* **Core Argo CD Release (`argo_cd.tf` & `values.yaml`)**: Installs the official `argoproj/argo-cd` Helm chart as a `ClusterIP` service behind `ingress-nginx` and `cert-manager` (`https://argocd.dvankevich.pp.ua`). Sets `configs.params.server.insecure: true` so TLS terminates cleanly at `ingress-nginx`, and disables optional components (`dex`, `notifications`, `applicationSet`) to conserve pod slots on `t3.small` nodes.

* **IRSA ECR Authentication & Token Refresh (`argo_cd.tf`)**: Provisions an IAM role (`eks-cluster-demo-argocd-ecr-role`) bound to the `ecr-token-refresher` `ServiceAccount` with ECR authorization and read permissions (`ecr:GetAuthorizationToken`, `ecr:ListImages`, `ecr:DescribeImages`, etc.). An initial `Job` (`ecr-token-init`) and a periodic `CronJob` (`ecr-token-refresh`, running every 6 hours via `public.ecr.aws/aws-cli/aws-cli` + `alpine/kubectl`) keep the `ecr-credentials` Docker registry secret valid.

* **Argo CD Image Updater (`argo_cd.tf` & `image-updater-values.yaml`)**: Installs `argocd-image-updater` (`v1.5.0+`), polling Amazon ECR every `1m` without making automated commits to `main`.

* **Declarative Applications & ImageUpdaters Chart (`argo_cd.tf` & `charts/`)**: Deploys a local `argo-apps` Helm release that provisions:

  * Three `Application` resources watching `charts/django-app` on `main`, with automated `prune: true`, `selfHeal: true`, and `createSecrets=false`. Each Application sets `env.POSTGRES_HOST` from `module.rds.db_endpoint` (`terraform output rds_endpoint`) and sets `ingress.host`, `env.ALLOWED_HOSTS`, and `env.CSRF_TRUSTED_ORIGINS` from `terraform output app_hosts`. Those fields stay empty in `charts/django-app`. `django-app` deploys `values.yaml` into `wagtail` (2 replicas, HPA, LoadBalancer). `django-app-dev` and `django-app-staging` add `values-dev.yaml` / `values-staging.yaml` and deploy one replica without HPA, as `ClusterIP`, into `wagtail-dev` and `wagtail-staging`.

  * Three `ImageUpdater` resources (`argocd-image-updater.argoproj.io/v1alpha1`) with `newest-build` and `writeBackConfig.method: argocd`. `django-app-updater` accepts only numeric tags (`regexp:^[0-9]+$`). `django-app-dev-updater` accepts `regexp:^dev-[0-9]+$`. `django-app-staging-updater` accepts `regexp:^staging-[0-9]+$`. Each `namePattern` is an exact application name, so a dev tag cannot move production.

### `monitoring` (`./modules/monitoring`)

Deploys Prometheus and **Grafana** observability into the `monitoring` namespace via Terraform and Helm:

* **Prometheus Stack (`monitoring.tf` & `values.yaml`)**: Installs `prometheus-community/prometheus` with `prometheus-server` (`ClusterIP`, `3d` retention, `5Gi` `ebs-gp3` PersistentVolumeClaim), `kube-state-metrics`, and `prometheus-node-exporter` (DaemonSet on the `general` and `prod` node groups). `alertmanager` and `prometheus-pushgateway` are disabled by default to fit `t3.small` pod density and memory budgets.

* **Grafana Visualization (`monitoring.tf` & `grafana-values.yaml`)**: Installs `grafana/grafana` (`requests: 50m CPU / 128Mi RAM`, `limits: 250m CPU / 256Mi RAM`) backed by a `2Gi` `ebs-gp3` PersistentVolumeClaim (`grafana.db`), exposed over HTTPS (`https://grafana.dvankevich.pp.ua`) via `ingress-nginx` and `cert-manager` (`letsencrypt-prod`), with a generated admin password stored in `grafana-admin-secret` and `Prometheus (main)` pre-configured as the default data source.

* **Custom Scrape Targets Chart (`monitoring.tf` & `charts/`)**: Deploys a local `monitoring-extras` Helm release capable of registering external or custom endpoints via headless `Service` and `Endpoints` manifests with `prometheus.io/scrape: "true"` annotations.

* **Outputs (`outputs.tf`)**: Exports `prometheus_service_url`, `prometheus_port_forward_command`, `grafana_url`, and `grafana_admin_password_command`.

### `rds` (`./modules/rds`)

Provisions a reusable managed relational database layer in AWS capable of deploying either a single **Amazon RDS instance** or a clustered **Amazon Aurora** deployment controlled by the `use_aurora` flag:

* **Dual-Mode Architecture (`rds.tf` & `aurora.tf`)**:

  * `use_aurora = false`: Provisions a standalone `aws_db_instance` paired with a dedicated `aws_db_parameter_group`.

  * `use_aurora = true`: Provisions an `aws_rds_cluster`, a primary `writer` instance (`aws_rds_cluster_instance`), optional `read-only` replicas (`aurora_replica_count`), and an `aws_rds_cluster_parameter_group`.

* **Shared Network & Security Isolation (`shared.tf`)**: Automatically creates an `aws_db_subnet_group` (selecting private subnets when `publicly_accessible = false` or public subnets when `true`) and an `aws_security_group` restricting database port ingress to `allowed_cidr_blocks` (defaulting to the VPC CIDR `10.0.0.0/16`). `egress = []` removes the default allow-all egress. The group is stateful, so replies to allowed inbound connections still pass, and the instance opens no connections of its own.

* **Encryption at Rest**: Storage, automated backups, and snapshots are encrypted (`storage_encrypted = true`) with the free AWS-managed key `aws/rds` in both modes.

* **Dynamic Engine Tuning**: Applies custom database parameters (`max_connections`, `log_statement`, `work_mem`, etc.) via a `dynamic "parameter"` block and exports unified `db_endpoint`, `db_reader_endpoint`, and `db_port` outputs regardless of the underlying engine mode.

## Quick start

On an already deployed stack, `terraform apply` from the repository root installs or updates Jenkins, Argo CD, and the monitoring stack. The full order (image bootstrap, DNS, RDS, pipelines, and cleanup) is in [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md). In Ukrainian: [`docs/uk/DEPLOYMENT.md`](docs/uk/DEPLOYMENT.md) and [README українською](README.uk.md#швидкий-старт-і-перевірка).

```
AWS_PROFILE=zd-admin terraform init
AWS_PROFILE=zd-admin terraform plan
AWS_PROFILE=zd-admin terraform apply
```

On an empty account, a plain `terraform plan` fails because the cluster does not exist yet. Create and import the state bucket, then bring the stack up in phases with `./scripts/bring-up.sh aws`, `addons`, the manual DNS records, and `rest`, as the deployment guide describes.

Confirm the three namespaces:

```
kubectl get all -n jenkins
kubectl get all -n argocd
kubectl get all -n monitoring
```

Ingress names from `terraform output app_hosts` need DNS. Until those `CNAME` records exist, open the UIs with port-forward. Each command holds the terminal. Jenkins already uses local port 8080, so Argo CD is mapped to 8081.

```
kubectl port-forward -n jenkins svc/jenkins 8080:8080
kubectl port-forward -n argocd svc/argo-cd-argocd-server 8081:80
kubectl port-forward -n monitoring svc/grafana 3000:80
```

* Jenkins: `http://localhost:8080`. The admin password is the one in `modules/jenkins/secrets.yaml`.
* Argo CD: `http://localhost:8081`. The Helm release names this Service `argo-cd-argocd-server` (the upstream manifest calls the same Service `argocd-server`). Port 80 is plain HTTP because TLS terminates on ingress. Initial admin password:

```
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
```

* Grafana: `http://localhost:3000`, user `admin`. Password:

```
kubectl get secret -n monitoring grafana-admin-secret -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

Prometheus has no Ingress. `kubectl port-forward -n monitoring svc/prometheus-server 9090:80` opens `http://localhost:9090`.
