# AWS EKS Microservice Infrastructure & GitOps Platform (Terraform, Helm, Jenkins, Argo CD, Prometheus & Grafana)

> **Language:** English is the canonical version. Ukrainian: [README.uk.md](README.uk.md). The other Ukrainian guides are in [docs/uk/](docs/uk/).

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
├── README.md                         # Main infrastructure, database, CI/CD, and monitoring documentation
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
│   ├── cicd.sh                       # Start/stop/status helper for Jenkins and Argo CD workloads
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
│   ├── uk/                           # Ukrainian copies of the guides in this directory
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

* **Dynamic Engine Tuning**: Applies custom database parameters (`max_connections`, `log_statement`, `work_mem`, etc.) via a `dynamic "parameter"` block and exports unified `db_endpoint`, `db_reader_endpoint`, and `db_port` outputs regardless of the underlying engine mode.

## Usage

Run Terraform commands from the repository root with valid AWS credentials configured for `eu-central-1`:

```
cd my-microservice-project

```

### Initialize

Download providers, initialize modules, and configure the remote state backend:

```
terraform init

```

### Plan

Ensure `modules/jenkins/secrets.yaml` and `charts/django-app/secrets.yaml` have been created from their `.example` templates, then preview the execution plan:

```
terraform plan

```

### Apply

Provision or update the infrastructure in AWS:

```
terraform apply

```

*(Note: When provisioning a brand-new cluster from scratch, `kubernetes_manifest` in `module.cluster_addons` requires the `cert-manager.io/v1` CRD to exist before planning. Deploy core AWS resources and `cert-manager` first via `terraform apply -target=module.vpc -target=module.ecr -target=module.eks -target=module.rds -target=module.cluster_addons.helm_release.cert_manager`, prepare `modules/jenkins/secrets.yaml`, and then run `terraform apply` to finish deploying `module.cluster_addons`, `module.jenkins`, `module.argo_cd`, and `module.monitoring`.)*

## Build and Push Django Docker Image to ECR (Manual Bootstrap)

Before building the initial image, ensure `Django/mysite/settings/docker.py` configures HTTPS proxy headers and reads `CSRF_TRUSTED_ORIGINS` from the environment so Django 6.1 allows `POST` requests (such as `/admin/login/`) behind `ingress-nginx`:

```
csrf_origins = os.environ.get("CSRF_TRUSTED_ORIGINS", "")
CSRF_TRUSTED_ORIGINS = [
    origin.strip() for origin in csrf_origins.split(",") if origin.strip()
]
SECURE_PROXY_SSL_HEADER = ("HTTP_X_FORWARDED_PROTO", "https")

```

### 1. Export ECR Repository Variables

Retrieve the repository URI from Terraform outputs (using `-raw` to omit quotes) and extract the registry URL and repository name:

```
export AWS_REGION="eu-central-1"
export ECR_REPO_URL=$(terraform output -raw repository_url)
export ECR_REGISTRY="${ECR_REPO_URL%/*}"
export ECR_REPO_NAME="${ECR_REPO_URL#*/}"

```

### 2. Authenticate Docker with Amazon ECR

Log in to your private ECR registry:

```
aws ecr get-login-password --region "$AWS_REGION" | docker login --username AWS --password-stdin "$ECR_REGISTRY"

```

### 3. Build and Push the Docker Image

Navigate to `Django/`, build the image targeting `linux/amd64`, and push it to ECR:

```
cd Django
docker build --platform linux/amd64 -t "$ECR_REPO_URL:latest" .
docker push "$ECR_REPO_URL:latest"
aws ecr list-images --repository-name "$ECR_REPO_NAME" --region "$AWS_REGION"
cd ..

```

*(Once Jenkins and Argo CD are deployed, subsequent image builds and ECR pushes are automated through the `django-wagtail-ci` Kaniko pipeline after passing all SAST, secret, and IaC security checks, and new image tags are deployed automatically by Argo CD Image Updater.)*

## Deploy Ingress, TLS (`cert-manager`), and Django Application to EKS

The `charts/django-app` Helm chart separates non-sensitive configuration (`ConfigMap` via `values.yaml`) from sensitive credentials (`Kubernetes Secret` via `secrets.yaml`), connects to the external AWS RDS PostgreSQL instance (or an optional in-cluster PostgreSQL pod when `postgres.enabled: true`), and supports both direct L4 `LoadBalancer` access and L7 HTTPS termination via `ingress-nginx` and Let's Encrypt.

### 1. Configure `kubectl` for EKS

Update your local kubeconfig to connect to the `eks-cluster-demo` cluster and verify all nodes are `Ready`:

```
aws eks update-kubeconfig --region "$AWS_REGION" --name eks-cluster-demo
kubectl get nodes -L topology.kubernetes.io/zone

```

### 2. Verify `cluster-addons` and Configure DNS

Verify that the Multi-AZ `ingress-nginx-controller` pods are running across distinct Availability Zones, `ebs-gp3` `StorageClass` exists, and `letsencrypt-prod` `ClusterIssuer` is `Ready`:

```
kubectl get pods -n ingress-nginx -o wide
kubectl get sc ebs-gp3
kubectl get clusterissuer

```

Retrieve the `ingress-nginx` AWS LoadBalancer DNS hostname from Terraform outputs:

```
terraform output -raw ingress_elb_hostname

```

Public names are `terraform output app_hosts`, built from `var.domain` and `var.host_prefixes`. Create a `CNAME` for each name except `prometheus` to `ingress_elb_hostname`. The steps below use the default `django-app.dvankevich.pp.ua`.

Configure DNS for your application domain (`django-app.dvankevich.pp.ua`):

* **Recommended (`CNAME` record):** Point `django-app` to the `ingress_elb_hostname` (`<id>.eu-central-1.elb.amazonaws.com`).

* **Alternative (`A` record):** Resolve the ELB's current IPv4 addresses with `dig +short <ingress_elb_hostname>` and add them as `A` records.

Verify DNS propagation before issuing certificates:

```
dig +short django-app.dvankevich.pp.ua

```

### 3. Prepare Local Secrets File

Copy the example secrets template and populate your actual `SECRET_KEY` and `POSTGRES_PASSWORD` (ensure `POSTGRES_PASSWORD` is 8–128 printable ASCII characters without `/`, `@`, `"`, or spaces so it is valid for both AWS RDS and Django). All `**/secrets.yaml` files are excluded via `.gitignore` so credentials are never committed to version control:

```
cp charts/django-app/secrets.yaml.example charts/django-app/secrets.yaml
# Edit charts/django-app/secrets.yaml with your actual credentials

```

### 4. Validate and Install the Helm Chart (`LoadBalancer` + `Ingress`)

In `charts/django-app/values.yaml`, `service.type` is set to `LoadBalancer` by default to expose a direct L4 AWS ELB on port `80 -> 8000`, while `ingress.enabled: true` simultaneously routes HTTPS traffic (`https://django-app.dvankevich.pp.ua`) through the Multi-AZ `ingress-nginx` controller and `cert-manager`:

```
service:
  type: LoadBalancer # Switch: "LoadBalancer" (default) or "ClusterIP" (Ingress-only mode)
  port: 80
  targetPort: 8000

```

Lint the chart and deploy the release into the `wagtail` namespace, passing both `values.yaml` and your local `secrets.yaml`:

```
helm lint ./charts/django-app

helm upgrade --install django-app ./charts/django-app \
  -n wagtail \
  --create-namespace \
  -f ./charts/django-app/values.yaml \
  -f ./charts/django-app/secrets.yaml \
  --set env.POSTGRES_HOST=$(terraform output -raw rds_endpoint) \
  --set ingress.host=django-app.$(terraform output -raw domain) \
  --set env.ALLOWED_HOSTS=django-app.$(terraform output -raw domain) \
  --set env.CSRF_TRUSTED_ORIGINS=https://django-app.$(terraform output -raw domain)

```

`env.POSTGRES_HOST`, `ingress.host`, `ALLOWED_HOSTS`, and `CSRF_TRUSTED_ORIGINS` are empty in git. Without these flags the pods have no database host and no public name. Argo CD sets them from `terraform output rds_endpoint` and `terraform output app_hosts`, so a GitOps sync does not need the flags. The prefix `django-app` is `host_prefixes.django`.

*(To deploy without creating a separate application ELB and route traffic solely through `ingress-nginx`, override the switch with `--set service.type=ClusterIP`. If updating an existing deployment manually after pushing a new image with the `:latest` tag, run `kubectl rollout restart deployment/django-app-django -n wagtail`.)*

### 5. Verify the Deployment, LoadBalancer, and TLS Certificate

Check that all pods are `Running`, `django-app-django` has an `EXTERNAL-IP` LoadBalancer, and the TLS `Certificate` reaches `READY: True` (takes \~1–2 minutes for the Let's Encrypt HTTP-01 challenge):

```
kubectl get pods,svc,ingress,certificate,hpa,secret -n wagtail

```

Verify both L7 HTTPS access (via `ingress-nginx`) and direct L4 HTTP access (via the `LoadBalancer` service):

```
curl -I https://django-app.dvankevich.pp.ua
curl -I http://$(kubectl get svc django-app-django -n wagtail -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')

```

### 6. Create Django/Wagtail Superuser

Once the `django` pods reach the `1/1 Running` state (ensuring database migrations in `entrypoint.sh` have completed), create an administrative user non-interactively via environment variables:

```
kubectl exec deployment/django-app-django -n wagtail -- \
  env DJANGO_SUPERUSER_USERNAME=admin \
      DJANGO_SUPERUSER_EMAIL=admin@example.com \
      DJANGO_SUPERUSER_PASSWORD=your_password \
  python manage.py createsuperuser --noinput

```

*(Alternatively, run `kubectl exec -it deployment/django-app-django -n wagtail -- python manage.py createsuperuser` for interactive prompts.)*

Afterward, sign in to the Wagtail admin interface at `https://django-app.dvankevich.pp.ua/admin/`.

> **Note:** Because application data is stored in the managed Amazon RDS PostgreSQL database (`wagtail-db`), tables and user accounts persist independently of EKS pod lifecycles.

## Horizontal Pod Autoscaler (HPA) Configuration

`module.cluster_addons` installs `metrics-server` chart `3.14.0` into `kube-system` with `--kubelet-insecure-tls`. Without those metrics, `HorizontalPodAutoscaler` reports `cpu: <unknown>/70%` and cannot scale workloads.

On a cluster where the release was installed by hand, import it once before apply. A plain apply fails because the Helm name is already taken:

```
terraform import 'module.cluster_addons.helm_release.metrics_server' kube-system/metrics-server
```

### 1. Verify metrics

Metrics appear about 30–60 seconds after the pod is Ready:

```
kubectl top nodes
kubectl top pods -n wagtail

```

### 2. Configure HPA Parameters in `values.yaml`

The Helm chart (`templates/hpa.yaml` using `autoscaling/v2`) scales `django-app-django` based on CPU utilization relative to the pod's `100m` CPU request:

```
replicaCount: 2

resources:
  requests:
    cpu: 100m
    memory: 200Mi
  limits:
    cpu: 400m
    memory: 400Mi

autoscaling:
  enabled: true
  minReplicas: 2
  maxReplicas: 6
  targetCPUUtilizationPercentage: 70

```

Apply the configuration and verify that HPA reads live CPU utilization (`cpu: 1%/70%`) and maintains between `2` and `6` replicas:

```
helm upgrade --install django-app ./charts/django-app \
  -n wagtail \
  -f ./charts/django-app/values.yaml \
  -f ./charts/django-app/secrets.yaml \
  --set env.POSTGRES_HOST=$(terraform output -raw rds_endpoint) \
  --set ingress.host=django-app.$(terraform output -raw domain) \
  --set env.ALLOWED_HOSTS=django-app.$(terraform output -raw domain) \
  --set env.CSRF_TRUSTED_ORIGINS=https://django-app.$(terraform output -raw domain)

kubectl get hpa,pods -n wagtail

```

> **Load Testing:** For instructions and automated verification scripts covering TLS, High Availability, Zero-Downtime Rolling Updates, and HPA scaling, see [`docs/LOAD_TESTING.md`](./docs/LOAD_TESTING.md) and [`docs/AUTOMATED_TESTING.md`](./docs/AUTOMATED_TESTING.md).

## Pod Distribution & High Availability (`topologySpreadConstraints`)

By default, the Kubernetes scheduler places new pods based solely on available node resources. During pod recreation (self-healing) or HPA scale-out events, multiple Django replicas can end up scheduled on the same worker node, reducing fault tolerance if that node or Availability Zone fails.

To prevent single-node concentration, both the Ingress layer (`modules/cluster-addons/main.tf`, spreading `ingress-nginx-controller` across `topology.kubernetes.io/zone`) and the application layer (`charts/django-app/templates/deployment.yaml`) enforce `topologySpreadConstraints`:

```
topologySpreadConstraints:
  - maxSkew: 1
    topologyKey: kubernetes.io/hostname
    whenUnsatisfiable: ScheduleAnyway
    labelSelector:
      matchLabels:
        app: {{ .Release.Name }}-django
  - maxSkew: 1
    topologyKey: topology.kubernetes.io/zone
    whenUnsatisfiable: ScheduleAnyway
    labelSelector:
      matchLabels:
        app: {{ .Release.Name }}-django

```

* **`maxSkew: 1`:** Limits the difference in Django pod counts between any two worker nodes, and between any two Availability Zones, to at most `1`.

* **`topologyKey: kubernetes.io/hostname`:** Spreads pods across distinct EKS worker nodes. One node group over three subnets does not guarantee a node in each AZ, so the zone key is a separate soft preference.

* **`whenUnsatisfiable: ScheduleAnyway`:** Applies a soft scheduling constraint so pods are evenly balanced during normal operation and self-healing, while still allowing replicas to run on a surviving node if another node becomes unavailable.

Production (`values.yaml`) also sets `nodePlacement.enabled: true`: `nodeSelector` `role=production` and a toleration for `dedicated=production:NoSchedule`. The taint keeps every other workload off those nodes. The selector keeps production off `general`. Dev and staging set `nodePlacement.enabled: false`. Apply the `prod` node group and wait until its nodes are `Ready` before this chart revision is on `main`. If Argo syncs the selector first, production pods stay `Pending`.

Verify that Django and Ingress replicas are scheduled across distinct nodes and Availability Zones:

```
kubectl get pods -n wagtail -o wide
kubectl get pods -n ingress-nginx -o wide

```

## Deploy Managed Database (AWS RDS / Aurora)

The reusable `./modules/rds` Terraform module abstracts database provisioning behind a single `use_aurora` boolean switch, automatically creating the `aws_db_subnet_group`, `aws_security_group`, and engine-specific parameter group (`aws_db_parameter_group` or `aws_rds_cluster_parameter_group`).

### 1. Module Usage Example (`main.tf`)

In `main.tf`, `locals` reads `POSTGRES_PASSWORD` directly from the gitignored `charts/django-app/secrets.yaml` file (falling back to `var.db_password` if the file is absent) so Terraform and Kubernetes share a single source of truth for credentials:

```
locals {
  django_secrets = try(
    yamldecode(file("${path.module}/charts/django-app/secrets.yaml")).secrets,
    {}
  )
  db_password = coalesce(
    try(local.django_secrets["POSTGRES_PASSWORD"], null),
    var.db_password
  )
}

module "rds" {
  source = "./modules/rds"

  name                 = "wagtail-db"
  use_aurora           = false # false = standard RDS instance; true = Aurora Cluster + writer
  aurora_replica_count = 0     # Number of read-only replicas when use_aurora = true

  # --- Standard RDS-only ---
  engine                     = "postgres"
  engine_version             = "16"
  parameter_group_family_rds = "postgres16"
  allocated_storage          = 20

  # --- Aurora-only ---
  engine_cluster                = "aurora-postgresql"
  engine_version_cluster        = "16.4"
  parameter_group_family_aurora = "aurora-postgresql16"
  # Aurora PostgreSQL does not support db.t3.micro. db.t3.medium is not Free Tier.
  aurora_instance_class         = "db.t3.medium"

  # --- Common Configuration ---
  instance_class          = "db.t3.micro"
  db_name                 = "wagtail"
  username                = "wagtail_user"
  password                = local.db_password
  vpc_id                  = module.vpc.vpc_id
  subnet_private_ids      = module.vpc.private_subnets
  subnet_public_ids       = module.vpc.public_subnets
  publicly_accessible     = false
  allowed_cidr_blocks     = ["10.0.0.0/16"]
  multi_az                = false
  backup_retention_period = 1
  skip_final_snapshot     = true

  parameters = {
    max_connections = "100"
    log_statement   = "ddl"
    work_mem        = "8192" # 8 MB (specified in KB for PostgreSQL)
  }

  tags = {
    Environment = "dev"
    Project     = "wagtail-eks"
  }
}

```

### 2. Input Variables Reference (`modules/rds/variables.tf`)

| Variable | Type | Default | Description | 
| ----- | ----- | ----- | ----- | 
| `name` | `string` | *(required)* | Base identifier used to name the RDS instance or Aurora cluster, subnet group, security group, and parameter group. | 
| `use_aurora` | `bool` | `false` | Architecture mode switch: `true` deploys an Amazon Aurora cluster (`aws_rds_cluster` + writer/reader instances); `false` deploys a single standard `aws_db_instance`. | 
| `engine` | `string` | `"postgres"` | Database engine for standard RDS (`postgres`, `mysql`, `mariadb`, etc.). | 
| `engine_version` | `string` | `"16"` | Engine version for standard RDS (accepts major version like `"16"` or specific minor version like `"17.2"`). | 
| `parameter_group_family_rds` | `string` | `"postgres16"` | Parameter group family for standard RDS. Must match `engine` and `engine_version` (e.g., `postgres16`, `postgres17`, `mysql8.0`). | 
| `allocated_storage` | `number` | `20` | Storage capacity in GiB for standard RDS (not used by Aurora, which scales storage automatically). | 
| `engine_cluster` | `string` | `"aurora-postgresql"` | Database engine for Aurora clusters (`aurora-postgresql` or `aurora-mysql`). | 
| `engine_version_cluster` | `string` | `"16.4"` | Engine version for Aurora clusters (must be an AWS-supported Aurora release). | 
| `parameter_group_family_aurora` | `string` | `"aurora-postgresql16"` | Cluster parameter group family for Aurora. Must match `engine_cluster` and `engine_version_cluster` (e.g., `aurora-postgresql16`, `aurora-mysql8.0`). | 
| `aurora_replica_count` | `number` | `0` | Number of read-only Aurora replica instances created alongside the primary `writer` instance when `use_aurora = true`. | 
| `aurora_instance_class` | `string` | `"db.t3.medium"` | Instance class for the Aurora writer and readers. `db.t3.micro` is invalid for Aurora PostgreSQL. `db.t3.medium` is the smallest supported class and is not part of the AWS Free Tier. | 
| `instance_class` | `string` | `"db.t3.micro"` | Instance class for standard RDS. `db.t3.micro` is AWS Free Tier compatible. | 
| `db_name` | `string` | *(required)* | Name of the initial database created when the instance or cluster initializes. | 
| `username` | `string` | *(required)* | Master database administrator username. | 
| `password` | `string` (`sensitive`) | *(required)* | Master database administrator password (8–128 printable ASCII characters, excluding `/`, `@`, `"`, and spaces). | 
| `multi_az` | `bool` | `false` | Enables Multi-AZ standby replication for standard RDS (`use_aurora = false`). | 
| `backup_retention_period` | `number` | `1` | Number of days to retain automated backups (`0` disables automated backups). | 
| `skip_final_snapshot` | `bool` | `true` | Skips creating a final DB snapshot on deletion (`true` recommended for dev/test; set to `false` in production). | 
| `vpc_id` | `string` | *(required)* | ID of the VPC where the database and its Security Group are created. | 
| `subnet_private_ids` | `list(string)` | *(required)* | List of private subnet IDs used by `aws_db_subnet_group` when `publicly_accessible = false`. | 
| `subnet_public_ids` | `list(string)` | *(required)* | List of public subnet IDs used by `aws_db_subnet_group` when `publicly_accessible = true`. | 
| `publicly_accessible` | `bool` | `false` | Controls public IP allocation and subnet selection (`false` isolates the database in private subnets; `true` places it in public subnets). | 
| `db_port` | `number` | `5432` | TCP port opened in the Security Group and assigned to the database (`5432` for PostgreSQL, `3306` for MySQL/MariaDB). | 
| `allowed_cidr_blocks` | `list(string)` | `["10.0.0.0/16"]` | CIDR ranges permitted to connect to `db_port`. Egress is `egress = []`: the group does not let the database open its own connections. | 
| `parameters` | `map(string)` | `max_connections="100"`, `log_statement="ddl"`, `work_mem="8192"` | Key-value map of custom engine parameters applied to the DB or Cluster Parameter Group (`pending-reboot`). | 
| `tags` | `map(string)` | `{}` | Map of AWS resource tags applied to all resources created by the module. | 

### 3. How to Switch Database Type, Engine, Instance Class & Scaling

All database architecture settings are controlled via `module "rds"` in `main.tf`:

* **Switch between Standard RDS PostgreSQL and Amazon Aurora PostgreSQL:**
  `engine_cluster = "aurora-postgresql"`, `engine_version_cluster = "16.4"`, `parameter_group_family_aurora = "aurora-postgresql16"`, and `aurora_instance_class = "db.t3.medium"` are already set in `main.tf`. Switching modes is `use_aurora = true`. `instance_class` stays the standard RDS class. `db.t3.medium` is the smallest Aurora PostgreSQL class and is not part of the AWS Free Tier.

  * **Standard RDS PostgreSQL (AWS Free Tier compatible):**

    ```
    use_aurora     = false
    instance_class = "db.t3.micro"
    
    ```

  * **Amazon Aurora PostgreSQL Cluster:**

    ```
    use_aurora           = true
    aurora_replica_count = 1 # 1 primary writer + 1 read-only replica (set 0 for writer-only)
    
    ```

* **Change PostgreSQL Version or Reuse the Module for MySQL:**

  * To change the PostgreSQL major version, update `engine_version` and `parameter_group_family_rds` (e.g., `"17"` and `"postgres17"`) or `engine_version_cluster` and `parameter_group_family_aurora`.

  * When reusing `./modules/rds` in another project with MySQL, set `engine = "mysql"` (`parameter_group_family_rds = "mysql8.0"`) or `engine_cluster = "aurora-mysql"` (`parameter_group_family_aurora = "aurora-mysql8.0"`) along with `db_port = 3306`.

* **Scale Compute, Storage, or High Availability:**

  * Upgrade `instance_class` (e.g., from `"db.t3.micro"` to `"db.t3.small"` or `"db.t3.medium"`).

  * Increase `allocated_storage` (e.g., from `20` to `50` GiB) for standard RDS.

  * Enable `multi_az = true` for synchronous standby failover on standard RDS.

* **Tune PostgreSQL Engine Parameters:**
  Adjust entries in the `parameters` map (PostgreSQL memory parameters such as `work_mem` must be specified as integer strings in **kilobytes**, e.g., `"8192"` for `8 MB`):

  ```
  parameters = {
    max_connections            = "200"
    log_statement              = "ddl"
    log_min_duration_statement = "500"
    work_mem                   = "16384"
  }
  
  ```

### 4. Provision RDS and Connect Django/Wagtail

1. **Apply the `rds` module via Terraform:**

   ```
   terraform init
   terraform apply -target=module.rds
   terraform output -raw rds_endpoint
   
   ```

2. **Verify the RDS instance and custom parameter group in AWS:**

   ```
   aws rds describe-db-instances \
     --region eu-central-1 \
     --db-instance-identifier wagtail-db \
     --query 'DBInstances[0].{Status:DBInstanceStatus,Engine:Engine,Version:EngineVersion,Class:DBInstanceClass,Endpoint:Endpoint.Address}'
   
   aws rds describe-db-parameters \
     --region eu-central-1 \
     --db-parameter-group-name wagtail-db-rds-params \
     --source user \
     --output table
   
   ```

3. **Leave the database host and the public names out of git.** `postgres.enabled` is already `false`. `env.POSTGRES_HOST`, `ingress.host`, `ALLOWED_HOSTS`, and `CSRF_TRUSTED_ORIGINS` in `charts/django-app` stay empty. `module.argo_cd` sets `env.POSTGRES_HOST` from `module.rds.db_endpoint` and the three name fields from `terraform output app_hosts` on `django-app`, `django-app-dev`, and `django-app-staging`. A full `terraform apply` updates those Applications. `env.POSTGRES_USER` stays `"wagtail_user"`. Ensure `django-app-secret` in `wagtail` holds the matching `POSTGRES_PASSWORD` (and the same secret in `wagtail-dev` and `wagtail-staging`):

   ```
   helm template django-app ./charts/django-app \
     -s templates/secret.yaml \
     -f ./charts/django-app/secrets.yaml \
     --set createSecrets=true | kubectl apply -n wagtail -f -
   
   ```

4. **Let Argo CD write the host and the public names.** Do not commit an RDS hostname or a site name into the chart. After apply, Argo CD puts `POSTGRES_HOST` from `terraform output -raw rds_endpoint` and the names from `terraform output app_hosts` into each environment. A direct Helm install outside Argo CD must pass `--set env.POSTGRES_HOST`, `--set ingress.host`, `--set env.ALLOWED_HOSTS`, and `--set env.CSRF_TRUSTED_ORIGINS`.

## Deploy Jenkins CI/CD Server & DevSecOps Kaniko Pipeline

Jenkins is provisioned via `./modules/jenkins`, integrating IRSA for passwordless ECR image pushes, JCasC for declarative credentials and job generation, and Kubernetes pod agents running SAST (`Bandit` + `Semgrep`), Secret & IaC scanning (`Gitleaks` + `Trivy`), and `Kaniko`. For a full breakdown of all pipeline stages and developer branching workflows, see [`docs/CI_SECURITY_PIPELINE.md`](./docs/CI_SECURITY_PIPELINE.md) and [`docs/DEVELOPER_WORKFLOW.md`](./docs/DEVELOPER_WORKFLOW.md).

### 1. Configure DNS for Jenkins

In your DNS provider for `dvankevich.pp.ua`, create a `CNAME` record for `jenkins` pointing to the same `ingress_elb_hostname` (`<id>.eu-central-1.elb.amazonaws.com`) used by `django-app`:

```
terraform output -raw ingress_elb_hostname
dig +short jenkins.dvankevich.pp.ua

```

### 2. Check Cluster Capacity

`main.tf` sets the `general` node group to desired 4, minimum 3, maximum 9. `modules/eks/node.tf` sets the tainted `prod` group to desired 2, minimum 2, maximum 4. Both groups use `t3.small`. Jenkins, Argo CD, Prometheus, Grafana, and CI agent pods schedule on `general`. Production Django schedules on `prod`. Do not resize `general` to 5/5/6. That is not the configuration in Git.

```
kubectl get nodes -L node.kubernetes.io/instance-type,role

```

### 3. Configure Local Jenkins Secrets (`secrets.yaml`)

1. Generate a **Fine-grained Personal Access Token** in GitHub (*Settings → Developer settings → Personal access tokens → Fine-grained tokens*) scoped to `dvankevich/my-microservice-project` with **`Contents: Read-only`** permission (because Argo CD Image Updater handles image tag updates in Kubernetes, Jenkins never writes commits back to Git).

2. Copy the example secrets template and populate your Jenkins admin password and GitHub PAT:

```
cp modules/jenkins/secrets.yaml.example modules/jenkins/secrets.yaml
# Edit modules/jenkins/secrets.yaml with your admin password and github_pat_... token

```

### 4. Apply Terraform to Deploy Jenkins & IRSA

Initialize the providers and apply the configuration (`module.cluster_addons` ensures the `ebs-gp3` `StorageClass` exists prior to creating the Jenkins PVC):

```
terraform init
terraform apply

```

*(Note: If the `jenkins` namespace already exists in the cluster from a prior manual installation, import it into state first via `terraform import module.jenkins.kubernetes_namespace_v1.jenkins jenkins` before running `terraform apply`.)*

### 5. Verify Jenkins Pod, IRSA ServiceAccount, and TLS Certificate

Confirm that `jenkins-sa` carries the IRSA role annotation, the `10Gi` EBS `PersistentVolumeClaim` is `Bound`, `jenkins-0` reaches `2/2 Running`, and the TLS `Certificate` is `READY: True`:

```
kubectl get sa jenkins-sa -n jenkins -o yaml
kubectl get pvc,pv,pods,svc,ingress,certificate -n jenkins

```

### 6. Generate and Run the CI Pipeline (`django-wagtail-ci`)

1. Open `https://jenkins.dvankevich.pp.ua` in your browser and sign in as `admin`.

2. Open **`seed-job`** and click **Build Now** to generate the three branch pipelines (`django-wagtail-ci`, `django-wagtail-ci-dev`, and `django-wagtail-ci-staging`) with the GitHub push trigger enabled.

3. Open **`django-wagtail-ci`** and click **Build Now**. Jenkins spawns an ephemeral Kubernetes pod defined in `Django/jenkins-agent.yaml` (`jnlp`, `sast`, `sec-scan`, `kaniko`, and `dast` containers, scheduled away from `jenkins-0` via `podAntiAffinity`). It runs SAST (`scripts/ci/sast.sh`), Secret/IaC checks (`scripts/ci/sec-scan.sh`), and Django/Wagtail unit tests (`scripts/ci/unit-tests.sh`) before Kaniko. Kaniko (`scripts/ci/build-push.sh`, `--snapshot-mode=redo --use-new-run --compressed-caching=false` under a `1450Mi` memory limit) builds `Django/Dockerfile` and pushes `:latest` and `:<BUILD_NUMBER>` to Amazon ECR without modifying Git. The `sast` container keeps `requests.memory: 128Mi` and a `1150Mi` limit so the unit-test install fits. Pod scheduling still uses the `832Mi` request total.

## Deploy Argo CD, Image Updater & End-to-End GitOps CI/CD Pipeline

Argo CD (`./modules/argo-cd`) continuously reconciles the live Kubernetes state in the `wagtail` namespace with the Helm chart definitions stored in `charts/django-app` on the `main` branch, while **Argo CD Image Updater** automatically tracks new numeric image tags in Amazon ECR and overrides `image.tag` in Argo CD without polluting `main` with CI commits.

> **Why Image Updater?** For a detailed breakdown of how automated Git commits in `main` were eliminated, see [`docs/ARGOCD_IMAGE_UPDATER.md`](./docs/ARGOCD_IMAGE_UPDATER.md).

### 1. Protect Existing `django-app-secret` from Pruning

Because `charts/django-app/values.yaml` in Git leaves `secrets.SECRET_KEY` and `secrets.POSTGRES_PASSWORD` empty, the Argo CD `Application` sets `createSecrets=false`. Annotate the pre-existing `django-app-secret` in `wagtail` with `Prune=false` so Argo CD never deletes it during automated syncs:

```
kubectl annotate secret django-app-secret -n wagtail \
  argocd.argoproj.io/sync-options=Prune=false --overwrite

```

### 2. Configure DNS for Argo CD

In your DNS provider for `dvankevich.pp.ua`, create a `CNAME` record for `argocd` pointing to the shared `ingress_elb_hostname`:

```
terraform output -raw ingress_elb_hostname
dig +short argocd.dvankevich.pp.ua

```

### 3. Apply Terraform to Deploy Argo CD & Image Updater

Run `terraform init` and `terraform apply` from the repository root to install `argo-cd`, the IRSA ECR token refresher (`ecr-token-init` + `ecr-token-refresh` `CronJob`), `argocd-image-updater`, and `argo-cd-apps`:

```
terraform init
terraform apply

```

### 4. Verify Argo CD Pods, Image Updater, TLS Certificate, and Sign In

Check that all Argo CD and Image Updater pods are `Running`, `ecr-credentials` secret is populated, the Let's Encrypt `Certificate` reaches `READY: True`, and both `Application` and `ImageUpdater` CRDs are active:

```
kubectl get pods,svc,ingress,certificate,applications,imageupdaters -n argocd
kubectl get secret ecr-credentials -n argocd

```

Retrieve the initial password for the `admin` user:

```
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -d; echo

```

Open `https://argocd.dvankevich.pp.ua`, sign in as `admin`, and confirm that **`django-app`** shows **`Synced`** and **`Healthy`** (change the initial admin password under *User Info → Update Password* and optionally delete `argocd-initial-admin-secret`).

### 5. Configure GitHub Webhook for Automated CI/CD

In GitHub (`dvankevich/my-microservice-project` → **Settings → Webhooks → Add webhook**), configure push notifications to Jenkins:

* **Payload URL:** `https://jenkins.dvankevich.pp.ua/github-webhook/` *(the trailing `/` is required so Jenkins returns `200` rather than an HTTP `302` redirect)*

* **Content type:** `application/json`

* **Secret:** *(leave blank)*

* **Events:** `Just the push event`

### 6. End-to-End GitOps Flow Overview

```mermaid
flowchart TD
    Dev(["Developer"]) -->|"1. git push (main / staging / dev)"| GitHub[("GitHub Repository<br/>dvankevich/my-microservice-project<br/>(Clean branches — no CI commits)")]
    GitHub -->|"2. Webhook POST /github-webhook/"| Jenkins["Jenkins Controller<br/>(jenkins namespace)"]
    Jenkins -->|"3. Provision Ephemeral Agent Pod<br/>(Django/jenkins-agent.yaml)"| Agent

    subgraph Agent ["Kubernetes Pod Agent (IRSA)"]
        SAST["sast Container<br/>(Bandit & Semgrep)"] -->|"Pass"| SecScan["sec-scan Container<br/>(Gitleaks & Trivy IaC)"]
        SecScan -->|"Pass"| Tests["sast Container<br/>(manage.py test)"]
        Tests -->|"Pass"| Kaniko["kaniko Container<br/>(Build Django/Dockerfile)"]
    end

    Kaniko -->|"4. Push :BUILD_NUMBER & :latest<br/>(or :dev-N / :staging-N)"| ECR[("Amazon ECR<br/>lesson-5-ecr")]

    ImgUpdater["Argo CD Image Updater<br/>(argocd namespace)"] -->|"5. Poll newest-build tags (1m)"| ECR
    ImgUpdater -->|"6. Override image.tag parameter<br/>(write-back-method: argocd)"| ArgoCD["Argo CD<br/>(argocd namespace)"]
    GitHub -->|"7. Helm chart on main<br/>charts/django-app"| ArgoCD
    ArgoCD -->|"8. Automated Sync (Helm)"| EKS["Amazon EKS Cluster<br/>(wagtail / wagtail-staging / wagtail-dev)"]
    EKS -.->|"9. Pull image tag"| ECR
    EKS <-->|"10. PostgreSQL (port 5432)"| RDS[("Amazon RDS / Aurora<br/>wagtail-db")]

```

1. Push an application change in `Django/` to `main` (or `dev` / `staging`).

2. GitHub triggers the matching Jenkins job (`django-wagtail-ci`, `django-wagtail-ci-dev`, or `django-wagtail-ci-staging`) via the webhook.

3. The ephemeral agent pod runs **SAST** (`Bandit`, and `Semgrep` when full scans are on) and **Secret/IaC scans** (`Gitleaks` + `Trivy`). On `dev`, Semgrep, the image scan, and DAST stay off unless the commit message contains `[with scans]`.

4. **Unit tests** then run in the `sast` container (`mysite.settings.test`, SQLite). If they fail, Kaniko does not push an image.

5. **Kaniko** builds `Django/Dockerfile` and pushes `:<BUILD_NUMBER>` and `:latest` (or `:dev-<BUILD_NUMBER>` / `:staging-<BUILD_NUMBER>`) to ECR. Jenkins does not commit the tag back to Git.

6. **Argo CD Image Updater** polls Amazon ECR every minute, detects the newest build tag matching the environment's pattern, and updates the `image.tag` Helm parameter directly on the corresponding Argo CD `Application` resource (`write-back-method: argocd`).

7. Argo CD rolls out the new pod in `wagtail` (or `wagtail-dev` / `wagtail-staging`). The pod connects to the managed Amazon RDS PostgreSQL database. On `staging`, and on `dev` when the commit contains `[with scans]`, Jenkins then runs the Trivy image scan and OWASP ZAP against the new deployment. `main` runs the image scan and skips DAST.

The tag prefix comes from the checked-out branch (`origin/dev` becomes `dev`). Full details on multi-branch environments, pipeline security checks, and developer workflows are available in [`docs/DEV_STAGING.md`](./docs/DEV_STAGING.md), [`docs/CI_SECURITY_PIPELINE.md`](./docs/CI_SECURITY_PIPELINE.md), and [`docs/DEVELOPER_WORKFLOW.md`](./docs/DEVELOPER_WORKFLOW.md).

## Deploy Prometheus & Grafana Monitoring (`./modules/monitoring`)

Prometheus and **Grafana** are provisioned via `./modules/monitoring`, providing Kubernetes Service Discovery (`kubernetes_sd_config`), node-level hardware metrics, Kubernetes object state metrics, and interactive HTTPS dashboards.

### 1. Resource & Storage Configuration (`values.yaml` & `grafana-values.yaml`)

To run reliably alongside existing workloads on `t3.small` worker nodes (2 GiB RAM, 11 pods per node), the module applies the following configuration:

* **Enabled Components:**

  * `prometheus-server` (`requests: 100m CPU / 384Mi RAM`, `limits: 500m CPU / 1Gi RAM`) with `3d` TSDB retention and a `5Gi` `ebs-gp3` PersistentVolumeClaim. The 1Gi limit covers WAL replay of the existing TSDB; 512Mi was OOMKilled on startup.

  * `grafana` (`requests: 50m CPU / 128Mi RAM`, `limits: 250m CPU / 256Mi RAM`) with a `2Gi` `ebs-gp3` PersistentVolumeClaim for persistent dashboards and credentials, HTTPS Ingress (`https://grafana.dvankevich.pp.ua`), and `Prometheus (main)` pre-configured as the default data source.

  * `kube-state-metrics` (`requests: 25m CPU / 64Mi RAM`, `limits: 100m CPU / 128Mi RAM`) for Deployment, Pod, HPA, and PVC state metrics.

  * `prometheus-node-exporter` (`requests: 25m CPU / 32Mi RAM`, `limits: 100m CPU / 64Mi RAM`) deployed as a DaemonSet across all worker nodes.

* **Disabled Optional Components:** `alertmanager` and `prometheus-pushgateway` are disabled (`enabled: false`) to save pod slots and memory.

### 2. Configure DNS for Grafana

In your DNS provider for `dvankevich.pp.ua`, create a `CNAME` record for `grafana` pointing to the shared `ingress_elb_hostname`:

```
terraform output -raw ingress_elb_hostname
dig +short grafana.dvankevich.pp.ua

```

### 3. Provision Prometheus & Grafana via Terraform

Ensure `module.cluster_addons` has provisioned the `ebs-gp3` `StorageClass` and the cluster has 5 active `t3.small` nodes, then apply `module.monitoring`:

```
terraform init -upgrade
terraform apply -target=module.cluster_addons -target=module.monitoring

```

### 4. Verify Storage, Pods, TLS Certificate, and Access Grafana

Confirm that both PVCs (`prometheus-server` and `grafana`) are `Bound` to EBS volumes, `grafana` reaches `1/1 Running`, `node-exporter` runs on every worker including the `prod` group, and `grafana-tls` reaches `READY: True`:

```
kubectl get sc ebs-gp3
kubectl get pvc,pods,svc,ingress,certificate -n monitoring -o wide

```

Retrieve the generated Grafana administrator password and sign in at **`https://grafana.dvankevich.pp.ua`** (`admin`):

```
kubectl get secret -n monitoring grafana-admin-secret -o jsonpath='{.data.admin-password}' | base64 -d; echo

```

*(To inspect Prometheus directly without exposing it externally, run `$(terraform output -raw prometheus_port_forward_command)` and open `http://localhost:9090`.)*

> **Grafana & PromQL Guides:** For step-by-step instructions on importing EKS dashboards (`1860`, `15757`, `15760`) and building custom visualizations in Grafana, see [`docs/GRAFANA.md`](./docs/GRAFANA.md). For raw PromQL queries and Prometheus Service Discovery details, see [`docs/PROMETHEUS_PROMQL.md`](./docs/PROMETHEUS_PROMQL.md).

## How to Verify the Jenkins Job

### 1. Verify GitHub Webhook Delivery

1. Open your repository on GitHub (`dvankevich/my-microservice-project`) and navigate to **Settings → Webhooks**.

2. Click on `https://jenkins.dvankevich.pp.ua/github-webhook/` and open the **Recent Deliveries** tab.

3. Confirm that the latest `push` delivery has a green checkmark and an HTTP **`200`** response.

### 2. Inspect Build History, Security Reports, and Console Output in Jenkins

1. Open `https://jenkins.dvankevich.pp.ua` and select the **`django-wagtail-ci`** job (or `django-wagtail-ci-dev` / `django-wagtail-ci-staging`).

2. Check **GitHub Hook Log** in the left sidebar to confirm Jenkins received the webhook event for the target branch.

3. Open the triggered build (`#<BUILD_NUMBER>`) and click **Console Output** to verify each stage:

   * **Pod Provisioning:** Jenkins creates an ephemeral `jenkins-kaniko-agent` pod (`jnlp`, `sast`, `sec-scan`, and `kaniko` containers) scheduled on a separate node from `jenkins-0`.

   * **`Verify Environment`:** Prints `Target ECR Repository`, `Tracked branch`, and `Image tag`.

   * **`SAST (Bandit & Semgrep)`:** Scans Python and Django/Wagtail/Dockerfile code (`scripts/ci/sast.sh`).

   * **`Secret & IaC Scan (Gitleaks & Trivy)`:** Scans Git history for leaked secrets and checks Terraform/Helm/Dockerfile configs (`scripts/ci/sec-scan.sh`).

   * **`Unit Tests (Django / Wagtail)`:** Installs `Django/requirements.txt` in the `sast` container and runs `manage.py test home search mysite` with `mysite.settings.test`. A failure stops the build before Kaniko.

   * **`Build & Push Docker Image to ECR`:** Kaniko builds `Django/Dockerfile` (`scripts/ci/build-push.sh`), pushes the build tag (and `:latest` on `main`) to ECR, and completes cleanly without making any commits to Git.

4. In the build summary page under **Build Artifacts**, inspect the generated security reports: `bandit-report.json`, `semgrep-report.json`, `gitleaks-report.json`, and `trivy-iac-report.json`.

### 3. Verify Pushed Image Tags in Amazon ECR

Confirm via AWS CLI that the new build tag exists in your ECR repository:

```
aws ecr describe-images \
  --repository-name lesson-5-ecr \
  --region eu-central-1 \
  --query 'sort_by(imageDetails,& imagePushedAt)[-8:].[imagePushedAt,join(`,`, imageTags)]' \
  --output text

```

## How to View the Result in Argo CD

### 1. Check Application Sync, Image Updater, and Health Status

1. Open `https://argocd.dvankevich.pp.ua` and sign in as `admin`.

2. On the **Applications** dashboard, click on the **`django-app`** card (or `django-app-dev` / `django-app-staging`).

3. Verify the status indicators at the top of the application view:

   * **App Health:** **`Healthy`**. Production includes the HPA (`2–6`). Dev and staging run one replica with autoscaling disabled, so those Applications have no HPA.

   * **Current Sync Status:** **`Synced`** to `main` (displays the developer's latest commit SHA without automated CI tag commits).

   * Under **Parameters** (`App Details → Parameters`), verify that Argo CD Image Updater has populated `image.tag = <BUILD_NUMBER>` (or `dev-<BUILD_NUMBER>` / `staging-<BUILD_NUMBER>`).

### 2. Inspect the Resource Tree, ReplicaSets, and Running Image Tag

1. In the **`django-app`** resource view (Tree or List view), locate **`Deployment` (`django-app-django`)**:

   * During a rollout, Argo CD displays the newly created **`ReplicaSet`** scaling up to `2` healthy **`Pod`** replicas (`django-app-django-<new-hash>-...`) while the previous `ReplicaSet` scales down to `0` pods.

   * Older `ReplicaSet` objects remain visible with `0` pods (up to Kubernetes' default `revisionHistoryLimit: 10`) so instant rollbacks are possible without rebuilding images.

2. Click on one of the active **`django-app-django-...` Pod** nodes and open the **Summary** or **Live Manifest** tab to verify that `spec.containers[0].image` matches `<account_id>.dkr.ecr.eu-central-1.amazonaws.com/lesson-5-ecr:<BUILD_NUMBER>`.

### 3. Verify via `kubectl` and Live HTTPS Endpoint

Confirm from the CLI that `ImageUpdater` is `Ready`, `Application` has the updated `image.tag` parameter, and the running `Deployment` uses the exact tag built by Jenkins:

```
kubectl get imageupdater,application -n argocd
kubectl get application django-app -n argocd -o jsonpath='{.spec.source.helm.parameters}'; echo
kubectl get deploy django-app-django -n wagtail -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
kubectl get rs,pods -n wagtail
curl -I https://django-app.dvankevich.pp.ua

```

## Cleanup

Destroy the Argo CD `Application` and `module.argo_cd` first (so Argo CD finalizers clean up managed resources cleanly), remove the `django-app` Helm release, destroy `module.monitoring`, `module.rds`, and `module.jenkins` (along with their EBS `PersistentVolumeClaim` volumes), and finally run `terraform destroy` to clean up `cluster_addons` (including `metrics-server` and the `ingress-nginx` ELB), EKS, ECR, and VPC:

```
terraform destroy -target=module.argo_cd

helm uninstall django-app -n wagtail
kubectl delete pvc django-app-postgres-pvc -n wagtail --ignore-not-found

terraform destroy -target=module.monitoring
kubectl delete pvc -n monitoring --all

terraform destroy -target=module.rds
terraform destroy -target=module.jenkins
kubectl delete pvc -n jenkins --all

terraform destroy

```