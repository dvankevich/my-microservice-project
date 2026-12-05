# Deployment

> **Language:** English is the canonical version. Ukrainian: [uk/DEPLOYMENT.md](uk/DEPLOYMENT.md).

Step-by-step provisioning. After apply, the short check (`kubectl get all` and port-forward while DNS is not ready) is [Quick start](../README.md#quick-start) in the root README. The same section is [Швидкий старт і перевірка](../README.uk.md#швидкий-старт-і-перевірка) in the README українською.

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

> **Load Testing:** For instructions and automated verification scripts covering TLS, High Availability, Zero-Downtime Rolling Updates, and HPA scaling, see [`LOAD_TESTING.md`](./LOAD_TESTING.md) and [`AUTOMATED_TESTING.md`](./AUTOMATED_TESTING.md).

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

Jenkins is provisioned via `./modules/jenkins`, integrating IRSA for passwordless ECR image pushes, JCasC for declarative credentials and job generation, and Kubernetes pod agents running SAST (`Bandit` + `Semgrep`), Secret & IaC scanning (`Gitleaks` + `Trivy`), and `Kaniko`. For a full breakdown of all pipeline stages and developer branching workflows, see [`CI_SECURITY_PIPELINE.md`](./CI_SECURITY_PIPELINE.md) and [`DEVELOPER_WORKFLOW.md`](./DEVELOPER_WORKFLOW.md).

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

1. Open `https://jenkins.dvankevich.pp.ua` in your browser and sign in as `admin`. Without DNS, use `kubectl port-forward -n jenkins svc/jenkins 8080:8080` and open `http://localhost:8080`.

2. Open **`seed-job`** and click **Build Now** to generate the three branch pipelines (`django-wagtail-ci`, `django-wagtail-ci-dev`, and `django-wagtail-ci-staging`) with the GitHub push trigger enabled.

3. Open **`django-wagtail-ci`** and click **Build Now**. Jenkins spawns an ephemeral Kubernetes pod defined in `Django/jenkins-agent.yaml` (`jnlp`, `sast`, `sec-scan`, `kaniko`, and `dast` containers, scheduled away from `jenkins-0` via `podAntiAffinity`). It runs SAST (`scripts/ci/sast.sh`), Secret/IaC checks (`scripts/ci/sec-scan.sh`), and Django/Wagtail unit tests (`scripts/ci/unit-tests.sh`) before Kaniko. Kaniko (`scripts/ci/build-push.sh`, `--snapshot-mode=redo --use-new-run --compressed-caching=false` under a `1450Mi` memory limit) builds `Django/Dockerfile` and pushes `:latest` and `:<BUILD_NUMBER>` to Amazon ECR without modifying Git. The `sast` container keeps `requests.memory: 128Mi` and a `1150Mi` limit so the unit-test install fits. Pod scheduling still uses the `832Mi` request total.

## Deploy Argo CD, Image Updater & End-to-End GitOps CI/CD Pipeline

Argo CD (`./modules/argo-cd`) continuously reconciles the live Kubernetes state in the `wagtail` namespace with the Helm chart definitions stored in `charts/django-app` on the `main` branch, while **Argo CD Image Updater** automatically tracks new numeric image tags in Amazon ECR and overrides `image.tag` in Argo CD without polluting `main` with CI commits.

> **Why Image Updater?** For a detailed breakdown of how automated Git commits in `main` were eliminated, see [`ARGOCD_IMAGE_UPDATER.md`](./ARGOCD_IMAGE_UPDATER.md).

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

Open `https://argocd.dvankevich.pp.ua`, sign in as `admin`, and confirm that **`django-app`** shows **`Synced`** and **`Healthy`** (change the initial admin password under *User Info → Update Password* and optionally delete `argocd-initial-admin-secret`). Without DNS, use `kubectl port-forward -n argocd svc/argo-cd-argocd-server 8081:80` and open `http://localhost:8081`.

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

The tag prefix comes from the checked-out branch (`origin/dev` becomes `dev`). Full details on multi-branch environments, pipeline security checks, and developer workflows are available in [`DEV_STAGING.md`](./DEV_STAGING.md), [`CI_SECURITY_PIPELINE.md`](./CI_SECURITY_PIPELINE.md), and [`DEVELOPER_WORKFLOW.md`](./DEVELOPER_WORKFLOW.md).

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

Retrieve the generated Grafana administrator password and sign in at **`https://grafana.dvankevich.pp.ua`** (`admin`). Without DNS, use `kubectl port-forward -n monitoring svc/grafana 3000:80` and open `http://localhost:3000`.

```
kubectl get secret -n monitoring grafana-admin-secret -o jsonpath='{.data.admin-password}' | base64 -d; echo

```

*(To inspect Prometheus directly without exposing it externally, run `$(terraform output -raw prometheus_port_forward_command)` and open `http://localhost:9090`.)*

> **Grafana & PromQL Guides:** For step-by-step instructions on importing EKS dashboards (`1860`, `15757`, `15760`) and building custom visualizations in Grafana, see [`GRAFANA.md`](./GRAFANA.md). For raw PromQL queries and Prometheus Service Discovery details, see [`PROMETHEUS_PROMQL.md`](./PROMETHEUS_PROMQL.md).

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

Run these commands from the repository root, in this order. One `terraform destroy` leaves Kubernetes finalizers, EBS volumes, load-balancer network interfaces, or versioned S3 objects behind, and then stops with an error.

Leave `module.eks` in place until the volumes are gone. Its `aws-ebs-csi-driver` addon deletes the Prometheus, Grafana, and Jenkins EBS volumes when their claims disappear. Leave `module.vpc` in place until AWS has finished deleting the load balancers. That takes one to three minutes after the Services are gone. A destroy that overlaps it fails with `DependencyViolation` on the network interfaces.

### 1. Delete the Argo CD Applications

`django-app`, `django-app-dev`, and `django-app-staging` are Argo CD `Application` objects, not a local Helm release. `helm uninstall django-app` does not remove them. Delete the Applications while the Argo CD controller is still running. The finalizer `resources-finalizer.argocd.argoproj.io` then removes the workloads in `wagtail`, `wagtail-dev`, and `wagtail-staging`, including the production Service `django-app-django` (`type: LoadBalancer`). Destroying `module.argo_cd` before these objects leaves the finalizer in place and blocks namespace deletion.

`kubectl delete` waits until the Applications are gone:

```
kubectl delete applications --all -n argocd
kubectl delete ns wagtail wagtail-dev wagtail-staging --ignore-not-found

```

`postgres.enabled` is `false`, so the chart does not create an in-cluster Postgres volume.

### 2. Destroy Argo CD, monitoring, Jenkins, and RDS

The `monitoring` and `jenkins` namespaces are `kubernetes_namespace_v1` resources. Destroying the module deletes the namespace and everything in it, including the PersistentVolumeClaims. Do that now, while `aws-ebs-csi-driver` in `module.eks` is still running, so the driver deletes the EBS volumes in AWS. `kubectl delete pvc` after the namespace is gone has nothing left to delete.

```
terraform destroy \
  -target=module.argo_cd \
  -target=module.monitoring \
  -target=module.jenkins \
  -target=module.rds \
  -auto-approve

```

### 3. Destroy the cluster add-ons and wait for the load balancers

`module.cluster_addons` installs `ingress-nginx`, `cert-manager`, `metrics-server`, and the cluster autoscaler. The ingress controller Service is the second external load balancer. Destroy this module on its own, then wait until the PersistentVolumes and the load balancers are gone before touching the VPC. The check also covers the production load balancer if AWS has not released it yet.

```
terraform destroy -target=module.cluster_addons -auto-approve

kubectl get pv
aws elb describe-load-balancers --region eu-central-1 --query 'LoadBalancerDescriptions[].LoadBalancerName'

```

Continue only when `kubectl get pv` reports no volumes and the AWS query prints no names. AWS can take one to three minutes to release the network interfaces.

### 4. Empty the versioned Wagtail media buckets

`wagtail-media-lesson5`, `wagtail-media-lesson5-dev`, and `wagtail-media-lesson5-staging` have versioning enabled and do not set `force_destroy`. Objects left in a bucket make `terraform destroy` fail with `BucketNotEmpty`. `delete-objects` accepts at most 1000 keys per call. Repeat the loop while a bucket still lists versions.

```
for bucket in wagtail-media-lesson5 wagtail-media-lesson5-dev wagtail-media-lesson5-staging; do
  OBJECTS=$(aws s3api list-object-versions --bucket "$bucket" --output json \
    --query '{Objects: [Versions, DeleteMarkers][?@ != null][].{Key:Key,VersionId:VersionId}}' 2>/dev/null || true)
  if echo "$OBJECTS" | grep -q '"Key"'; then
    aws s3api delete-objects --bucket "$bucket" --delete "$OBJECTS" >/dev/null
  fi
done

```

### 5. Drop the state bucket from state and destroy the rest

`module.s3_backend` manages `tfstate-bucket-lesson5`. That bucket holds the active state file from `backend.tf`, so Terraform cannot delete it during `destroy`. Remove the module from state, then destroy what remains: EKS, the node groups, ECR, the media buckets, and the VPC.

```
terraform state rm module.s3_backend
terraform destroy -auto-approve

```

The state bucket stays in AWS and still stores the state. A later apply can use it again.

### 6. Delete the state bucket (optional)

Run this only when `tfstate-bucket-lesson5` is no longer needed, including for a future deployment. The same 1000-key limit applies. Repeat the version cleanup while the bucket still lists versions.

```
OBJECTS=$(aws s3api list-object-versions --bucket tfstate-bucket-lesson5 --output json \
  --query '{Objects: [Versions, DeleteMarkers][?@ != null][].{Key:Key,VersionId:VersionId}}')
if echo "$OBJECTS" | grep -q '"Key"'; then
  aws s3api delete-objects --bucket tfstate-bucket-lesson5 --delete "$OBJECTS" >/dev/null
fi
aws s3api delete-bucket --bucket tfstate-bucket-lesson5 --region eu-central-1

```
