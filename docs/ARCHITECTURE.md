# AWS & Kubernetes Infrastructure Architecture

> **Language:** English is the canonical version of this guide. Ukrainian: [uk/ARCHITECTURE.md](uk/ARCHITECTURE.md).

This document provides a visual diagram and architectural overview of the network topology, AWS cloud resources (`eu-central-1`), GitOps CI/CD pipeline, and workloads running inside the Amazon EKS cluster, provisioned and managed via Terraform, Helm, Jenkins, and Argo CD.

## Overall Infrastructure & Network Diagram

```mermaid
flowchart TB
    %% ==================== EXTERNAL & GLOBAL ====================
    subgraph External ["External & SaaS Services"]
        Users(["End Users / Administrator<br/>HTTPS / HTTP"])
        Dev(["Developer / Operator<br/>git push & kubectl"])
        DNS["DNS Provider (dvankevich.pp.ua)<br/>CNAME: django-app, django-app-dev,<br/>django-app-staging, jenkins, argocd, grafana"]
        LetsEncrypt["Let's Encrypt ACME<br/>(HTTP-01 TLS)"]
        GitHub[("GitHub Repository<br/>dvankevich/my-microservice-project")]
    end

    %% ==================== AWS ACCOUNT ====================
    subgraph AWS ["AWS Account — Region: eu-central-1 (Frankfurt)"]
        direction TB

        %% AWS Regional Managed Services
        subgraph AWSManaged ["AWS Regional Services (Outside VPC)"]
            S3[("Amazon S3<br/>tfstate-bucket-lesson5<br/>Terraform State + S3 Lockfile")]
            MediaS3[("Amazon S3 media buckets<br/>wagtail-media-lesson5<br/>wagtail-media-lesson5-dev<br/>wagtail-media-lesson5-staging")]
            ECR[("Amazon ECR<br/>lesson-5-ecr<br/>Container Images")]
            IAM["AWS IAM & EKS OIDC<br/>IRSA Roles (EBS CSI, Kaniko)"]
        end

        %% VPC
        subgraph VPC ["Amazon VPC (10.0.0.0/16) — Multi-AZ (eu-central-1a / 1b / 1c)"]
            direction TB

            IGW["Internet Gateway (igw)"]

            %% Public Subnets
            subgraph PublicSubnets ["Public Subnets: 10.0.1.0/24, 10.0.2.0/24, 10.0.3.0/24 (Route: 0.0.0.0/0 -> IGW)"]
                direction TB

                NAT["NAT Gateway + Elastic IP<br/>(10.0.1.0/24)"]
                IngressELB["AWS LoadBalancer (L7 Shared)<br/>ingress-nginx-controller"]
                AppELB["AWS LoadBalancer (L4 Direct)<br/>django-app-django (Port 80)"]
            end

            %% Private Subnets: control plane ENIs, node groups, and RDS. Egress via NAT.
            subgraph PrivateSubnets ["Private Subnets: 10.0.4.0/24, 10.0.5.0/24, 10.0.6.0/24 (Route: 0.0.0.0/0 -> NAT)"]
                direction TB

                %% EKS Cluster
                subgraph EKS ["Amazon EKS Cluster: eks-cluster-demo (t3.small; general min 3/max 9, prod min 2/max 4)"]
                    direction TB

                    subgraph NS_Sys ["Namespace: kube-system & Cluster Storage"]
                        SysAddons["CoreDNS • VPC CNI • kube-proxy<br/>AWS EBS CSI Driver (IRSA)<br/>Metrics Server (module.cluster_addons)"]
                        StorageCls["StorageClass: ebs-gp3<br/>(Terraform module.cluster_addons)"]
                    end

                    subgraph NS_Ingress ["Namespaces: ingress-nginx & cert-manager"]
                        IngCtrl["ingress-nginx-controller<br/>(2 Replicas, Multi-AZ Spread)"]
                        CertMgr["cert-manager<br/>ClusterIssuer: letsencrypt-prod"]
                    end

                    subgraph NS_Wagtail ["Namespace: wagtail (Application)"]
                        DjangoIng["Ingress: django-app.dvankevich.pp.ua<br/>TLS Secret: django-app-tls"]
                        DjangoSvc["Service: django-app-django<br/>(LoadBalancer / ClusterIP :80 -> :8000)"]
                        HPA["HorizontalPodAutoscaler<br/>2–6 Replicas (CPU > 70%)"]
                        DjangoPods["Deployment: django-app-django<br/>(prod nodes role=production)<br/>InitContainer: wait-for-postgres"]
                        CfgSec["ConfigMap (django-app-config)<br/>Secret (django-app-secret)"]
                    end

                    subgraph NS_Jenkins ["Namespace: jenkins (CI)"]
                        JenkinsIng["Ingress: jenkins.dvankevich.pp.ua (TLS)"]
                        JenkinsCtrl["Jenkins Controller (jenkins-0)<br/>JCasC + seed-job (Django/Jenkinsfile)"]
                        JenkinsSA["ServiceAccount: jenkins-sa (IRSA)"]
                        KanikoPod["Ephemeral Pod Agent<br/>(jnlp, sast, sec-scan, kaniko, dast)"]
                    end

                    subgraph NS_Argo ["Namespace: argocd (GitOps CD)"]
                        ArgoIng["Ingress: argocd.dvankevich.pp.ua (TLS)"]
                        ArgoCtrl["Argo CD Server & Controller<br/>Application: django-app (charts/django-app)"]
                    end

                    subgraph NS_Mon ["Namespace: monitoring (Observability)"]
                        PromSrv["Prometheus Server (ClusterIP :80)<br/>Retention: 3d • kubernetes_sd_config"]
                        PromExporters["kube-state-metrics (1 Replica)<br/>node-exporter (DaemonSet on general and prod)<br/>monitoring-extras Helm Chart"]
                        Grafana["Grafana<br/>grafana.dvankevich.pp.ua<br/>PVC ebs-gp3 2Gi"]
                    end
                end

                EBS_Jenkins[("AWS EBS Volume (gp3, 10Gi)<br/>PVC: jenkins-home")]
                EBS_Prom[("AWS EBS Volume (gp3, 5Gi)<br/>PVC: prometheus-server")]

                subgraph RDSGroup ["Managed Database Layer (module.rds)"]
                    RDSSG["Security Group (wagtail-db-sg)<br/>Inbound: TCP 5432 from 10.0.0.0/16<br/>Egress: none"]
                    RDS["Amazon RDS: wagtail-db<br/>PostgreSQL 16 (db.t3.micro, 20GiB)<br/>Storage encrypted (aws/rds)<br/>DB Subnet Group + Parameter Group<br/>(Switchable to Aurora via use_aurora)"]
                end
            end
        end
    end

    %% ==================== TRAFFIC & CI/CD FLOWS ====================
    %% User Traffic
    Users -->|"HTTPS (443)"| DNS
    Users -->|"HTTP (80) Direct L4"| AppELB
    DNS -->|"Resolve CNAME"| IngressELB
    IngressELB <-->|"Route via IGW"| IGW
    AppELB <-->|"Route via IGW"| IGW

    IngressELB -->|"TCP 80/443"| IngCtrl
    CertMgr <-->|"ACME Challenge"| LetsEncrypt
    CertMgr -.->|"Issue TLS Certs"| IngCtrl

    IngCtrl -->|"django-app.dvankevich.pp.ua"| DjangoIng --> DjangoSvc
    IngCtrl -->|"jenkins.dvankevich.pp.ua"| JenkinsIng --> JenkinsCtrl
    IngCtrl -->|"argocd.dvankevich.pp.ua"| ArgoIng --> ArgoCtrl
    IngCtrl -->|"grafana.dvankevich.pp.ua"| Grafana

    AppELB -->|"TCP 80"| DjangoSvc
    DjangoSvc --> DjangoPods
    HPA -.->|"Autoscale"| DjangoPods
    CfgSec -.->|"Env & Secrets"| DjangoPods

    %% Database Connection
    DjangoPods -->|"TCP 5432 (Internal VPC)"| RDSSG --> RDS

    %% Storage & IAM
    StorageCls -.->|"Dynamic Provisioning"| EBS_Jenkins
    StorageCls -.->|"Dynamic Provisioning"| EBS_Prom
    JenkinsCtrl <-->|"Mount /var/jenkins_home"| EBS_Jenkins
    PromSrv <-->|"Mount TSDB /data"| EBS_Prom
    IAM -.->|"Assume Role (OIDC)"| JenkinsSA
    IAM -.->|"Assume Role (OIDC)"| SysAddons
    IAM -.->|"Assume Role (OIDC)"| DjangoPods
    DjangoPods -->|"IRSA read/write"| MediaS3
    Users -->|"HTTPS GET media"| MediaS3

    %% Monitoring Flows
    Dev -.->|"kubectl port-forward 9090:80"| PromSrv
    PromSrv -->|"Scrape Metrics"| PromExporters
    PromSrv -.->|"Scrape API, Nodes & Pods"| EKS

    %% CI/CD GitOps Loop
    Dev -->|"1. Push code (main, dev, or staging)"| GitHub
    GitHub -->|"2. Webhook POST /github-webhook/"| JenkinsCtrl
    JenkinsCtrl -->|"3. Spawn Agent"| KanikoPod
    JenkinsSA -.->|"4. IRSA Auth"| KanikoPod
    KanikoPod -->|"5. Build Django/Dockerfile & Push :tag"| ECR
    ImgUpd["Image Updater<br/>newest-build"] -->|"6. Set image.tag, no Git commit"| ArgoCtrl
    ArgoCtrl -->|"7. Poll charts/django-app on main"| GitHub
    ArgoCtrl -->|"8. Automated Helm Sync"| NS_Wagtail
    DjangoPods -.->|"9. Pull Image via NAT/IGW"| ECR
    PrivateSubnets -.->|"Outbound via NAT"| NAT

    %% ==================== STYLING ====================
    classDef aws fill:#FF9900,stroke:#232F3E,color:#232F3E,font-weight:bold;
    classDef vpc fill:#F4F8FB,stroke:#147EBA,stroke-width:2px;
    classDef pubSubnet fill:#EBF8F2,stroke:#2E8540,stroke-dasharray: 5 5;
    classDef privSubnet fill:#FFF5F5,stroke:#C53030,stroke-dasharray: 5 5;
    classDef eks fill:#EDF2F7,stroke:#326CE5,stroke-width:2px;
    classDef ns fill:#FFFFFF,stroke:#326CE5,stroke-width:1px;
    classDef db fill:#E6FFFA,stroke:#2B6CB0,stroke-width:2px;
    classDef ext fill:#F7FAFC,stroke:#4A5568;

    class S3,MediaS3,ECR,IAM,IngressELB,AppELB,IGW,NAT,EBS_Jenkins,EBS_Prom aws;
    class VPC vpc;
    class PublicSubnets pubSubnet;
    class PrivateSubnets privSubnet;
    class EKS eks;
    class NS_Sys,NS_Ingress,NS_Wagtail,NS_Jenkins,NS_Argo,NS_Mon ns;
    class RDS,RDSSG db;
    class Users,Dev,DNS,LetsEncrypt,GitHub ext;
```

## Key Architectural Decisions

### 1. Unified Root-Level Repository Layout

* **Infrastructure as Code (`main.tf`, `modules/`, `charts/`):** All Terraform modules (`s3-backend`, `media-s3`, `vpc`, `ecr`, `eks`, `rds`, `cluster-addons`, `jenkins`, `argo-cd`, `monitoring`) and Helm charts reside directly at the repository root, backed by remote S3 state (`tfstate-bucket-lesson5`) with native S3 state locking (`use_lockfile = true`).
* **Application Code (`Django/`):** The Django/Wagtail application, `Dockerfile`, `docker-compose.yml`, and `Jenkinsfile` are consolidated inside `Django/`.

### 2. Network Isolation (VPC `10.0.0.0/16`)

* **Public Subnets (`10.0.1.0/24`, `10.0.2.0/24`, `10.0.3.0/24`):** Host the internet-facing AWS LoadBalancers and the shared NAT Gateway across three Availability Zones (`eu-central-1a`, `1b`, `1c`). Kubernetes selects them for Service type `LoadBalancer` through the tag `kubernetes.io/role/elb=1`.
* **Private Subnets (`10.0.4.0/24`, `10.0.5.0/24`, `10.0.6.0/24`):** Host the EKS control plane ENIs and both node groups. Outbound traffic uses the shared NAT Gateway. Node group `general` (`t3.small`, min 3 / max 9, label `role=general`) runs platform and non-prod workloads. Node group `prod` (`t3.small`, min 2 / max 4, label `role=production`, taint `dedicated=production:NoSchedule`) runs production Django pods. DaemonSets that tolerate every taint still run on `prod`. The same subnets isolate Amazon RDS PostgreSQL 16 (`publicly_accessible = false`). Its storage, backups, and snapshots are encrypted with the AWS-managed key `aws/rds`. Inbound TCP on port `5432` is limited to the VPC CIDR (`10.0.0.0/16`) by `wagtail-db-sg`. That group has no egress rules (`egress = []`). Return traffic for allowed inbound connections still passes because the group is stateful. `module.argo_cd` injects the writer address from `terraform output rds_endpoint` as `env.POSTGRES_HOST`. The hostname is not stored in `charts/django-app/values.yaml`.

### 3. Traffic Routing, High Availability & TLS

* **Shared L7 Ingress (`ingress-nginx` + `cert-manager`):** Routes HTTPS traffic for `django-app`, `django-app-dev`, `django-app-staging`, `jenkins`, `argocd`, and `grafana` through a single AWS LoadBalancer with automated TLS certificate issuance and renewal via Let's Encrypt (`letsencrypt-prod`). The apex is Terraform variable `domain` (default `dvankevich.pp.ua`). `terraform output app_hosts` lists every public name, and each `CNAME` except `prometheus` points at the shared ingress ELB. `ingress.host`, `ALLOWED_HOSTS`, and `CSRF_TRUSTED_ORIGINS` stay empty in the Django chart. Argo CD injects them from that output. Dev and staging application Services are `ClusterIP`. Their ClusterIP stays until the Service object is recreated. Public DNS points at the shared ingress ELB, not at that ClusterIP. The production application Service is a separate `LoadBalancer` on port 80, targeting container port 8000.
* **Workload Distribution (`topologySpreadConstraints`):** `ingress-nginx-controller` replicas spread across Availability Zones. Production `django-app-django` pods schedule only onto node group `prod` and spread softly across hostnames and zones (`ScheduleAnyway`). They scale via HPA (`2–6` replicas). Dev and staging do not select those nodes.

### 4. Cluster Storage & Lightweight Observability (`module.monitoring`)

* **Cluster-Scoped `ebs-gp3` StorageClass:** Provisioned by Terraform inside `module.cluster_addons` (`ebs.csi.aws.com`, `WaitForFirstConsumer`, encrypted `gp3`) so persistent volumes for Jenkins (`10Gi`), Prometheus (`5Gi`), and Grafana (`2Gi`) remain independent of application chart toggles.
* **`metrics-server`:** The same module installs chart `3.14.0` into `kube-system` with `--kubelet-insecure-tls`. HPA reads CPU and memory from it. EKS does not ship this component.
* **Prometheus Stack (`namespace: monitoring`):** Deploys `prometheus-server` (`3d` retention, `ClusterIP` exposed locally via `kubectl port-forward`), `kube-state-metrics`, and `prometheus-node-exporter` across all worker nodes, with Alertmanager and Pushgateway disabled to optimize pod density and memory usage on `t3.small` instances.

### 5. Secretless GitOps CI/CD

* **IRSA (IAM Roles for Service Accounts):** Ephemeral Jenkins Kaniko agents, the `aws-ebs-csi-driver`, and the Wagtail pods (`ServiceAccount: django`) authenticate to AWS APIs via the EKS OIDC provider without static `AWS_ACCESS_KEY_ID` credentials.
* **Wagtail media:** Each environment has its own bucket and IRSA role. Production uses `wagtail-media-lesson5` (`eks-cluster-demo-django-media` for `wagtail:django`). Dev uses `wagtail-media-lesson5-dev`. Staging uses `wagtail-media-lesson5-staging`. Objects are world-readable by direct URL so pages keep stable links. CSS and JavaScript stay in the image via `collectstatic`.
* **Dev and staging:** Pushes to `dev` and `staging` build tags `:dev-<build>` and `:staging-<build>` in the same ECR repository. Argo CD Applications `django-app-dev` and `django-app-staging` read `charts/django-app` from `main` with `values-dev.yaml` and `values-staging.yaml`. Each runs one replica in its own namespace (`wagtail-dev`, `wagtail-staging`), without an HPA, behind the shared ingress (`django-app-dev.dvankevich.pp.ua`, `django-app-staging.dvankevich.pp.ua`). Databases `wagtail_dev` and `wagtail_staging` live on the same RDS instance as production `wagtail`. The branch prefix, `newest-build` tag ordering, buckets, and rollout are described in [`DEV_STAGING.md`](./DEV_STAGING.md).
* **Secret Isolation in Argo CD:** Each `Application` syncs from `charts/django-app` with `createSecrets=false`, keeping runtime secrets decoupled from Git.