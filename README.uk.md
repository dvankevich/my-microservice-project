# Інфраструктура мікросервісів на AWS EKS і платформа GitOps (Terraform, Helm, Jenkins, Argo CD, Prometheus і Grafana)

> **Мова:** це українська копія. Основна версія англійською: [README.md](README.md).

Цей репозиторій містить конфігурації Terraform, Helm-чарти та вихідний код застосунку Django/Wagtail для розгортання й експлуатації повної cloud-native платформи на AWS (`eu-central-1`):

* **Базова інфраструктура AWS**: віддалений стан Terraform в S3 із нативним блокуванням S3 і блокуванням публічного доступу, VPC у кількох зонах доступності, приватний реєстр Amazon ECR, кластер Amazon EKS (`t3.small`: група вузлів `general` min 3 / max 9 і група `prod` із taint min 2 / max 4 лише для продакшн Django), а також перевикористовуваний модуль Amazon RDS / Aurora PostgreSQL, ізольований у приватних підмережах.

* **Додатки кластера та сховище**: контролер `ingress-nginx` у кількох AZ, `cert-manager` із продакшн `ClusterIssuer` Let's Encrypt і кластерний зашифрований `StorageClass` `ebs-gp3`.

* **GitOps і DevSecOps CI/CD-пайплайн**: декларативний CI-сервер Jenkins на винесених шаблонах Kubernetes Pod-агентів (`Django/jenkins-agent.yaml`) і модульних POSIX-скриптах (`scripts/ci/`) із бар'єрами безпеки Shift-Left (**Bandit** і **Semgrep** SAST, пошук секретів **Gitleaks**, сканування IaC **Trivy**), юніт-тестами Django/Wagtail на SQLite і безпарольними збірками **Kaniko** в ECR через IRSA, у парі з Argo CD та **Argo CD Image Updater** для автоматизованої безкомітної безперервної доставки GitOps. Див. [`docs/uk/CI_SECURITY_PIPELINE.md`](./docs/uk/CI_SECURITY_PIPELINE.md) і [`docs/uk/DEVELOPER_WORKFLOW.md`](./docs/uk/DEVELOPER_WORKFLOW.md).

* **Стек спостережуваності**: легкий модуль моніторингу Prometheus і **Grafana** (`prometheus-server`, `kube-state-metrics`, `prometheus-node-exporter` і Grafana по HTTPS на `https://grafana.dvankevich.pp.ua`, на постійних томах `ebs-gp3`), налаштований під ліміти ресурсів `t3.small`.

* **Робоче навантаження застосунку**: Helm-чарт Django/Wagtail (`charts/django-app`) на керованому AWS RDS PostgreSQL і медіа в S3 через IRSA. Продакшн (`wagtail-media-lesson5`) зберігає L4 `LoadBalancer`, HTTPS Ingress, HPA і `topologySpreadConstraints`. Пуші в `dev` і `staging` розгортають по одній репліці, без HPA, на власний хост, базу даних і бакет. Див. [`docs/uk/DEV_STAGING.md`](./docs/uk/DEV_STAGING.md).

## Структура проєкту

```
my-microservice-project/
├── .gitignore                        # Ігнорує стан/кеш Terraform, файли IDE та локальні файли secrets.yaml
├── .gitleaks.toml                    # Правила allowlist Gitleaks для прикладів шаблонів і непродакшн налаштувань dev
├── .trivyignore                      # Задокументовані винятки базової лінії Trivy IaC для архітектурних компромісів проєкту
├── README.md                         # Основна документація з інфраструктури, бази даних, CI/CD і моніторингу
├── backend.tf                        # Конфігурація віддаленого бекенда стану S3 (нативний lockfile S3)
├── main.tf                           # Кореневий модуль: з'єднання s3_backend, vpc, ecr, eks, cluster_addons, jenkins, argo_cd, monitoring, media_s3 і rds
├── variables.tf                      # Кореневі вхідні змінні (зокрема запасний db_password)
├── outputs.tf                        # Кореневі виходи (S3, VPC, ECR, EKS, Ingress ELB, Jenkins, Argo CD, Prometheus, Grafana, media S3 і RDS)
├── .terraform.lock.hcl               # Файл блокування залежностей провайдерів
├── Django/                           # Вихідний код застосунку Django / Wagtail і визначення CI-пайплайну
│   ├── .dockerignore
│   ├── .gitignore                    # Ігнорує кеш Python, віртуальні середовища, локальний SQLite і артефакти media
│   ├── Dockerfile                    # Багатоетапний продакшн-образ Docker (Python 3.13 + Gunicorn, користувач без root wagtail)
│   ├── docker-compose.yml            # Локальний стек розробки (PostgreSQL + Django + Nginx)
│   ├── entrypoint.sh                 # Виконує міграції бази Django і запускає Gunicorn
│   ├── Jenkinsfile                   # Декларативний CI-пайплайн: SAST, сканування секретів/IaC, юніт-тести, push Kaniko в ECR, сканування образу, DAST
│   ├── jenkins-agent.yaml            # Kubernetes Pod-агент (jnlp, sast, sec-scan, kaniko, dast) із podAntiAffinity
│   ├── pyproject.toml                # Конфігурація Bandit SAST і правила виключень
│   ├── manage.py
│   ├── requirements.txt
│   ├── home/
│   ├── mysite/
│   ├── nginx/
│   └── search/
├── scripts/                          # Скрипти експлуатації та автоматизації CI
│   ├── cicd.sh                       # Допоміжний скрипт start/stop/status для навантажень Jenkins і Argo CD
│   ├── dev-staging.sh                # Допоміжний скрипт розгортання й керування середовищами dev і staging
│   └── ci/                           # Модульні POSIX sh-скрипти, які виконують контейнери агента Jenkins
│       ├── sast.sh                   # Запускає SAST-сканування Bandit і Semgrep і генерує JSON-звіти
│       ├── sec-scan.sh               # Запускає виявлення секретів Gitleaks і перевірки Trivy IaC (Helm, Terraform, Dockerfile)
│       ├── unit-tests.sh             # Встановлює Django/requirements.txt і запускає manage.py test на SQLite
│       ├── build-push.sh             # Виконує збірку Kaniko і пушить незмінні/гілкові теги образу в Amazon ECR
│       ├── image-scan.sh             # Сканування Trivy запушеного образу ECR (лише повні скани)
│       ├── dast.sh                   # Чекає /readyz/, потім запускає базову лінію OWASP ZAP
│       └── generate-report.py        # Збирає зведений звіт безпеки, який архівує Jenkins
├── docs/                             # Архітектурні діаграми, посібники CI/CD та експлуатаційні довідники
│   ├── ARCHITECTURE.md               # Загальна діаграма архітектури AWS і Kubernetes
│   ├── uk/                           # Українські копії посібників із цього каталогу
│   ├── ARGOCD_IMAGE_UPDATER.md       # Посібник з усунення CI-комітів у main через Argo CD Image Updater
│   ├── CI_SECURITY_PIPELINE.md       # Детальний розбір DevSecOps CI/CD-пайплайну та бар'єрів безпеки
│   ├── DEVELOPER_WORKFLOW.md         # Посібник розробника: просування гілок (dev -> staging -> main) і локальні перевірки
│   ├── DEV_STAGING.md                # Середовища dev і staging: гілки, теги образів, неймспейси, бакети
│   ├── AUTOMATED_TESTING.md          # Документація автоматизованого набору інфраструктурних тестів
│   ├── GRAFANA.md                    # Посібник із налаштування Grafana, дашбордів і візуалізацій PromQL для EKS
│   ├── LOAD_TESTING.md               # Посібник із навантажувального тестування і сценаріїв перевірки масштабування HPA
│   ├── PROMETHEUS_PROMQL.md          # Практичний посібник з UI Prometheus, Target Health і запитів PromQL
│   └── dynamodb_terraform_state.md
├── tests/
│   └── run-tests.sh                  # Автоматизований скрипт тестів TLS, HA, rolling update і навантаження
├── modules/
│   ├── argo-cd/
│   │   ├── argo_cd.tf                # Helm-релізи Argo CD, Image Updater, оновлювача токена ECR через IRSA і чарту argo-apps
│   │   ├── image-updater-values.yaml # Конфігурація реєстру та ресурсів Argo CD Image Updater
│   │   ├── outputs.tf                # Виводить HTTPS URL Argo CD і команду початкового пароля admin
│   │   ├── values.yaml               # Конфігурація сервера Argo CD (Ingress TLS, server.insecure, ліміти ресурсів)
│   │   ├── variables.tf              # Ім'я релізу, неймспейс, версії чартів, змінні OIDC, ECR і hostname
│   │   ├── versions.tf               # Обмеження версій необхідних провайдерів Helm і Kubernetes
│   │   └── charts/
│   │       ├── Chart.yaml            # Метадані локального Helm-чарту для Argo CD Applications і ImageUpdaters
│   │       ├── values.yaml           # Декларативні визначення CR Application (django-app) і ImageUpdater
│   │       └── templates/
│   │           ├── application.yaml   # Шаблон CRD Argo CD Application
│   │           ├── image-updater.yaml # Шаблон CRD Argo CD ImageUpdater (v1alpha1)
│   │           └── repository.yaml    # Шаблон Secret Git-репозиторію Argo CD
│   ├── cluster-addons/
│   │   ├── main.tf                   # Multi-AZ ingress-nginx, metrics-server, StorageClass ebs-gp3, cert-manager і ClusterIssuer
│   │   ├── outputs.tf                # Експортує ingress_elb_hostname і cluster_issuer_name
│   │   ├── variables.tf              # Кількість реплік Ingress, email ACME і змінні ClusterIssuer
│   │   └── versions.tf               # Обмеження версій необхідних провайдерів Helm і Kubernetes
│   ├── ecr/
│   │   ├── ecr.tf
│   │   ├── outputs.tf
│   │   └── variables.tf
│   ├── eks/
│   │   ├── ebs-csi.tf                # Провайдер OIDC, IAM-роль і додаток драйвера AWS EBS CSI
│   │   ├── eks.tf                    # Кластер EKS, IAM-роль кластера і конфігурація доступу
│   │   ├── node.tf                   # Керовані групи вузлів (general, prod) і IAM-роль вузлів
│   │   ├── outputs.tf                # Експортує endpoint кластера, ім'я, ARN ролі вузлів і виходи провайдера OIDC
│   │   ├── subnet_tags.tf            # Забуває старі aws_ec2_tag; теги підмереж живуть у модулі vpc
│   │   └── variables.tf
│   ├── jenkins/
│   │   ├── jenkins.tf                # IAM-роль (IRSA), Kubernetes Namespace/SA і Helm-реліз Jenkins
│   │   ├── outputs.tf                # Виводить ім'я релізу, неймспейс і HTTPS URL
│   │   ├── values.yaml               # Контролер Jenkins, плагіни (зокрема ansicolor), Ingress, persistence і seed-job JCasC
│   │   ├── secrets.yaml.example      # Шаблон пароля адміністратора Jenkins і GitHub PAT (комітиться в Git)
│   │   ├── secrets.yaml              # Локальні чутливі облікові дані JCasC і пароль адміністратора (у gitignore)
│   │   ├── variables.tf              # Вхідні змінні модуля (зокрема OIDC і динамічний URL репозиторію ECR)
│   │   └── versions.tf               # Обмеження версій необхідних провайдерів Helm і Kubernetes
│   ├── monitoring/
│   │   ├── grafana-values.yaml       # Persistence Grafana, Ingress TLS, ліміти ресурсів і конфігурація джерела даних Prometheus
│   │   ├── monitoring.tf             # Неймспейс Kubernetes, Helm-релізи Prometheus, Grafana і monitoring-extras
│   │   ├── outputs.tf                # Виводить неймспейс, URL сервісу Prometheus, URL Grafana і команди пароля
│   │   ├── values.yaml               # Тюнінг ресурсів prometheus-server, node-exporter і kube-state-metrics
│   │   ├── variables.tf              # Ім'я релізу, неймспейс, клас/розмір сховища, retention і змінні Grafana
│   │   ├── versions.tf               # Обмеження версій необхідних провайдерів Helm і Kubernetes
│   │   └── charts/
│   │       ├── Chart.yaml            # Метадані локального Helm-чарту для власних цілей збору метрик
│   │       ├── values.yaml           # Визначення власних зовнішніх/сервісних цілей scrape
│   │       └── templates/
│   │           └── custom-targets.yaml # Шаблон Service і Endpoints для власних цілей Prometheus
│   ├── rds/
│   │   ├── aurora.tf                 # Кластер Amazon Aurora, інстанси writer/reader і група параметрів кластера
│   │   ├── outputs.tf                # Уніфіковані ендпоінти writer/reader, порт, ім'я БД, ID SG і виходи групи підмереж
│   │   ├── rds.tf                    # Стандартні aws_db_instance і aws_db_parameter_group
│   │   ├── shared.tf                 # Спільні aws_db_subnet_group і aws_security_group
│   │   ├── variables.tf              # Вхідні змінні для RDS, Aurora, мережі та параметрів рушія БД
│   │   └── versions.tf               # Обмеження версій необхідних Terraform і провайдера AWS
│   ├── s3-backend/
│   │   ├── outputs.tf                # Виводить ім'я бакета S3
│   │   ├── s3.tf                     # Бакет стану S3, версіонування, контроль власності та блок публічного доступу
│   │   └── variables.tf              # Змінна імені бакета
│   ├── media-s3/
│   │   ├── s3.tf                     # Бакет медіа: приватний запис, публічне читання, шифрування, версіонування, CORS
│   │   ├── iam.tf                    # IRSA-роль для ServiceAccount Wagtail
│   │   ├── outputs.tf                # Ім'я бакета, домен і ARN ролі
│   │   ├── variables.tf              # Входи бакета, OIDC, неймспейсу та CORS
│   │   └── versions.tf               # Обмеження версій необхідних Terraform і провайдера AWS
│   └── vpc/
│       ├── outputs.tf
│       ├── routes.tf
│       ├── variables.tf
│       └── vpc.tf
└── charts/
    └── django-app/
        ├── Chart.yaml
        ├── values.yaml               # Продакшн-конфігурація застосунку (DEBUG=False, порожній POSTGRES_HOST, Service, Ingress, HPA)
        ├── values-dev.yaml           # Перевизначення середовища dev (DEBUG=True, ClusterIP, 1 репліка, БД wagtail_dev)
        ├── values-staging.yaml       # Перевизначення середовища staging (DEBUG=False, ClusterIP, 1 репліка, БД wagtail_staging)
        ├── secrets.yaml.example      # Шаблон чутливих облікових даних (комітиться в Git)
        └── templates/
            ├── serviceaccount.yaml  # ServiceAccount django з анотацією IRSA-ролі для медіа
            ├── configmap.yaml        # Нечутливі змінні середовища (зокрема POSTGRES_HOST, CSRF_TRUSTED_ORIGINS і бакет медіа)
            ├── secret.yaml           # Умовний Kubernetes Secret (керується прапорцем createSecrets)
            ├── deployment.yaml       # Deployment Django/Wagtail з initContainer готовності PostgreSQL і topologySpreadConstraints
            ├── postgres.yaml         # Необов'язкові in-cluster PostgreSQL 16 Deployment і ClusterIP Service (postgres.enabled)
            ├── pvc.yaml              # PersistentVolumeClaim (5Gi) для необов'язкових даних in-cluster PostgreSQL
            ├── service.yaml          # Налаштовуваний Service (за замовчуванням LoadBalancer, можна перемкнути на ClusterIP)
            ├── ingress.yaml          # Ресурс NGINX Ingress з анотаціями TLS cert-manager
            └── hpa.yaml              # HorizontalPodAutoscaler (2–6 реплік при використанні CPU >70%)

```

Повний візуальний огляд топології мережі, ресурсів AWS і робочих навантажень Kubernetes див. у [`docs/uk/ARCHITECTURE.md`](./docs/uk/ARCHITECTURE.md). Англійські посібники лежать у [`docs/`](./docs/), а цей файл — український README.

## Огляд модулів

### `s3-backend` (`./modules/s3-backend`)

Створює віддалене сховище стану в AWS із нативним блокуванням бекенда S3:

* **Бакет S3 (`s3.tf`)**: створює бакет стану (`tfstate-bucket-lesson5`), вмикає **версіонування**, щоб зберігати історію стану, примусово задає власність об'єктів `BucketOwnerEnforced` і налаштовує `aws_s3_bucket_public_access_block` (`block_public_acls`, `block_public_policy`, `ignore_public_acls`, `restrict_public_buckets` — усі встановлені в `true`), щоб унеможливити будь-яке публічне розкриття файлів стану.

* **Блокування стану**: блокування виконує сам бекенд S3 через `use_lockfile = true` у `backend.tf`. Окрема таблиця DynamoDB не потрібна і не створюється.

### `media-s3` (`./modules/media-s3`)

Зберігає зображення та документи Wagtail. У кожного середовища свій бакет і роль IRSA:

* **Продакшн (`module.media_s3`)**: бакет `wagtail-media-lesson5`, роль `eks-cluster-demo-django-media`, якій довіряє `system:serviceaccount:wagtail:django`.

* **Dev (`module.media_s3_dev`)**: бакет `wagtail-media-lesson5-dev`, роль `eks-cluster-demo-django-media-dev`, якій довіряє `system:serviceaccount:wagtail-dev:django`.

* **Staging (`module.media_s3_staging`)**: бакет `wagtail-media-lesson5-staging`, роль `eks-cluster-demo-django-media-staging`, якій довіряє `system:serviceaccount:wagtail-staging:django`.

Кожен бакет має версіонування, шифрування AES-256, власність `BucketOwnerEnforced` і публічну політику `s3:GetObject`. Лістинг лишається приватним. CORS кожного бакета дозволяє HTTPS-origin цього середовища (і localhost на prod і dev), щоб редактор focal-point міг читати зображення. Роль може писати лише у свій бакет. Поди не отримують статичних ключів доступу.

`name_suffix` для продакшну порожній, тож Terraform зберігає наявне ім'я ролі. Helm `media.bucket` і `serviceAccount.annotations` мають збігатися з модулем цього середовища. `terraform output media_s3_role_arn` друкує ARN продакшн-ролі. ARN dev і staging — це `media_s3_dev_role_arn` і `media_s3_staging_role_arn`.

### `vpc` (`./modules/vpc`)

Створює базову мережу в `eu-central-1` (за замовчуванням `10.0.0.0/16` у `main.tf`) у трьох зонах доступності (`eu-central-1a`, `eu-central-1b`, `eu-central-1c`):

* **VPC, підмережі та NAT Gateway (`vpc.tf`)**: створює VPC з увімкненими DNS support і DNS hostnames, три публічні підмережі (`10.0.1.0/24`, `10.0.2.0/24`, `10.0.3.0/24`) з `map_public_ip_on_launch = true`, три приватні підмережі (`10.0.4.0/24`, `10.0.5.0/24`, `10.0.6.0/24`), Internet Gateway (`igw`) і один спільний NAT Gateway (`nat`) з Elastic IP (`aws_eip.nat`) у першій публічній підмережі (`public[0]`), щоб тримати вартість середовища низькою.

* **Маршрутизація (`routes.tf`)**: створює публічну таблицю маршрутів із маршрутом `0.0.0.0/0` на Internet Gateway, прив'язану до всіх публічних підмереж, і спільну приватну таблицю маршрутів із маршрутом `0.0.0.0/0` на NAT Gateway, прив'язану до всіх приватних підмереж.

### `ecr` (`./modules/ecr`)

Створює приватний репозиторій Amazon ECR для образів контейнерів:

* **Репозиторій (`ecr.tf`)**: створює `aws_ecr_repository` (ім'я за замовчуванням `lesson-5-ecr`) з тегами образів `MUTABLE`, `force_delete = true` (дозволяє видалення, навіть коли образи присутні) і ввімкненим `scan_on_push = true` для сканування вразливостей.

* **Політика репозиторію (`ecr.tf`)**: прикріплює `aws_ecr_repository_policy`, обмежену поточним обліковим записом AWS (`data.aws_caller_identity.current`), щоб дозволити операції push і pull образів для принципалів і навантажень облікового запису.

### `eks` (`./modules/eks`)

Створює керований кластер Amazon EKS в `eu-central-1`. ENI control plane і обидві групи вузлів стоять у приватних підмережах модуля `vpc` і виходять в інтернет через спільний NAT Gateway. Публічні підмережі лишаються для цього NAT Gateway і для internet-facing балансувальників.

* **Кластер і IAM-роль (`eks.tf`)**: створює IAM-роль для control plane EKS із прикріпленою `AmazonEKSClusterPolicy`, потім створює ресурс `aws_eks_cluster` (`eks-cluster-demo`). ENI control plane створюються лише в приватних підмережах. Кластер налаштований і на публічний, і на приватний доступ до API endpoint і використовує `authentication_mode = "API"` разом із `bootstrap_cluster_creator_admin_permissions = true`.

* **Керовані групи вузлів (`node.tf`)**: дві групи `t3.small` спільно використовують IAM-роль вузлів і приватні підмережі. `general` (`main.tf`: `desired_size = 4`, `min_size = 3`, `max_size = 9`, мітка `role=general`, без taint) запускає системні додатки, Ingress, cert-manager, Jenkins, Argo CD, моніторинг і застосунки dev/staging. `prod` (`desired_size = 2`, `min_size = 2`, `max_size = 4`, мітка `role=production`, taint `dedicated=production:NoSchedule`) запускає лише продакшн-поди Django. DaemonSet, які толерують будь-який taint (`kube-proxy`, `aws-node`, `ebs-csi-node`, `prometheus-node-exporter`), усе одно працюють на вузлах `prod`; без них у вузла немає мережі.

  * **Щільність подів:** плагін VPC CNI обмежує кожен `t3.small` (2 GiB RAM) **11 подами**. Запити продакшну — 100m CPU / 200Mi, тож два або три поди Django вміщаються на один вузол `prod` поруч із цими DaemonSet. `max_size = 4` залишає запас під стелю HPA в 6 реплік плюс surge rolling update.

  * **Правило життєвого циклу автоскейлера:** обидві групи задають `lifecycle { ignore_changes = [scaling_config[0].desired_size] }`, щоб Terraform не змагався з Cluster Autoscaler. Пізніше `desired_size` змінюють через `aws eks update-nodegroup-config`. Керована група позначена тегом `k8s.io/cluster-autoscaler/eks-cluster-demo=owned`, тож наявна IAM-політика автоскейлера покриває `prod` без нової ролі. `balance-similar-node-groups` не змішує групи: їхні мітки та taint різні.

* **Теги підмереж (`modules/vpc/vpc.tf`)**: публічні підмережі мають `kubernetes.io/role/elb=1` і `kubernetes.io/cluster/eks-cluster-demo=shared`. Приватні мають `kubernetes.io/role/internal-elb=1` і той самий тег кластера. `ingress-nginx` і продакшн `LoadBalancer` Django лишаються в публічних підмережах. Ці теги належать `aws_subnet`, а не окремому `aws_ec2_tag`.

* **Драйвер EBS CSI та IRSA (`ebs-csi.tf` і `outputs.tf`)**: створює IAM OIDC identity provider для кластера, окрему IAM-роль із `AmazonEBSCSIDriverPolicy`, прив'язану до `kube-system:ebs-csi-controller-sa`, встановлює додаток EKS `aws-ebs-csi-driver` і експортує `oidc_provider_arn` та `oidc_provider_url` для подальших ролей IRSA.

* **Дозволи IAM:** до IAM-ролі вузлів прикріплено `AmazonEKSWorkerNodePolicy`, `AmazonEKS_CNI_Policy` і `AmazonEC2ContainerRegistryReadOnly`.

### `cluster-addons` (`./modules/cluster-addons`)

Створює загальнокластерні ingress, метрики для HPA, клас сховища та керування TLS-сертифікатами через провайдери Terraform `helm` і `kubernetes`:

* **Multi-AZ `ingress-nginx` (`main.tf`)**: встановлює `ingress-nginx` з `replicaCount = 2` і `topologySpreadConstraints` за ключем `topology.kubernetes.io/zone` (`maxSkew = 1`, `whenUnsatisfiable = "ScheduleAnyway"`), зі спільним AWS LoadBalancer без точок відмови в одній AZ.

* **`metrics-server` (`main.tf`)**: встановлює чарт `3.14.0` у `kube-system` з `--kubelet-insecure-tls`. Сертифікат kubelet в EKS не збігається з адресою вузла, і без цього аргументу сервер не збирає CPU та пам'ять. `HorizontalPodAutoscaler` бере метрики звідси.

* **Кластерний StorageClass (`main.tf`)**: створює `kubernetes_storage_class_v1.ebs_gp3` (`ebs.csi.aws.com`, `volume_binding_mode = "WaitForFirstConsumer"`, `allow_volume_expansion = true`, зашифровані томи `gp3`) на рівні кластера, щоб постійні томи для Jenkins, Prometheus і Grafana лишалися відокремленими від Helm-чартів застосунку.

* **`cert-manager` і `ClusterIssuer` (`main.tf`)**: встановлює `cert-manager` (`crds.enabled = true`) і створює продакшн `ClusterIssuer` Let's Encrypt (`letsencrypt-prod`) з валідацією виклику HTTP-01 через клас ingress `nginx`.

* **Вихід hostname ELB (`outputs.tf`)**: експортує `ingress_elb_hostname`. Публічні імена збираються з `var.domain` (default `dvankevich.pp.ua`) і `var.host_prefixes`, а `terraform output app_hosts` виводить їх списком. Запис `CNAME` для кожного імені, крім `prometheus` (його Ingress вимкнений), вказує на цей hostname ELB. `terraform output -raw acme_email` — адреса Let's Encrypt (`admin@<domain>`).

### `jenkins` (`./modules/jenkins`)

Розгортає Jenkins у неймспейсі `jenkins` через провайдери Terraform `helm` і `kubernetes`, автентифіковані короткоживучими IAM-токенами EKS (`data.aws_eks_cluster_auth`):

* **IRSA для збірок Kaniko в ECR (`jenkins.tf`)**: створює IAM-роль (`eks-cluster-demo-jenkins-kaniko-role`) з дозволами push/pull ECR і прив'язує її до Kubernetes `ServiceAccount` `jenkins-sa` (`eks.amazonaws.com/role-arn`). Ефемерні поди збірки Kaniko автоматично приймають цю роль без статичних ключів AWS і без привілейованих демонів Docker-in-Docker.

* **Helm-реліз і Ingress (`jenkins.tf` і `values.yaml`)**: встановлює офіційний чарт `jenkinsci/jenkins` (з увімкненим плагіном `ansicolor` для чистого відображення ANSI-логів) як сервіс `ClusterIP` і відкриває його по HTTPS (`https://jenkins.dvankevich.pp.ua`) через `ingress-nginx` і `cert-manager` (`letsencrypt-prod`).

* **Постійне сховище**: виділяє окремий том AWS EBS `10Gi` через `StorageClass` `ebs-gp3` (`persistence.storageClass = "ebs-gp3"`), щоб зберігати `/var/jenkins_home` між перезапусками пода.

* **Декларативний JCasC і seed job (`values.yaml` і `secrets.yaml`)**:

  * Динамічно підставляє `module.ecr.repository_url` через `templatefile` як глобальну змінну середовища Jenkins (`ECR_REPO_URL`). Той самий блок задає `APP_DOMAIN` з `var.domain`. Стадія DAST у `Django/Jenkinsfile` збирає з неї `https://django-app-dev.$APP_DOMAIN` і `https://django-app-staging.$APP_DOMAIN`.

  * Завантажує пароль адміністратора Jenkins і Fine-grained Personal Access Token GitHub (`github-token`) із файлу `modules/jenkins/secrets.yaml`, який у gitignore.

  * Автоматично налаштовує `seed-job` плагіном `job-dsl`, щоб згенерувати три пайплайни з `triggers { githubPush() }` на `https://github.com/dvankevich/my-microservice-project.git` (`Django/Jenkinsfile`): `django-wagtail-ci` (`main`, теги `:<build>` і `:latest`), `django-wagtail-ci-dev` (`dev`, тег `:dev-<build>`) і `django-wagtail-ci-staging` (`staging`, тег `:staging-<build>`).

  * Використовує винесений шаблон Pod (`Django/jenkins-agent.yaml`) і модульні POSIX shell-скрипти (`scripts/ci/sast.sh`, `scripts/ci/sec-scan.sh`, `scripts/ci/build-push.sh`), щоб виконувати SAST, сканування секретів/IaC і збірки образів Kaniko.

### `argo-cd` (`./modules/argo-cd`)

Розгортає Argo CD і **Argo CD Image Updater** у неймспейсі `argocd` як рушій GitOps безперервної доставки:

* **Основний реліз Argo CD (`argo_cd.tf` і `values.yaml`)**: встановлює офіційний Helm-чарт `argoproj/argo-cd` як сервіс `ClusterIP` за `ingress-nginx` і `cert-manager` (`https://argocd.dvankevich.pp.ua`). Задає `configs.params.server.insecure: true`, щоб TLS чисто завершувався на `ingress-nginx`, і вимикає необов'язкові компоненти (`dex`, `notifications`, `applicationSet`), щоб зберегти слоти подів на вузлах `t3.small`.

* **Автентифікація ECR через IRSA та оновлення токена (`argo_cd.tf`)**: створює IAM-роль (`eks-cluster-demo-argocd-ecr-role`), прив'язану до `ServiceAccount` `ecr-token-refresher`, з дозволами авторизації та читання ECR (`ecr:GetAuthorizationToken`, `ecr:ListImages`, `ecr:DescribeImages` тощо). Початковий `Job` (`ecr-token-init`) і періодичний `CronJob` (`ecr-token-refresh`, кожні 6 годин через `public.ecr.aws/aws-cli/aws-cli` + `alpine/kubectl`) підтримують чинність секрету Docker-реєстру `ecr-credentials`.

* **Argo CD Image Updater (`argo_cd.tf` і `image-updater-values.yaml`)**: встановлює `argocd-image-updater` (`v1.5.0+`), що опитує Amazon ECR кожні `1m` і не робить автоматичних комітів у `main`.

* **Чарт декларативних Applications і ImageUpdaters (`argo_cd.tf` і `charts/`)**: розгортає локальний Helm-реліз `argo-apps`, який створює:

  * Три ресурси `Application`, що стежать за `charts/django-app` на `main`, з автоматичними `prune: true`, `selfHeal: true` і `createSecrets=false`. Кожен Application задає `env.POSTGRES_HOST` з `module.rds.db_endpoint` (`terraform output rds_endpoint`) і задає `ingress.host`, `env.ALLOWED_HOSTS` та `env.CSRF_TRUSTED_ORIGINS` з `terraform output app_hosts`. Ці поля в `charts/django-app` лишаються порожніми. `django-app` розгортає `values.yaml` у `wagtail` (2 репліки, HPA, LoadBalancer). `django-app-dev` і `django-app-staging` додають `values-dev.yaml` / `values-staging.yaml` і розгортають одну репліку без HPA, як `ClusterIP`, у `wagtail-dev` і `wagtail-staging`.

  * Три ресурси `ImageUpdater` (`argocd-image-updater.argoproj.io/v1alpha1`) з `newest-build` і `writeBackConfig.method: argocd`. `django-app-updater` приймає лише числові теги (`regexp:^[0-9]+$`). `django-app-dev-updater` приймає `regexp:^dev-[0-9]+$`. `django-app-staging-updater` приймає `regexp:^staging-[0-9]+$`. Кожен `namePattern` — точне ім'я застосунку, тож тег dev не може зрушити продакшн.

### `monitoring` (`./modules/monitoring`)

Розгортає спостережуваність Prometheus і **Grafana** у неймспейсі `monitoring` через Terraform і Helm:

* **Стек Prometheus (`monitoring.tf` і `values.yaml`)**: встановлює `prometheus-community/prometheus` з `prometheus-server` (`ClusterIP`, retention `3d`, PersistentVolumeClaim `5Gi` `ebs-gp3`), `kube-state-metrics` і `prometheus-node-exporter` (DaemonSet на групах вузлів `general` і `prod`). `alertmanager` і `prometheus-pushgateway` за замовчуванням вимкнені, щоб вкластися в щільність подів і бюджет пам'яті `t3.small`.

* **Візуалізація Grafana (`monitoring.tf` і `grafana-values.yaml`)**: встановлює `grafana/grafana` (`requests: 50m CPU / 128Mi RAM`, `limits: 250m CPU / 256Mi RAM`) на PersistentVolumeClaim `2Gi` `ebs-gp3` (`grafana.db`), відкриту по HTTPS (`https://grafana.dvankevich.pp.ua`) через `ingress-nginx` і `cert-manager` (`letsencrypt-prod`), зі згенерованим паролем адміністратора в `grafana-admin-secret` і попередньо налаштованим джерелом даних за замовчуванням `Prometheus (main)`.

* **Чарт власних цілей scrape (`monitoring.tf` і `charts/`)**: розгортає локальний Helm-реліз `monitoring-extras`, здатний реєструвати зовнішні або власні ендпоінти через headless `Service` і маніфести `Endpoints` з анотаціями `prometheus.io/scrape: "true"`.

* **Виходи (`outputs.tf`)**: експортує `prometheus_service_url`, `prometheus_port_forward_command`, `grafana_url` і `grafana_admin_password_command`.

### `rds` (`./modules/rds`)

Створює перевикористовуваний шар керованої реляційної бази даних в AWS, здатний розгорнути або один **інстанс Amazon RDS**, або кластерне розгортання **Amazon Aurora**, що керується прапорцем `use_aurora`:

* **Дворежимна архітектура (`rds.tf` і `aurora.tf`)**:

  * `use_aurora = false`: створює окремий `aws_db_instance` у парі з виділеною `aws_db_parameter_group`.

  * `use_aurora = true`: створює `aws_rds_cluster`, первинний інстанс `writer` (`aws_rds_cluster_instance`), необов'язкові репліки `read-only` (`aurora_replica_count`) і `aws_rds_cluster_parameter_group`.

* **Спільна мережа та ізоляція безпеки (`shared.tf`)**: автоматично створює `aws_db_subnet_group` (вибирає приватні підмережі, коли `publicly_accessible = false`, або публічні підмережі, коли `true`) і `aws_security_group`, що обмежує вхід на порт бази до `allowed_cidr_blocks` (за замовчуванням CIDR VPC `10.0.0.0/16`). `egress = []` знімає типовий allow-all egress. Група stateful, тож відповіді на дозволені вхідні з'єднання проходять, а інстанс сам нікуди не підключається.

* **Динамічне налаштування рушія**: застосовує власні параметри бази (`max_connections`, `log_statement`, `work_mem` тощо) через блок `dynamic "parameter"` і експортує уніфіковані виходи `db_endpoint`, `db_reader_endpoint` і `db_port` незалежно від режиму рушія під ним.

## Використання

Запускайте команди Terraform з кореня репозиторію з дійсними обліковими даними AWS, налаштованими для `eu-central-1`:

```
cd my-microservice-project

```

### Ініціалізація

Завантажте провайдери, ініціалізуйте модулі та налаштуйте віддалений бекенд стану:

```
terraform init

```

### План

Переконайтеся, що `modules/jenkins/secrets.yaml` і `charts/django-app/secrets.yaml` створені з шаблонів `.example`, потім перегляньте план виконання:

```
terraform plan

```

### Застосування

Створіть або оновіть інфраструктуру в AWS:

```
terraform apply

```

*(Примітка: під час розгортання абсолютно нового кластера з нуля `kubernetes_manifest` у `module.cluster_addons` вимагає, щоб CRD `cert-manager.io/v1` існував до планування. Спочатку розгорніть базові ресурси AWS і `cert-manager` через `terraform apply -target=module.vpc -target=module.ecr -target=module.eks -target=module.rds -target=module.cluster_addons.helm_release.cert_manager`, підготуйте `modules/jenkins/secrets.yaml`, а потім виконайте `terraform apply`, щоб завершити розгортання `module.cluster_addons`, `module.jenkins`, `module.argo_cd` і `module.monitoring`.)*

## Збірка та push образу Docker Django в ECR (ручний bootstrap)

Перед збіркою початкового образу переконайтеся, що `Django/mysite/settings/docker.py` налаштовує заголовки HTTPS-проксі та читає `CSRF_TRUSTED_ORIGINS` із середовища, щоб Django 6.1 дозволяв запити `POST` (такі як `/admin/login/`) за `ingress-nginx`:

```
csrf_origins = os.environ.get("CSRF_TRUSTED_ORIGINS", "")
CSRF_TRUSTED_ORIGINS = [
    origin.strip() for origin in csrf_origins.split(",") if origin.strip()
]
SECURE_PROXY_SSL_HEADER = ("HTTP_X_FORWARDED_PROTO", "https")

```

### 1. Експорт змінних репозиторію ECR

Отримайте URI репозиторію з виходів Terraform (з `-raw`, щоб прибрати лапки) і витягніть URL реєстру та ім'я репозиторію:

```
export AWS_REGION="eu-central-1"
export ECR_REPO_URL=$(terraform output -raw repository_url)
export ECR_REGISTRY="${ECR_REPO_URL%/*}"
export ECR_REPO_NAME="${ECR_REPO_URL#*/}"

```

### 2. Автентифікація Docker в Amazon ECR

Увійдіть у свій приватний реєстр ECR:

```
aws ecr get-login-password --region "$AWS_REGION" | docker login --username AWS --password-stdin "$ECR_REGISTRY"

```

### 3. Збірка та push образу Docker

Перейдіть у `Django/`, зберіть образ для `linux/amd64` і запуште його в ECR:

```
cd Django
docker build --platform linux/amd64 -t "$ECR_REPO_URL:latest" .
docker push "$ECR_REPO_URL:latest"
aws ecr list-images --repository-name "$ECR_REPO_NAME" --region "$AWS_REGION"
cd ..

```

*(Щойно Jenkins і Argo CD розгорнуті, подальші збірки образів і push в ECR автоматизуються пайплайном Kaniko `django-wagtail-ci` після проходження всіх перевірок безпеки SAST, секретів і IaC, а нові теги образів автоматично розгортає Argo CD Image Updater.)*

## Розгортання Ingress, TLS (`cert-manager`) і застосунку Django в EKS

Helm-чарт `charts/django-app` відокремлює нечутливу конфігурацію (`ConfigMap` через `values.yaml`) від чутливих облікових даних (`Kubernetes Secret` через `secrets.yaml`), підключається до зовнішнього інстанса AWS RDS PostgreSQL (або до необов'язкового in-cluster пода PostgreSQL, коли `postgres.enabled: true`) і підтримує як прямий доступ L4 `LoadBalancer`, так і термінацію HTTPS L7 через `ingress-nginx` і Let's Encrypt.

### 1. Налаштування `kubectl` для EKS

Оновіть локальний kubeconfig для підключення до кластера `eks-cluster-demo` і перевірте, що всі вузли в стані `Ready`:

```
aws eks update-kubeconfig --region "$AWS_REGION" --name eks-cluster-demo
kubectl get nodes -L topology.kubernetes.io/zone

```

### 2. Перевірка `cluster-addons` і налаштування DNS

Перевірте, що поди Multi-AZ `ingress-nginx-controller` працюють у різних зонах доступності, існує `StorageClass` `ebs-gp3` і `ClusterIssuer` `letsencrypt-prod` у стані `Ready`:

```
kubectl get pods -n ingress-nginx -o wide
kubectl get sc ebs-gp3
kubectl get clusterissuer

```

Отримайте DNS hostname AWS LoadBalancer `ingress-nginx` з виходів Terraform:

```
terraform output -raw ingress_elb_hostname

```

Публічні імена — це `terraform output app_hosts`, зібрані з `var.domain` і `var.host_prefixes`. Створіть `CNAME` для кожного імені, крім `prometheus`, на `ingress_elb_hostname`. Кроки нижче використовують default `django-app.dvankevich.pp.ua`.

Налаштуйте DNS для домену застосунку (`django-app.dvankevich.pp.ua`):

* **Рекомендовано (запис `CNAME`):** направте `django-app` на `ingress_elb_hostname` (`<id>.eu-central-1.elb.amazonaws.com`).

* **Альтернатива (запис `A`):** визначте поточні IPv4-адреси ELB командою `dig +short <ingress_elb_hostname>` і додайте їх як записи `A`.

Перевірте поширення DNS перед випуском сертифікатів:

```
dig +short django-app.dvankevich.pp.ua

```

### 3. Підготовка локального файлу секретів

Скопіюйте приклад шаблону секретів і заповніть справжні `SECRET_KEY` і `POSTGRES_PASSWORD` (переконайтеся, що `POSTGRES_PASSWORD` — це 8–128 друкованих символів ASCII без `/`, `@`, `"` і пробілів, щоб він був чинним і для AWS RDS, і для Django). Усі файли `**/secrets.yaml` виключені через `.gitignore`, тож облікові дані ніколи не комітяться в систему контролю версій:

```
cp charts/django-app/secrets.yaml.example charts/django-app/secrets.yaml
# Edit charts/django-app/secrets.yaml with your actual credentials

```

### 4. Перевірка та встановлення Helm-чарту (`LoadBalancer` + `Ingress`)

У `charts/django-app/values.yaml` параметр `service.type` за замовчуванням дорівнює `LoadBalancer`, щоб відкрити прямий L4 AWS ELB на порту `80 -> 8000`, тоді як `ingress.enabled: true` одночасно маршрутизує HTTPS-трафік (`https://django-app.dvankevich.pp.ua`) через контролер Multi-AZ `ingress-nginx` і `cert-manager`:

```
service:
  type: LoadBalancer # Switch: "LoadBalancer" (default) or "ClusterIP" (Ingress-only mode)
  port: 80
  targetPort: 8000

```

Перевірте чарт лінтером і розгорніть реліз у неймспейсі `wagtail`, передавши і `values.yaml`, і локальний `secrets.yaml`:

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

`env.POSTGRES_HOST`, `ingress.host`, `ALLOWED_HOSTS` і `CSRF_TRUSTED_ORIGINS` у git порожні. Без цих прапорів поди не мають хоста бази і публічного імені. Argo CD підставляє їх з `terraform output rds_endpoint` і `terraform output app_hosts`, тож синхронізація GitOps ці прапори не потребує. Префікс `django-app` — це `host_prefixes.django`.

*(Щоб розгорнути без створення окремого ELB застосунку і спрямувати трафік лише через `ingress-nginx`, перевизначте перемикач через `--set service.type=ClusterIP`. Якщо вручну оновлюєте наявне розгортання після push нового образу з тегом `:latest`, виконайте `kubectl rollout restart deployment/django-app-django -n wagtail`.)*

### 5. Перевірка розгортання, LoadBalancer і TLS-сертифіката

Перевірте, що всі поди в стані `Running`, `django-app-django` має LoadBalancer з `EXTERNAL-IP`, а TLS `Certificate` досягає `READY: True` (виклик HTTP-01 Let's Encrypt займає \~1–2 хвилини):

```
kubectl get pods,svc,ingress,certificate,hpa,secret -n wagtail

```

Перевірте і доступ L7 HTTPS (через `ingress-nginx`), і прямий доступ L4 HTTP (через сервіс `LoadBalancer`):

```
curl -I https://django-app.dvankevich.pp.ua
curl -I http://$(kubectl get svc django-app-django -n wagtail -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')

```

### 6. Створення суперкористувача Django/Wagtail

Коли поди `django` досягають стану `1/1 Running` (міграції бази в `entrypoint.sh` завершені), створіть адміністративного користувача неінтерактивно через змінні середовища:

```
kubectl exec deployment/django-app-django -n wagtail -- \
  env DJANGO_SUPERUSER_USERNAME=admin \
      DJANGO_SUPERUSER_EMAIL=admin@example.com \
      DJANGO_SUPERUSER_PASSWORD=your_password \
  python manage.py createsuperuser --noinput

```

*(Або виконайте `kubectl exec -it deployment/django-app-django -n wagtail -- python manage.py createsuperuser` для інтерактивних запитів.)*

Після цього увійдіть в адміністративний інтерфейс Wagtail за адресою `https://django-app.dvankevich.pp.ua/admin/`.

> **Примітка:** оскільки дані застосунку зберігаються в керованій базі Amazon RDS PostgreSQL (`wagtail-db`), таблиці та облікові записи користувачів існують незалежно від життєвого циклу подів EKS.

## Конфігурація Horizontal Pod Autoscaler (HPA)

`module.cluster_addons` ставить чарт `metrics-server` `3.14.0` у `kube-system` з `--kubelet-insecure-tls`. Без цих метрик `HorizontalPodAutoscaler` повідомляє `cpu: <unknown>/70%` і не може масштабувати навантаження.

Якщо реліз уже поставлено вручну, один раз імпортуйте його перед apply. Звичайний apply впаде, бо ім'я Helm уже зайняте:

```
terraform import 'module.cluster_addons.helm_release.metrics_server' kube-system/metrics-server
```

### 1. Перевірка метрик

Метрики з'являються приблизно за 30–60 секунд після того, як под стане Ready:

```
kubectl top nodes
kubectl top pods -n wagtail

```

### 2. Налаштування параметрів HPA у `values.yaml`

Helm-чарт (`templates/hpa.yaml` з `autoscaling/v2`) масштабує `django-app-django` за використанням CPU відносно запиту пода `100m` CPU:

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

Застосуйте конфігурацію і перевірте, що HPA читає живе використання CPU (`cpu: 1%/70%`) і тримає від `2` до `6` реплік:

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

> **Навантажувальне тестування:** інструкції та автоматизовані скрипти перевірки TLS, високої доступності, rolling update без простою та масштабування HPA див. у [`docs/uk/LOAD_TESTING.md`](./docs/uk/LOAD_TESTING.md) і [`docs/uk/AUTOMATED_TESTING.md`](./docs/uk/AUTOMATED_TESTING.md).

## Розподіл подів і висока доступність (`topologySpreadConstraints`)

За замовчуванням планувальник Kubernetes розміщує нові поди лише за доступними ресурсами вузла. Під час перестворення подів (self-healing) або подій масштабування HPA кілька реплік Django можуть опинитися на одному робочому вузлі, що знижує відмовостійкість, якщо цей вузол або зона доступності відмовить.

Щоб не допустити концентрації на одному вузлі, і шар Ingress (`modules/cluster-addons/main.tf`, що розносить `ingress-nginx-controller` за `topology.kubernetes.io/zone`), і шар застосунку (`charts/django-app/templates/deployment.yaml`) задають `topologySpreadConstraints`:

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

* **`maxSkew: 1`:** обмежує різницю в кількості подів Django між будь-якими двома робочими вузлами і між будь-якими двома зонами доступності щонайбільше значенням `1`.

* **`topologyKey: kubernetes.io/hostname`:** розносить поди по різних робочих вузлах EKS. Одна група вузлів на трьох підмережах не гарантує вузол у кожній AZ, тож ключ зони — окрема м'яка перевага.

* **`whenUnsatisfiable: ScheduleAnyway`:** застосовує м'яке обмеження планування, щоб поди рівномірно розподілялися за нормальної роботи і self-healing, але репліки все одно могли запускатися на вцілілому вузлі, якщо інший вузол став недоступним.

Продакшн (`values.yaml`) також задає `nodePlacement.enabled: true`: `nodeSelector` `role=production` і toleration для `dedicated=production:NoSchedule`. Taint не пускає на ці вузли жодне інше навантаження. Селектор не пускає продакшн на `general`. Dev і staging задають `nodePlacement.enabled: false`. Застосуйте групу вузлів `prod` і дочекайтеся, поки її вузли стануть `Ready`, перш ніж ця ревізія чарту опиниться на `main`. Якщо Argo синхронізує селектор першим, продакшн-поди лишаться `Pending`.

Перевірте, що репліки Django та Ingress заплановані на різних вузлах і в різних зонах доступності:

```
kubectl get pods -n wagtail -o wide
kubectl get pods -n ingress-nginx -o wide

```

## Розгортання керованої бази даних (AWS RDS / Aurora)

Перевикористовуваний модуль Terraform `./modules/rds` ховає створення бази за одним булевим перемикачем `use_aurora` і автоматично створює `aws_db_subnet_group`, `aws_security_group` і специфічну для рушія групу параметрів (`aws_db_parameter_group` або `aws_rds_cluster_parameter_group`).

### 1. Приклад використання модуля (`main.tf`)

У `main.tf` блок `locals` читає `POSTGRES_PASSWORD` безпосередньо з файлу `charts/django-app/secrets.yaml`, який у gitignore (із запасним варіантом `var.db_password`, якщо файлу немає), щоб Terraform і Kubernetes мали єдине джерело правди для облікових даних:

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
  # Aurora PostgreSQL не підтримує db.t3.micro. db.t3.medium не входить у Free Tier.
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

### 2. Довідник вхідних змінних (`modules/rds/variables.tf`)

| Змінна | Тип | За замовчуванням | Опис |
| ----- | ----- | ----- | ----- |
| `name` | `string` | *(обов'язково)* | Базовий ідентифікатор, яким іменуються інстанс RDS або кластер Aurora, група підмереж, група безпеки та група параметрів. |
| `use_aurora` | `bool` | `false` | Перемикач режиму архітектури: `true` розгортає кластер Amazon Aurora (`aws_rds_cluster` + інстанси writer/reader); `false` розгортає один стандартний `aws_db_instance`. |
| `engine` | `string` | `"postgres"` | Рушій бази даних для стандартного RDS (`postgres`, `mysql`, `mariadb` тощо). |
| `engine_version` | `string` | `"16"` | Версія рушія для стандартного RDS (приймає мажорну версію на кшталт `"16"` або конкретну мінорну на кшталт `"17.2"`). |
| `parameter_group_family_rds` | `string` | `"postgres16"` | Сімейство групи параметрів для стандартного RDS. Має збігатися з `engine` і `engine_version` (наприклад, `postgres16`, `postgres17`, `mysql8.0`). |
| `allocated_storage` | `number` | `20` | Ємність сховища в GiB для стандартного RDS (Aurora не використовує: сховище масштабується автоматично). |
| `engine_cluster` | `string` | `"aurora-postgresql"` | Рушій бази даних для кластерів Aurora (`aurora-postgresql` або `aurora-mysql`). |
| `engine_version_cluster` | `string` | `"16.4"` | Версія рушія для кластерів Aurora (має бути релізом Aurora, який підтримує AWS). |
| `parameter_group_family_aurora` | `string` | `"aurora-postgresql16"` | Сімейство групи параметрів кластера для Aurora. Має збігатися з `engine_cluster` і `engine_version_cluster` (наприклад, `aurora-postgresql16`, `aurora-mysql8.0`). |
| `aurora_replica_count` | `number` | `0` | Кількість read-only інстансів-реплік Aurora, що створюються поруч із первинним інстансом `writer`, коли `use_aurora = true`. |
| `aurora_instance_class` | `string` | `"db.t3.medium"` | Клас інстансу Aurora (writer і readers). `db.t3.micro` для Aurora PostgreSQL недійсний. `db.t3.medium` — найменший підтримуваний клас і не входить у AWS Free Tier. |
| `instance_class` | `string` | `"db.t3.micro"` | Клас інстансу стандартної RDS. `db.t3.micro` сумісний з AWS Free Tier. |
| `db_name` | `string` | *(обов'язково)* | Ім'я початкової бази даних, що створюється під час ініціалізації інстанса або кластера. |
| `username` | `string` | *(обов'язково)* | Ім'я користувача головного адміністратора бази даних. |
| `password` | `string` (`sensitive`) | *(обов'язково)* | Пароль головного адміністратора бази даних (8–128 друкованих символів ASCII, без `/`, `@`, `"` і пробілів). |
| `multi_az` | `bool` | `false` | Вмикає резервну реплікацію Multi-AZ для стандартного RDS (`use_aurora = false`). |
| `backup_retention_period` | `number` | `1` | Кількість днів зберігання автоматичних резервних копій (`0` вимикає автоматичні бекапи). |
| `skip_final_snapshot` | `bool` | `true` | Пропускає створення фінального знімка БД під час видалення (`true` рекомендовано для dev/test; у продакшні встановіть `false`). |
| `vpc_id` | `string` | *(обов'язково)* | ID VPC, де створюються база даних і її Security Group. |
| `subnet_private_ids` | `list(string)` | *(обов'язково)* | Список ID приватних підмереж, які використовує `aws_db_subnet_group`, коли `publicly_accessible = false`. |
| `subnet_public_ids` | `list(string)` | *(обов'язково)* | Список ID публічних підмереж, які використовує `aws_db_subnet_group`, коли `publicly_accessible = true`. |
| `publicly_accessible` | `bool` | `false` | Керує виділенням публічної IP-адреси та вибором підмереж (`false` ізолює базу в приватних підмережах; `true` розміщує її в публічних підмережах). |
| `db_port` | `number` | `5432` | TCP-порт, відкритий у Security Group і призначений базі даних (`5432` для PostgreSQL, `3306` для MySQL/MariaDB). |
| `allowed_cidr_blocks` | `list(string)` | `["10.0.0.0/16"]` | Діапазони CIDR, яким дозволено підключатися до `db_port`. Egress заданий як `egress = []`: група не дозволяє базі відкривати власні з'єднання. |
| `parameters` | `map(string)` | `max_connections="100"`, `log_statement="ddl"`, `work_mem="8192"` | Карта ключ-значення власних параметрів рушія, що застосовуються до групи параметрів БД або кластера (`pending-reboot`). |
| `tags` | `map(string)` | `{}` | Карта тегів ресурсів AWS, що застосовуються до всіх ресурсів, створених модулем. |

### 3. Як змінити тип бази, рушій, клас інстанса і масштабування

Усі налаштування архітектури бази керуються через `module "rds"` у `main.tf`:

* **Перемикання між стандартним RDS PostgreSQL і Amazon Aurora PostgreSQL:**
  `engine_cluster = "aurora-postgresql"`, `engine_version_cluster = "16.4"`, `parameter_group_family_aurora = "aurora-postgresql16"` і `aurora_instance_class = "db.t3.medium"` уже задані в `main.tf`. Для зміни режиму достатньо `use_aurora = true`. `instance_class` лишається класом стандартної RDS. `db.t3.medium` — найменший клас Aurora PostgreSQL і не входить у AWS Free Tier.

  * **Стандартний RDS PostgreSQL (сумісний з AWS Free Tier):**

    ```
    use_aurora     = false
    instance_class = "db.t3.micro"
    
    ```

  * **Кластер Amazon Aurora PostgreSQL:**

    ```
    use_aurora           = true
    aurora_replica_count = 1 # 1 primary writer + 1 read-only replica (set 0 for writer-only)
    
    ```

* **Зміна версії PostgreSQL або повторне використання модуля для MySQL:**

  * Щоб змінити мажорну версію PostgreSQL, оновіть `engine_version` і `parameter_group_family_rds` (наприклад, `"17"` і `"postgres17"`) або `engine_version_cluster` і `parameter_group_family_aurora`.

  * Коли повторно використовуєте `./modules/rds` в іншому проєкті з MySQL, задайте `engine = "mysql"` (`parameter_group_family_rds = "mysql8.0"`) або `engine_cluster = "aurora-mysql"` (`parameter_group_family_aurora = "aurora-mysql8.0"`) разом із `db_port = 3306`.

* **Масштабування обчислень, сховища або високої доступності:**

  * Підніміть `instance_class` (наприклад, з `"db.t3.micro"` до `"db.t3.small"` або `"db.t3.medium"`).

  * Збільште `allocated_storage` (наприклад, з `20` до `50` GiB) для стандартного RDS.

  * Увімкніть `multi_az = true` для синхронного аварійного перемикання на standby у стандартному RDS.

* **Налаштування параметрів рушія PostgreSQL:**
  Змініть записи в карті `parameters` (параметри пам'яті PostgreSQL, такі як `work_mem`, треба задавати цілими рядками в **кілобайтах**, наприклад `"8192"` для `8 MB`):

  ```
  parameters = {
    max_connections            = "200"
    log_statement              = "ddl"
    log_min_duration_statement = "500"
    work_mem                   = "16384"
  }
  
  ```

### 4. Створення RDS і підключення Django/Wagtail

1. **Застосуйте модуль `rds` через Terraform:**

   ```
   terraform init
   terraform apply -target=module.rds
   terraform output -raw rds_endpoint
   
   ```

2. **Перевірте інстанс RDS і власну групу параметрів в AWS:**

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

3. **Не зберігайте хост бази і публічні імена в git.** `postgres.enabled` уже `false`. `env.POSTGRES_HOST`, `ingress.host`, `ALLOWED_HOSTS` і `CSRF_TRUSTED_ORIGINS` у `charts/django-app` лишаються порожніми. `module.argo_cd` задає `env.POSTGRES_HOST` з `module.rds.db_endpoint`, а три поля імені — з `terraform output app_hosts` для `django-app`, `django-app-dev` і `django-app-staging`. Повний `terraform apply` оновлює ці Applications. `env.POSTGRES_USER` лишається `"wagtail_user"`. Переконайтеся, що `django-app-secret` у `wagtail` містить відповідний `POSTGRES_PASSWORD` (і той самий секрет у `wagtail-dev` та `wagtail-staging`):

   ```
   helm template django-app ./charts/django-app \
     -s templates/secret.yaml \
     -f ./charts/django-app/secrets.yaml \
     --set createSecrets=true | kubectl apply -n wagtail -f -
   
   ```

4. **Дозвольте Argo CD записати хост і публічні імена.** Не комітьте хост RDS чи ім'я сайту в чарт. Після apply Argo CD кладе `POSTGRES_HOST` з `terraform output -raw rds_endpoint` і імена з `terraform output app_hosts` у кожне середовище. Пряме встановлення Helm поза Argo CD має передати `--set env.POSTGRES_HOST`, `--set ingress.host`, `--set env.ALLOWED_HOSTS` і `--set env.CSRF_TRUSTED_ORIGINS`.

## Розгортання CI/CD-сервера Jenkins і DevSecOps-пайплайну Kaniko

Jenkins створюється через `./modules/jenkins` і поєднує IRSA для push образів в ECR без паролів, JCasC для декларативних облікових даних і генерації job, а також pod-агенти Kubernetes, що виконують SAST (`Bandit` + `Semgrep`), сканування секретів і IaC (`Gitleaks` + `Trivy`) і `Kaniko`. Повний розбір усіх стадій пайплайну та робочих процесів гілок для розробників див. у [`docs/uk/CI_SECURITY_PIPELINE.md`](./docs/uk/CI_SECURITY_PIPELINE.md) і [`docs/uk/DEVELOPER_WORKFLOW.md`](./docs/uk/DEVELOPER_WORKFLOW.md).

### 1. Налаштування DNS для Jenkins

У DNS-провайдері для `dvankevich.pp.ua` створіть запис `CNAME` для `jenkins`, що вказує на той самий `ingress_elb_hostname` (`<id>.eu-central-1.elb.amazonaws.com`), який використовує `django-app`:

```
terraform output -raw ingress_elb_hostname
dig +short jenkins.dvankevich.pp.ua

```

### 2. Перевірка ємності кластера

`main.tf` задає групі вузлів `general` desired 4, minimum 3, maximum 9. `modules/eks/node.tf` задає групі `prod` із taint desired 2, minimum 2, maximum 4. Обидві групи використовують `t3.small`. Jenkins, Argo CD, Prometheus, Grafana і поди CI-агентів плануються на `general`. Продакшн Django планується на `prod`. Не змінюйте розмір `general` на 5/5/6. Це не та конфігурація, що в Git.

```
kubectl get nodes -L node.kubernetes.io/instance-type,role

```

### 3. Налаштування локальних секретів Jenkins (`secrets.yaml`)

1. Згенеруйте **Fine-grained Personal Access Token** у GitHub (*Settings → Developer settings → Personal access tokens → Fine-grained tokens*), обмежений репозиторієм `dvankevich/my-microservice-project`, із дозволом **`Contents: Read-only`** (оскільки Argo CD Image Updater оновлює теги образів у Kubernetes, Jenkins ніколи не записує коміти назад у Git).

2. Скопіюйте приклад шаблону секретів і заповніть пароль адміністратора Jenkins і GitHub PAT:

```
cp modules/jenkins/secrets.yaml.example modules/jenkins/secrets.yaml
# Edit modules/jenkins/secrets.yaml with your admin password and github_pat_... token

```

### 4. Застосування Terraform для розгортання Jenkins і IRSA

Ініціалізуйте провайдери та застосуйте конфігурацію (`module.cluster_addons` гарантує, що `StorageClass` `ebs-gp3` існує до створення PVC Jenkins):

```
terraform init
terraform apply

```

*(Примітка: якщо неймспейс `jenkins` уже існує в кластері після попереднього ручного встановлення, спочатку імпортуйте його в стан через `terraform import module.jenkins.kubernetes_namespace_v1.jenkins jenkins`, а потім виконайте `terraform apply`.)*

### 5. Перевірка пода Jenkins, ServiceAccount IRSA і TLS-сертифіката

Переконайтеся, що `jenkins-sa` має анотацію ролі IRSA, PersistentVolumeClaim EBS `10Gi` у стані `Bound`, `jenkins-0` досягає `2/2 Running`, а TLS `Certificate` — `READY: True`:

```
kubectl get sa jenkins-sa -n jenkins -o yaml
kubectl get pvc,pv,pods,svc,ingress,certificate -n jenkins

```

### 6. Генерація та запуск CI-пайплайну (`django-wagtail-ci`)

1. Відкрийте `https://jenkins.dvankevich.pp.ua` у браузері та увійдіть як `admin`.

2. Відкрийте **`seed-job`** і натисніть **Build Now**, щоб згенерувати три пайплайни гілок (`django-wagtail-ci`, `django-wagtail-ci-dev` і `django-wagtail-ci-staging`) з увімкненим тригером push GitHub.

3. Відкрийте **`django-wagtail-ci`** і натисніть **Build Now**. Jenkins створює ефемерний Kubernetes-под, описаний у `Django/jenkins-agent.yaml` (контейнери `jnlp`, `sast`, `sec-scan`, `kaniko` і `dast`, заплановані осторонь `jenkins-0` через `podAntiAffinity`). Він виконує SAST (`scripts/ci/sast.sh`), перевірки секретів/IaC (`scripts/ci/sec-scan.sh`) і юніт-тести Django/Wagtail (`scripts/ci/unit-tests.sh`) до Kaniko. Kaniko (`scripts/ci/build-push.sh`, `--snapshot-mode=redo --use-new-run --compressed-caching=false` під лімітом пам'яті `1450Mi`) збирає `Django/Dockerfile` і пушить `:latest` і `:<BUILD_NUMBER>` в Amazon ECR, не змінюючи Git. Контейнер `sast` тримає `requests.memory: 128Mi` і ліміт `1150Mi`, щоб вмістилося встановлення юніт-тестів. Планування пода все одно використовує сумарний request `832Mi`.

## Розгортання Argo CD, Image Updater і наскрізного GitOps CI/CD-пайплайну

Argo CD (`./modules/argo-cd`) безперервно узгоджує живий стан Kubernetes у неймспейсі `wagtail` з визначеннями Helm-чарту, що зберігаються в `charts/django-app` на гілці `main`, а **Argo CD Image Updater** автоматично відстежує нові числові теги образів в Amazon ECR і перевизначає `image.tag` в Argo CD, не засмічуючи `main` комітами CI.

> **Навіщо Image Updater?** Детальний розбір того, як прибрали автоматичні Git-коміти в `main`, див. у [`docs/uk/ARGOCD_IMAGE_UPDATER.md`](./docs/uk/ARGOCD_IMAGE_UPDATER.md).

### 1. Захист наявного `django-app-secret` від prune

Оскільки `charts/django-app/values.yaml` у Git лишає `secrets.SECRET_KEY` і `secrets.POSTGRES_PASSWORD` порожніми, `Application` Argo CD задає `createSecrets=false`. Анотуйте вже наявний `django-app-secret` у `wagtail` значенням `Prune=false`, щоб Argo CD ніколи не видаляв його під час автоматичних синхронізацій:

```
kubectl annotate secret django-app-secret -n wagtail \
  argocd.argoproj.io/sync-options=Prune=false --overwrite

```

### 2. Налаштування DNS для Argo CD

У DNS-провайдері для `dvankevich.pp.ua` створіть запис `CNAME` для `argocd`, що вказує на спільний `ingress_elb_hostname`:

```
terraform output -raw ingress_elb_hostname
dig +short argocd.dvankevich.pp.ua

```

### 3. Застосування Terraform для розгортання Argo CD і Image Updater

Виконайте `terraform init` і `terraform apply` з кореня репозиторію, щоб встановити `argo-cd`, оновлювач токена ECR через IRSA (`ecr-token-init` + `CronJob` `ecr-token-refresh`), `argocd-image-updater` і `argo-cd-apps`:

```
terraform init
terraform apply

```

### 4. Перевірка подів Argo CD, Image Updater, TLS-сертифіката і вхід

Перевірте, що всі поди Argo CD і Image Updater у стані `Running`, секрет `ecr-credentials` заповнений, `Certificate` Let's Encrypt досягає `READY: True`, а обидва CRD `Application` і `ImageUpdater` активні:

```
kubectl get pods,svc,ingress,certificate,applications,imageupdaters -n argocd
kubectl get secret ecr-credentials -n argocd

```

Отримайте початковий пароль користувача `admin`:

```
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -d; echo

```

Відкрийте `https://argocd.dvankevich.pp.ua`, увійдіть як `admin` і переконайтеся, що **`django-app`** показує **`Synced`** і **`Healthy`** (змініть початковий пароль адміністратора в *User Info → Update Password* і за бажанням видаліть `argocd-initial-admin-secret`).

### 5. Налаштування вебхука GitHub для автоматизованого CI/CD

У GitHub (`dvankevich/my-microservice-project` → **Settings → Webhooks → Add webhook**) налаштуйте сповіщення про push для Jenkins:

* **Payload URL:** `https://jenkins.dvankevich.pp.ua/github-webhook/` *(кінцевий `/` обов'язковий, щоб Jenkins повертав `200`, а не HTTP-перенаправлення `302`)*

* **Content type:** `application/json`

* **Secret:** *(залиште порожнім)*

* **Events:** `Just the push event`

### 6. Огляд наскрізного потоку GitOps

```mermaid
flowchart TD
    Dev(["Розробник"]) -->|"1. git push (main / staging / dev)"| GitHub[("Репозиторій GitHub<br/>dvankevich/my-microservice-project<br/>(Чисті гілки — без комітів CI)")]
    GitHub -->|"2. Webhook POST /github-webhook/"| Jenkins["Контролер Jenkins<br/>(неймспейс jenkins)"]
    Jenkins -->|"3. Створення ефемерного Pod-агента<br/>(Django/jenkins-agent.yaml)"| Agent

    subgraph Agent ["Pod-агент Kubernetes (IRSA)"]
        SAST["Контейнер sast<br/>(Bandit і Semgrep)"] -->|"Пройдено"| SecScan["Контейнер sec-scan<br/>(Gitleaks і Trivy IaC)"]
        SecScan -->|"Пройдено"| Tests["Контейнер sast<br/>(manage.py test)"]
        Tests -->|"Пройдено"| Kaniko["Контейнер kaniko<br/>(Збірка Django/Dockerfile)"]
    end

    Kaniko -->|"4. Push :BUILD_NUMBER і :latest<br/>(або :dev-N / :staging-N)"| ECR[("Amazon ECR<br/>lesson-5-ecr")]

    ImgUpdater["Argo CD Image Updater<br/>(неймспейс argocd)"] -->|"5. Опитування тегів newest-build (1m)"| ECR
    ImgUpdater -->|"6. Перевизначення параметра image.tag<br/>(write-back-method: argocd)"| ArgoCD["Argo CD<br/>(неймспейс argocd)"]
    GitHub -->|"7. Helm-чарт на main<br/>charts/django-app"| ArgoCD
    ArgoCD -->|"8. Автоматична синхронізація (Helm)"| EKS["Кластер Amazon EKS<br/>(wagtail / wagtail-staging / wagtail-dev)"]
    EKS -.->|"9. Завантаження тегу образу"| ECR
    EKS <-->|"10. PostgreSQL (порт 5432)"| RDS[("Amazon RDS / Aurora<br/>wagtail-db")]

```

1. Запуште зміну застосунку в `Django/` у `main` (або `dev` / `staging`).

2. GitHub запускає відповідний job Jenkins (`django-wagtail-ci`, `django-wagtail-ci-dev` або `django-wagtail-ci-staging`) через вебхук.

3. Ефемерний под-агент виконує **SAST** (`Bandit`, і `Semgrep`, коли увімкнені повні скани) і **сканування секретів/IaC** (`Gitleaks` + `Trivy`). На `dev` Semgrep, сканування образу і DAST лишаються вимкненими, доки повідомлення коміту не містить `[with scans]`.

4. Далі **юніт-тести** виконуються в контейнері `sast` (`mysite.settings.test`, SQLite). Якщо вони падають, Kaniko не пушить образ.

5. **Kaniko** збирає `Django/Dockerfile` і пушить `:<BUILD_NUMBER>` і `:latest` (або `:dev-<BUILD_NUMBER>` / `:staging-<BUILD_NUMBER>`) в ECR. Jenkins не комітить тег назад у Git.

6. **Argo CD Image Updater** щохвилини опитує Amazon ECR, виявляє найновіший тег збірки, що відповідає шаблону середовища, і оновлює Helm-параметр `image.tag` безпосередньо на відповідному ресурсі `Application` Argo CD (`write-back-method: argocd`).

7. Argo CD викочує новий под у `wagtail` (або `wagtail-dev` / `wagtail-staging`). Под підключається до керованої бази Amazon RDS PostgreSQL. На `staging`, а на `dev` — коли коміт містить `[with scans]`, Jenkins потім запускає сканування образу Trivy і OWASP ZAP проти нового розгортання. `main` запускає сканування образу і пропускає DAST.

Префікс тега береться з перевіреної гілки (`origin/dev` стає `dev`). Повні деталі щодо багатогілкових середовищ, перевірок безпеки пайплайну та робочих процесів розробника є в [`docs/uk/DEV_STAGING.md`](./docs/uk/DEV_STAGING.md), [`docs/uk/CI_SECURITY_PIPELINE.md`](./docs/uk/CI_SECURITY_PIPELINE.md) і [`docs/uk/DEVELOPER_WORKFLOW.md`](./docs/uk/DEVELOPER_WORKFLOW.md).

## Розгортання моніторингу Prometheus і Grafana (`./modules/monitoring`)

Prometheus і **Grafana** створюються через `./modules/monitoring` і дають Kubernetes Service Discovery (`kubernetes_sd_config`), апаратні метрики рівня вузла, метрики стану об'єктів Kubernetes та інтерактивні HTTPS-дашборди.

### 1. Конфігурація ресурсів і сховища (`values.yaml` і `grafana-values.yaml`)

Щоб надійно працювати поруч із наявними навантаженнями на робочих вузлах `t3.small` (2 GiB RAM, 11 подів на вузол), модуль застосовує таку конфігурацію:

* **Увімкнені компоненти:**

  * `prometheus-server` (`requests: 100m CPU / 384Mi RAM`, `limits: 500m CPU / 1Gi RAM`) з retention TSDB `3d` і PersistentVolumeClaim `5Gi` `ebs-gp3`. Ліміт 1Gi покриває відтворення WAL наявного TSDB; на 512Mi процес отримував OOMKilled під час старту.

  * `grafana` (`requests: 50m CPU / 128Mi RAM`, `limits: 250m CPU / 256Mi RAM`) з PersistentVolumeClaim `2Gi` `ebs-gp3` для постійних дашбордів і облікових даних, HTTPS Ingress (`https://grafana.dvankevich.pp.ua`) і попередньо налаштованим джерелом даних за замовчуванням `Prometheus (main)`.

  * `kube-state-metrics` (`requests: 25m CPU / 64Mi RAM`, `limits: 100m CPU / 128Mi RAM`) для метрик стану Deployment, Pod, HPA і PVC.

  * `prometheus-node-exporter` (`requests: 25m CPU / 32Mi RAM`, `limits: 100m CPU / 64Mi RAM`), розгорнутий як DaemonSet на всіх робочих вузлах.

* **Вимкнені необов'язкові компоненти:** `alertmanager` і `prometheus-pushgateway` вимкнені (`enabled: false`), щоб заощадити слоти подів і пам'ять.

### 2. Налаштування DNS для Grafana

У DNS-провайдері для `dvankevich.pp.ua` створіть запис `CNAME` для `grafana`, що вказує на спільний `ingress_elb_hostname`:

```
terraform output -raw ingress_elb_hostname
dig +short grafana.dvankevich.pp.ua

```

### 3. Створення Prometheus і Grafana через Terraform

Переконайтеся, що `module.cluster_addons` створив `StorageClass` `ebs-gp3` і в кластері є 5 активних вузлів `t3.small`, потім застосуйте `module.monitoring`:

```
terraform init -upgrade
terraform apply -target=module.cluster_addons -target=module.monitoring

```

### 4. Перевірка сховища, подів, TLS-сертифіката і доступ до Grafana

Переконайтеся, що обидва PVC (`prometheus-server` і `grafana`) у стані `Bound` до томів EBS, `grafana` досягає `1/1 Running`, `node-exporter` працює на кожному робочому вузлі, включно з групою `prod`, а `grafana-tls` досягає `READY: True`:

```
kubectl get sc ebs-gp3
kubectl get pvc,pods,svc,ingress,certificate -n monitoring -o wide

```

Отримайте згенерований пароль адміністратора Grafana і увійдіть на **`https://grafana.dvankevich.pp.ua`** (`admin`):

```
kubectl get secret -n monitoring grafana-admin-secret -o jsonpath='{.data.admin-password}' | base64 -d; echo

```

*(Щоб переглянути Prometheus безпосередньо, не відкриваючи його назовні, виконайте `$(terraform output -raw prometheus_port_forward_command)` і відкрийте `http://localhost:9090`.)*

> **Посібники з Grafana і PromQL:** покрокові інструкції з імпорту дашбордів EKS (`1860`, `15757`, `15760`) і створення власних візуалізацій у Grafana див. у [`docs/uk/GRAFANA.md`](./docs/uk/GRAFANA.md). Сирі запити PromQL і деталі Prometheus Service Discovery див. у [`docs/uk/PROMETHEUS_PROMQL.md`](./docs/uk/PROMETHEUS_PROMQL.md).

## Як перевірити job Jenkins

### 1. Перевірка доставки вебхука GitHub

1. Відкрийте репозиторій на GitHub (`dvankevich/my-microservice-project`) і перейдіть до **Settings → Webhooks**.

2. Натисніть `https://jenkins.dvankevich.pp.ua/github-webhook/` і відкрийте вкладку **Recent Deliveries**.

3. Переконайтеся, що остання доставка `push` має зелену галочку і HTTP-відповідь **`200`**.

### 2. Перегляд історії збірок, звітів безпеки та виводу консолі в Jenkins

1. Відкрийте `https://jenkins.dvankevich.pp.ua` і виберіть job **`django-wagtail-ci`** (або `django-wagtail-ci-dev` / `django-wagtail-ci-staging`).

2. Перевірте **GitHub Hook Log** у лівій бічній панелі, щоб переконатися, що Jenkins отримав подію вебхука для цільової гілки.

3. Відкрийте запущену збірку (`#<BUILD_NUMBER>`) і натисніть **Console Output**, щоб перевірити кожну стадію:

   * **Pod Provisioning:** Jenkins створює ефемерний под `jenkins-kaniko-agent` (контейнери `jnlp`, `sast`, `sec-scan` і `kaniko`), запланований на окремому вузлі від `jenkins-0`.

   * **`Verify Environment`:** друкує `Target ECR Repository`, `Tracked branch` і `Image tag`.

   * **`SAST (Bandit & Semgrep)`:** сканує код Python і Django/Wagtail/Dockerfile (`scripts/ci/sast.sh`).

   * **`Secret & IaC Scan (Gitleaks & Trivy)`:** сканує історію Git на витік секретів і перевіряє конфігурації Terraform/Helm/Dockerfile (`scripts/ci/sec-scan.sh`).

   * **`Unit Tests (Django / Wagtail)`:** встановлює `Django/requirements.txt` у контейнері `sast` і запускає `manage.py test home search mysite` з `mysite.settings.test`. Невдача зупиняє збірку до Kaniko.

   * **`Build & Push Docker Image to ECR`:** Kaniko збирає `Django/Dockerfile` (`scripts/ci/build-push.sh`), пушить тег збірки (і `:latest` на `main`) в ECR і завершується чисто, не роблячи жодних комітів у Git.

4. На сторінці підсумку збірки в розділі **Build Artifacts** перегляньте згенеровані звіти безпеки: `bandit-report.json`, `semgrep-report.json`, `gitleaks-report.json` і `trivy-iac-report.json`.

### 3. Перевірка запушених тегів образів в Amazon ECR

Переконайтеся через AWS CLI, що новий тег збірки існує у вашому репозиторії ECR:

```
aws ecr describe-images \
  --repository-name lesson-5-ecr \
  --region eu-central-1 \
  --query 'sort_by(imageDetails,& imagePushedAt)[-8:].[imagePushedAt,join(`,`, imageTags)]' \
  --output text

```

## Як побачити результат в Argo CD

### 1. Перевірка синхронізації застосунку, Image Updater і стану здоров'я

1. Відкрийте `https://argocd.dvankevich.pp.ua` і увійдіть як `admin`.

2. На панелі **Applications** натисніть картку **`django-app`** (або `django-app-dev` / `django-app-staging`).

3. Перевірте індикатори стану вгорі подання застосунку:

   * **App Health:** **`Healthy`**. Продакшн включає HPA (`2–6`). Dev і staging працюють з однією реплікою і вимкненим автомасштабуванням, тож у цих Applications немає HPA.

   * **Current Sync Status:** **`Synced`** до `main` (показує останній SHA коміту розробника без автоматичних комітів тегів CI).

   * У розділі **Parameters** (`App Details → Parameters`) перевірте, що Argo CD Image Updater заповнив `image.tag = <BUILD_NUMBER>` (або `dev-<BUILD_NUMBER>` / `staging-<BUILD_NUMBER>`).

### 2. Огляд дерева ресурсів, ReplicaSet і тегу запущеного образу

1. У поданні ресурсів **`django-app`** (вигляд Tree або List) знайдіть **`Deployment` (`django-app-django`)**:

   * Під час викочення Argo CD показує новостворений **`ReplicaSet`**, що масштабується до `2` здорових реплік **`Pod`** (`django-app-django-<new-hash>-...`), тоді як попередній `ReplicaSet` масштабується до `0` подів.

   * Старіші об'єкти `ReplicaSet` лишаються видимими з `0` подами (до типового для Kubernetes `revisionHistoryLimit: 10`), тож миттєвий відкат можливий без перезбірки образів.

2. Натисніть один з активних вузлів пода **`django-app-django-...`** і відкрийте вкладку **Summary** або **Live Manifest**, щоб переконатися, що `spec.containers[0].image` збігається з `<account_id>.dkr.ecr.eu-central-1.amazonaws.com/lesson-5-ecr:<BUILD_NUMBER>`.

### 3. Перевірка через `kubectl` і живий HTTPS-ендпоінт

Переконайтеся з CLI, що `ImageUpdater` у стані `Ready`, `Application` має оновлений параметр `image.tag`, а запущений `Deployment` використовує точний тег, зібраний Jenkins:

```
kubectl get imageupdater,application -n argocd
kubectl get application django-app -n argocd -o jsonpath='{.spec.source.helm.parameters}'; echo
kubectl get deploy django-app-django -n wagtail -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
kubectl get rs,pods -n wagtail
curl -I https://django-app.dvankevich.pp.ua

```

## Очищення

Спочатку знищіть `Application` Argo CD і `module.argo_cd` (щоб фіналайзери Argo CD чисто прибрали керовані ресурси), видаліть Helm-реліз `django-app`, знищіть `module.monitoring`, `module.rds` і `module.jenkins` (разом із їхніми томами EBS `PersistentVolumeClaim`), і нарешті виконайте `terraform destroy`, щоб прибрати `cluster_addons` (включно з `metrics-server` і ELB `ingress-nginx`), EKS, ECR і VPC:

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
