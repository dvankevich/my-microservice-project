# Архітектура інфраструктури AWS і Kubernetes

> **Мова:** це копія українською. Основна версія англійською: [../ARCHITECTURE.md](../ARCHITECTURE.md).

Цей документ містить візуальну схему та архітектурний огляд мережевої топології, хмарних ресурсів AWS (`eu-central-1`), GitOps-пайплайну CI/CD і навантажень у кластері Amazon EKS, який створюється й керується через Terraform, Helm, Jenkins і Argo CD.

## Загальна схема інфраструктури та мережі

```mermaid
flowchart TB
    %% ==================== ЗОВНІШНЄ ТА ГЛОБАЛЬНЕ ====================
    subgraph External ["Зовнішні та SaaS-сервіси"]
        Users(["Кінцеві користувачі / адміністратор<br/>HTTPS / HTTP"])
        Dev(["Розробник / оператор<br/>git push і kubectl"])
        DNS["DNS-провайдер (dvankevich.pp.ua)<br/>CNAME: django-app, django-app-dev,<br/>django-app-staging, jenkins, argocd, grafana"]
        LetsEncrypt["Let's Encrypt ACME<br/>(HTTP-01 TLS)"]
        GitHub[("Репозиторій GitHub<br/>dvankevich/my-microservice-project")]
    end

    %% ==================== ОБЛІКОВИЙ ЗАПИС AWS ====================
    subgraph AWS ["Обліковий запис AWS — регіон: eu-central-1 (Франкфурт)"]
        direction TB

        %% Регіональні керовані сервіси AWS
        subgraph AWSManaged ["Регіональні сервіси AWS (поза VPC)"]
            S3[("Amazon S3<br/>tfstate-bucket-lesson5<br/>стан Terraform + lockfile S3")]
            MediaS3[("Бакети Amazon S3 для медіа<br/>wagtail-media-lesson5<br/>wagtail-media-lesson5-dev<br/>wagtail-media-lesson5-staging")]
            ECR[("Amazon ECR<br/>lesson-5-ecr<br/>образи контейнерів")]
            IAM["AWS IAM і EKS OIDC<br/>ролі IRSA (EBS CSI, Kaniko)"]
        end

        %% VPC
        subgraph VPC ["Amazon VPC (10.0.0.0/16) — Multi-AZ (eu-central-1a / 1b / 1c)"]
            direction TB

            IGW["Internet Gateway (igw)"]

            %% Публічні підмережі
            subgraph PublicSubnets ["Публічні підмережі: 10.0.1.0/24, 10.0.2.0/24, 10.0.3.0/24 (маршрут: 0.0.0.0/0 -> IGW)"]
                direction TB

                NAT["NAT Gateway + Elastic IP<br/>(10.0.1.0/24)"]
                IngressELB["AWS LoadBalancer (спільний L7)<br/>ingress-nginx-controller"]
                AppELB["AWS LoadBalancer (прямий L4)<br/>django-app-django (порт 80)"]
            end

            %% Приватні підмережі: ENI control plane, групи вузлів і RDS. Вихід через NAT.
            subgraph PrivateSubnets ["Приватні підмережі: 10.0.4.0/24, 10.0.5.0/24, 10.0.6.0/24 (маршрут: 0.0.0.0/0 -> NAT)"]
                direction TB

                %% Кластер EKS
                subgraph EKS ["Кластер Amazon EKS: eks-cluster-demo (t3.small; general min 3/max 9, prod min 2/max 4)"]
                    direction TB

                    subgraph NS_Sys ["Неймспейс: kube-system і сховище кластера"]
                        SysAddons["CoreDNS • VPC CNI • kube-proxy<br/>AWS EBS CSI Driver (IRSA)<br/>Metrics Server (module.cluster_addons)"]
                        StorageCls["StorageClass: ebs-gp3<br/>(Terraform module.cluster_addons)"]
                    end

                    subgraph NS_Ingress ["Неймспейси: ingress-nginx і cert-manager"]
                        IngCtrl["ingress-nginx-controller<br/>(2 репліки, рознесення Multi-AZ)"]
                        CertMgr["cert-manager<br/>ClusterIssuer: letsencrypt-prod"]
                    end

                    subgraph NS_Wagtail ["Неймспейс: wagtail (застосунок)"]
                        DjangoIng["Ingress: django-app.dvankevich.pp.ua<br/>TLS Secret: django-app-tls"]
                        DjangoSvc["Service: django-app-django<br/>(LoadBalancer / ClusterIP :80 -> :8000)"]
                        HPA["HorizontalPodAutoscaler<br/>2–6 реплік (CPU > 70%)"]
                        DjangoPods["Deployment: django-app-django<br/>(вузли prod, role=production)<br/>InitContainer: wait-for-postgres"]
                        CfgSec["ConfigMap (django-app-config)<br/>Secret (django-app-secret)"]
                    end

                    subgraph NS_Jenkins ["Неймспейс: jenkins (CI)"]
                        JenkinsIng["Ingress: jenkins.dvankevich.pp.ua (TLS)"]
                        JenkinsCtrl["Jenkins Controller (jenkins-0)<br/>JCasC + seed-job (Django/Jenkinsfile)"]
                        JenkinsSA["ServiceAccount: jenkins-sa (IRSA)"]
                        KanikoPod["Тимчасовий Pod-агент<br/>(jnlp, sast, sec-scan, kaniko, dast)"]
                    end

                    subgraph NS_Argo ["Неймспейс: argocd (GitOps CD)"]
                        ArgoIng["Ingress: argocd.dvankevich.pp.ua (TLS)"]
                        ArgoCtrl["Argo CD Server і Controller<br/>Application: django-app (charts/django-app)"]
                    end

                    subgraph NS_Mon ["Неймспейс: monitoring (спостережуваність)"]
                        PromSrv["Prometheus Server (ClusterIP :80)<br/>зберігання: 3d • kubernetes_sd_config"]
                        PromExporters["kube-state-metrics (1 репліка)<br/>node-exporter (DaemonSet на general і prod)<br/>Helm-чарт monitoring-extras"]
                        Grafana["Grafana<br/>grafana.dvankevich.pp.ua<br/>PVC ebs-gp3 2Gi"]
                    end
                end

                EBS_Jenkins[("Том AWS EBS (gp3, 10Gi)<br/>PVC: jenkins-home")]
                EBS_Prom[("Том AWS EBS (gp3, 5Gi)<br/>PVC: prometheus-server")]

                subgraph RDSGroup ["Керований шар бази даних (module.rds)"]
                    RDSSG["Security Group (wagtail-db-sg)<br/>вхід: TCP 5432 з 10.0.0.0/16<br/>egress: немає"]
                    RDS["Amazon RDS: wagtail-db<br/>PostgreSQL 16 (db.t3.micro, 20GiB)<br/>Сховище зашифроване (aws/rds)<br/>DB Subnet Group + Parameter Group<br/>(можна перемкнути на Aurora через use_aurora)"]
                end
            end
        end
    end

    %% ==================== ПОТОКИ ТРАФІКУ ТА CI/CD ====================
    %% Трафік користувачів
    Users -->|"HTTPS (443)"| DNS
    Users -->|"HTTP (80), прямий L4"| AppELB
    DNS -->|"Резолв CNAME"| IngressELB
    IngressELB <-->|"Маршрут через IGW"| IGW
    AppELB <-->|"Маршрут через IGW"| IGW

    IngressELB -->|"TCP 80/443"| IngCtrl
    CertMgr <-->|"Виклик ACME"| LetsEncrypt
    CertMgr -.->|"Випуск TLS-сертифікатів"| IngCtrl

    IngCtrl -->|"django-app.dvankevich.pp.ua"| DjangoIng --> DjangoSvc
    IngCtrl -->|"jenkins.dvankevich.pp.ua"| JenkinsIng --> JenkinsCtrl
    IngCtrl -->|"argocd.dvankevich.pp.ua"| ArgoIng --> ArgoCtrl
    IngCtrl -->|"grafana.dvankevich.pp.ua"| Grafana

    AppELB -->|"TCP 80"| DjangoSvc
    DjangoSvc --> DjangoPods
    HPA -.->|"Автомасштабування"| DjangoPods
    CfgSec -.->|"Змінні та секрети"| DjangoPods

    %% Підключення до бази
    DjangoPods -->|"TCP 5432 (внутрішній VPC)"| RDSSG --> RDS

    %% Сховище та IAM
    StorageCls -.->|"Динамічне виділення"| EBS_Jenkins
    StorageCls -.->|"Динамічне виділення"| EBS_Prom
    JenkinsCtrl <-->|"Монтування /var/jenkins_home"| EBS_Jenkins
    PromSrv <-->|"Монтування TSDB /data"| EBS_Prom
    IAM -.->|"Assume Role (OIDC)"| JenkinsSA
    IAM -.->|"Assume Role (OIDC)"| SysAddons
    IAM -.->|"Assume Role (OIDC)"| DjangoPods
    DjangoPods -->|"Читання/запис через IRSA"| MediaS3
    Users -->|"HTTPS GET медіа"| MediaS3

    %% Потоки моніторингу
    Dev -.->|"kubectl port-forward 9090:80"| PromSrv
    PromSrv -->|"Збір метрик"| PromExporters
    PromSrv -.->|"Збір API, вузлів і подів"| EKS

    %% Цикл CI/CD GitOps
    Dev -->|"1. Пуш коду (main, dev або staging)"| GitHub
    GitHub -->|"2. Webhook POST /github-webhook/"| JenkinsCtrl
    JenkinsCtrl -->|"3. Запуск агента"| KanikoPod
    JenkinsSA -.->|"4. Автентифікація IRSA"| KanikoPod
    KanikoPod -->|"5. Збірка Django/Dockerfile і push :tag"| ECR
    ImgUpd["Image Updater<br/>newest-build"] -->|"6. Запис image.tag, без коміту в Git"| ArgoCtrl
    ArgoCtrl -->|"7. Опитування charts/django-app на main"| GitHub
    ArgoCtrl -->|"8. Автоматичний Helm Sync"| NS_Wagtail
    DjangoPods -.->|"9. Завантаження образу через NAT/IGW"| ECR
    PrivateSubnets -.->|"Вихід через NAT"| NAT

    %% ==================== СТИЛІ ====================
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

## Ключові архітектурні рішення

### 1. Єдина структура репозиторію від кореня

* **Інфраструктура як код (`main.tf`, `modules/`, `charts/`):** Усі модулі Terraform (`s3-backend`, `media-s3`, `vpc`, `ecr`, `eks`, `rds`, `cluster-addons`, `jenkins`, `argo-cd`, `monitoring`) і Helm-чарти лежать безпосередньо в корені репозиторію. Стан зберігається у віддаленому S3 (`tfstate-bucket-lesson5`) із нативним блокуванням стану S3 (`use_lockfile = true`).
* **Код застосунку (`Django/`):** Застосунок Django/Wagtail, `Dockerfile`, `docker-compose.yml` і `Jenkinsfile` зібрані в каталозі `Django/`.

### 2. Мережева ізоляція (VPC `10.0.0.0/16`)

* **Публічні підмережі (`10.0.1.0/24`, `10.0.2.0/24`, `10.0.3.0/24`):** Містять internet-facing AWS LoadBalancer і спільний NAT Gateway у трьох зонах доступності (`eu-central-1a`, `1b`, `1c`). Kubernetes обирає їх для Service типу `LoadBalancer` за тегом `kubernetes.io/role/elb=1`.
* **Приватні підмережі (`10.0.4.0/24`, `10.0.5.0/24`, `10.0.6.0/24`):** Містять ENI control plane EKS і обидві групи вузлів. Вихідний трафік іде через спільний NAT Gateway. Група `general` (`t3.small`, min 3 / max 9, мітка `role=general`) виконує платформні та непродакшн-навантаження. Група `prod` (`t3.small`, min 2 / max 4, мітка `role=production`, taint `dedicated=production:NoSchedule`) виконує продакшн-поди Django. DaemonSet, які толерують будь-який taint, усе одно працюють на `prod`. Ті самі підмережі ізолюють Amazon RDS PostgreSQL 16 (`publicly_accessible = false`). Її сховище, бекапи й снапшоти зашифровані AWS-managed ключем `aws/rds`. Вхідний TCP на порт `5432` дозволений лише з CIDR VPC (`10.0.0.0/16`) через `wagtail-db-sg`. У цієї групи немає правил egress (`egress = []`). Зворотний трафік дозволених вхідних з'єднань проходить, бо група stateful. `module.argo_cd` підставляє адресу writer з `terraform output rds_endpoint` як `env.POSTGRES_HOST`. Хост не зберігається в `charts/django-app/values.yaml`.

### 3. Маршрутизація трафіку, висока доступність і TLS

* **Спільний L7 Ingress (`ingress-nginx` + `cert-manager`):** Маршрутизує HTTPS-трафік для `django-app`, `django-app-dev`, `django-app-staging`, `jenkins`, `argocd` і `grafana` через один AWS LoadBalancer з автоматичним випуском і поновленням TLS-сертифікатів Let's Encrypt (`letsencrypt-prod`). Апекс — змінна Terraform `domain` (default `dvankevich.pp.ua`). `terraform output app_hosts` перелічує всі публічні імена, і кожен `CNAME`, крім `prometheus`, вказує на спільний ingress ELB. `ingress.host`, `ALLOWED_HOSTS` і `CSRF_TRUSTED_ORIGINS` у чарті Django порожні. Argo CD підставляє їх із цього output. Service застосунків dev і staging мають тип `ClusterIP`. Їхній ClusterIP зберігається, доки об'єкт Service не буде створено заново. Публічний DNS вказує на спільний ingress ELB, а не на цей ClusterIP. Service продакшн-застосунку — окремий `LoadBalancer` на порту 80, що спрямовує трафік на порт контейнера 8000.
* **Розподіл навантаження (`topologySpreadConstraints`):** Репліки `ingress-nginx-controller` рознесені по зонах доступності. Продакшн-поди `django-app-django` плануються лише на групу вузлів `prod` і м'яко розподіляються по хостах і зонах (`ScheduleAnyway`). Вони масштабуються через HPA (`2–6` реплік). Dev і staging ці вузли не вибирають.

### 4. Сховище кластера та легка спостережуваність (`module.monitoring`)

* **Кластерний StorageClass `ebs-gp3`:** Створюється Terraform у `module.cluster_addons` (`ebs.csi.aws.com`, `WaitForFirstConsumer`, шифрований `gp3`), тож постійні томи для Jenkins (`10Gi`), Prometheus (`5Gi`) і Grafana (`2Gi`) не залежать від перемикачів чарту застосунку.
* **`metrics-server`:** Той самий модуль ставить чарт `3.14.0` у `kube-system` з `--kubelet-insecure-tls`. HPA читає з нього CPU і пам'ять. EKS цей компонент сам не встановлює.
* **Стек Prometheus (`namespace: monitoring`):** Розгортає `prometheus-server` (зберігання `3d`, `ClusterIP`, локально через `kubectl port-forward`), `kube-state-metrics` і `prometheus-node-exporter` на всіх робочих вузлах. Alertmanager і Pushgateway вимкнені, щоб зменшити щільність подів і споживання пам'яті на інстансах `t3.small`.

### 5. GitOps CI/CD без статичних секретів

* **IRSA (IAM Roles for Service Accounts):** Тимчасові агенти Jenkins Kaniko, `aws-ebs-csi-driver` і поди Wagtail (`ServiceAccount: django`) автентифікуються в API AWS через провайдер OIDC EKS без статичних облікових даних `AWS_ACCESS_KEY_ID`.
* **Медіа Wagtail:** Кожне оточення має власний бакет і роль IRSA. Продакшн використовує `wagtail-media-lesson5` (`eks-cluster-demo-django-media` для `wagtail:django`). Dev — `wagtail-media-lesson5-dev`. Staging — `wagtail-media-lesson5-staging`. Об'єкти доступні для читання всім за прямою URL, щоб сторінки зберігали стабільні посилання. CSS і JavaScript лишаються в образі через `collectstatic`.
* **Dev і staging:** Пуші в `dev` і `staging` збирають теги `:dev-<build>` і `:staging-<build>` у тому самому репозиторії ECR. Application Argo CD `django-app-dev` і `django-app-staging` читають `charts/django-app` з `main` із `values-dev.yaml` і `values-staging.yaml`. Кожен запускає одну репліку у власному неймспейсі (`wagtail-dev`, `wagtail-staging`), без HPA, за спільним ingress (`django-app-dev.dvankevich.pp.ua`, `django-app-staging.dvankevich.pp.ua`). Бази `wagtail_dev` і `wagtail_staging` живуть на тому самому інстансі RDS, що й продакшн `wagtail`. Префікс гілки, порядок тегів `newest-build`, бакети й розгортання описані в [`DEV_STAGING.md`](./DEV_STAGING.md).
* **Ізоляція секретів в Argo CD:** Кожен `Application` синхронізується з `charts/django-app` із `createSecrets=false`, тож рантайм-секрети відділені від Git.
