# Інфраструктура мікросервісів на AWS EKS і платформа GitOps (Terraform, Helm, Jenkins, Argo CD, Prometheus і Grafana)

> **Мова:** це README українською. Основна версія англійською: [README.md](README.md).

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
├── README.md                         # Огляд, карта модулів і швидкий старт. Кроки розгортання: docs/DEPLOYMENT.md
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
│   ├── bring-up.sh                   # Розгортання фазами на порожньому акаунті, з паузою на DNS
│   ├── cicd.sh                       # Допоміжний скрипт start/stop/status для навантажень Jenkins і Argo CD
│   ├── cluster-pause.sh              # Пауза і відновлення кластера EKS без видалення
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
│   ├── DEPLOYMENT.md                 # Покрокове розгортання: ECR, DNS, RDS, Jenkins, Argo CD, Grafana, очищення
│   ├── uk/                           # Посібники українською з цього каталогу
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

Повний візуальний огляд топології мережі, ресурсів AWS і робочих навантажень Kubernetes див. у [`docs/uk/ARCHITECTURE.md`](./docs/uk/ARCHITECTURE.md). Англійські посібники лежать у [`docs/`](./docs/), а цей файл — README українською.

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

* **Шифрування у стані спокою**: сховище, автоматичні бекапи й снапшоти зашифровані (`storage_encrypted = true`) безкоштовним AWS-managed ключем `aws/rds` в обох режимах.

* **Динамічне налаштування рушія**: застосовує власні параметри бази (`max_connections`, `log_statement`, `work_mem` тощо) через блок `dynamic "parameter"` і експортує уніфіковані виходи `db_endpoint`, `db_reader_endpoint` і `db_port` незалежно від режиму рушія під ним.

## Швидкий старт і перевірка

На вже розгорнутому стеку `terraform apply` з кореня репозиторію ставить або оновлює Jenkins, Argo CD і моніторинг. Повний порядок (образ, DNS, RDS, пайплайни й очищення) лежить у [`docs/uk/DEPLOYMENT.md`](docs/uk/DEPLOYMENT.md). Англійською: [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md).

```
AWS_PROFILE=zd-admin terraform init
AWS_PROFILE=zd-admin terraform plan
AWS_PROFILE=zd-admin terraform apply
```

На порожньому акаунті звичайний `terraform plan` падає, бо кластера ще немає. Створіть та імпортуйте бакет стану, а потім піднімайте стек фазами: `./scripts/bring-up.sh aws`, `addons`, ручні DNS-записи і `rest`, як описано в посібнику з розгортання.

Перевірте три неймспейси:

```
kubectl get all -n jenkins
kubectl get all -n argocd
kubectl get all -n monitoring
```

Імена з `terraform output app_hosts` потребують DNS. Поки записів `CNAME` немає, відкрийте інтерфейси через port-forward. Кожна команда тримає термінал. Jenkins уже займає локальний порт 8080, тому Argo CD проброшено на 8081.

```
kubectl port-forward -n jenkins svc/jenkins 8080:8080
kubectl port-forward -n argocd svc/argo-cd-argocd-server 8081:80
kubectl port-forward -n monitoring svc/grafana 3000:80
```

* Jenkins: `http://localhost:8080`. Пароль адміністратора — той, що в `modules/jenkins/secrets.yaml`.
* Argo CD: `http://localhost:8081`. Helm називає цей Service `argo-cd-argocd-server` (в upstream-маніфесті той самий Service зветься `argocd-server`). Порт 80 — звичайний HTTP, бо TLS завершується на ingress. Початковий пароль адміністратора:

```
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
```

* Grafana: `http://localhost:3000`, користувач `admin`. Пароль:

```
kubectl get secret -n monitoring grafana-admin-secret -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

У Prometheus немає Ingress. `kubectl port-forward -n monitoring svc/prometheus-server 9090:80` відкриває `http://localhost:9090`.
