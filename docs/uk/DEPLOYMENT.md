# Розгортання

> **Мова:** це копія українською. Основна версія англійською: [../DEPLOYMENT.md](../DEPLOYMENT.md).

Покрокове розгортання. Коротка перевірка після apply (`kubectl get all` і port-forward, поки немає DNS) — розділ [Швидкий старт і перевірка](../../README.uk.md#швидкий-старт-і-перевірка) у README українською. Англійською той самий розділ — [Quick start](../../README.md#quick-start).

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

> **Навантажувальне тестування:** інструкції та автоматизовані скрипти перевірки TLS, високої доступності, rolling update без простою та масштабування HPA див. у [`LOAD_TESTING.md`](./LOAD_TESTING.md) і [`AUTOMATED_TESTING.md`](./AUTOMATED_TESTING.md).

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

Jenkins створюється через `./modules/jenkins` і поєднує IRSA для push образів в ECR без паролів, JCasC для декларативних облікових даних і генерації job, а також pod-агенти Kubernetes, що виконують SAST (`Bandit` + `Semgrep`), сканування секретів і IaC (`Gitleaks` + `Trivy`) і `Kaniko`. Повний розбір усіх стадій пайплайну та робочих процесів гілок для розробників див. у [`CI_SECURITY_PIPELINE.md`](./CI_SECURITY_PIPELINE.md) і [`DEVELOPER_WORKFLOW.md`](./DEVELOPER_WORKFLOW.md).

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

1. Відкрийте `https://jenkins.dvankevich.pp.ua` у браузері та увійдіть як `admin`. Без DNS виконайте `kubectl port-forward -n jenkins svc/jenkins 8080:8080` і відкрийте `http://localhost:8080`.

2. Відкрийте **`seed-job`** і натисніть **Build Now**, щоб згенерувати три пайплайни гілок (`django-wagtail-ci`, `django-wagtail-ci-dev` і `django-wagtail-ci-staging`) з увімкненим тригером push GitHub.

3. Відкрийте **`django-wagtail-ci`** і натисніть **Build Now**. Jenkins створює ефемерний Kubernetes-под, описаний у `Django/jenkins-agent.yaml` (контейнери `jnlp`, `sast`, `sec-scan`, `kaniko` і `dast`, заплановані осторонь `jenkins-0` через `podAntiAffinity`). Він виконує SAST (`scripts/ci/sast.sh`), перевірки секретів/IaC (`scripts/ci/sec-scan.sh`) і юніт-тести Django/Wagtail (`scripts/ci/unit-tests.sh`) до Kaniko. Kaniko (`scripts/ci/build-push.sh`, `--snapshot-mode=redo --use-new-run --compressed-caching=false` під лімітом пам'яті `1450Mi`) збирає `Django/Dockerfile` і пушить `:latest` і `:<BUILD_NUMBER>` в Amazon ECR, не змінюючи Git. Контейнер `sast` тримає `requests.memory: 128Mi` і ліміт `1150Mi`, щоб вмістилося встановлення юніт-тестів. Планування пода все одно використовує сумарний request `832Mi`.

## Розгортання Argo CD, Image Updater і наскрізного GitOps CI/CD-пайплайну

Argo CD (`./modules/argo-cd`) безперервно узгоджує живий стан Kubernetes у неймспейсі `wagtail` з визначеннями Helm-чарту, що зберігаються в `charts/django-app` на гілці `main`, а **Argo CD Image Updater** автоматично відстежує нові числові теги образів в Amazon ECR і перевизначає `image.tag` в Argo CD, не засмічуючи `main` комітами CI.

> **Навіщо Image Updater?** Детальний розбір того, як прибрали автоматичні Git-коміти в `main`, див. у [`ARGOCD_IMAGE_UPDATER.md`](./ARGOCD_IMAGE_UPDATER.md).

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

Відкрийте `https://argocd.dvankevich.pp.ua`, увійдіть як `admin` і переконайтеся, що **`django-app`** показує **`Synced`** і **`Healthy`** (змініть початковий пароль адміністратора в *User Info → Update Password* і за бажанням видаліть `argocd-initial-admin-secret`). Без DNS виконайте `kubectl port-forward -n argocd svc/argo-cd-argocd-server 8081:80` і відкрийте `http://localhost:8081`.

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

Префікс тега береться з перевіреної гілки (`origin/dev` стає `dev`). Повні деталі щодо багатогілкових середовищ, перевірок безпеки пайплайну та робочих процесів розробника є в [`DEV_STAGING.md`](./DEV_STAGING.md), [`CI_SECURITY_PIPELINE.md`](./CI_SECURITY_PIPELINE.md) і [`DEVELOPER_WORKFLOW.md`](./DEVELOPER_WORKFLOW.md).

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

Отримайте згенерований пароль адміністратора Grafana і увійдіть на **`https://grafana.dvankevich.pp.ua`** (`admin`). Без DNS виконайте `kubectl port-forward -n monitoring svc/grafana 3000:80` і відкрийте `http://localhost:3000`.

```
kubectl get secret -n monitoring grafana-admin-secret -o jsonpath='{.data.admin-password}' | base64 -d; echo

```

*(Щоб переглянути Prometheus безпосередньо, не відкриваючи його назовні, виконайте `$(terraform output -raw prometheus_port_forward_command)` і відкрийте `http://localhost:9090`.)*

> **Посібники з Grafana і PromQL:** покрокові інструкції з імпорту дашбордів EKS (`1860`, `15757`, `15760`) і створення власних візуалізацій у Grafana див. у [`GRAFANA.md`](./GRAFANA.md). Сирі запити PromQL і деталі Prometheus Service Discovery див. у [`PROMETHEUS_PROMQL.md`](./PROMETHEUS_PROMQL.md).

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

Виконуйте команди з кореня репозиторію в цьому порядку. Один `terraform destroy` залишає фіналайзери Kubernetes, томи EBS, мережеві інтерфейси балансувальників або версії об'єктів S3 і зупиняється з помилкою.

`module.eks` має лишатися, доки томи не зникнуть. Його аддон `aws-ebs-csi-driver` видаляє томи EBS Prometheus, Grafana і Jenkins, коли зникають їхні PersistentVolumeClaim. `module.vpc` має лишатися, доки AWS не довидалить балансувальники. Це займає одну–три хвилини після зникнення Service. Destroy, який перетинається з цим, падає з `DependencyViolation` на мережевих інтерфейсах.

### 1. Видаліть Application в Argo CD

`django-app`, `django-app-dev` і `django-app-staging` — це об'єкти `Application` в Argo CD, а не локальний Helm-реліз. `helm uninstall django-app` їх не знімає. Видаліть Application, поки контролер Argo CD ще працює. Фіналайзер `resources-finalizer.argocd.argoproj.io` тоді прибирає навантаження в `wagtail`, `wagtail-dev` і `wagtail-staging`, включно з продакшн-Service `django-app-django` (`type: LoadBalancer`). Якщо спочатку знищити `module.argo_cd`, контролер зникне раніше за ці об'єкти, фіналайзер залишиться, і видалення неймспейсів заблокується.

`kubectl delete` чекає, доки Application зникнуть:

```
kubectl delete applications --all -n argocd
kubectl delete ns wagtail wagtail-dev wagtail-staging --ignore-not-found

```

`postgres.enabled` дорівнює `false`, тож чарт не створює том Postgres у кластері.

### 2. Знищіть Argo CD, моніторинг, Jenkins і RDS

Неймспейси `monitoring` і `jenkins` — це ресурси `kubernetes_namespace_v1`. Знищення модуля видаляє неймспейс разом з усім вмістом, включно з PersistentVolumeClaim. Зробіть це зараз, поки в `module.eks` ще працює `aws-ebs-csi-driver` і може видалити томи EBS в AWS. Команда `kubectl delete pvc` після зникнення неймспейсу вже нічого не видаляє.

```
terraform destroy \
  -target=module.argo_cd \
  -target=module.monitoring \
  -target=module.jenkins \
  -target=module.rds \
  -auto-approve

```

### 3. Знищіть доповнення кластера і дочекайтеся балансувальників

`module.cluster_addons` ставить `ingress-nginx`, `cert-manager`, `metrics-server` і cluster autoscaler. Service контролера ingress — це другий зовнішній балансувальник. Знищіть цей модуль окремим кроком і зачекайте, доки зникнуть PersistentVolume і балансувальники, перш ніж чіпати VPC. Перевірка також покриває продакшн-балансувальник, якщо AWS його ще не відпустила.

```
terraform destroy -target=module.cluster_addons -auto-approve

kubectl get pv
aws elb describe-load-balancers --region eu-central-1 --query 'LoadBalancerDescriptions[].LoadBalancerName'

```

Продовжуйте лише тоді, коли `kubectl get pv` не показує томів, а запит AWS не друкує імен. AWS може відпускати мережеві інтерфейси одну–три хвилини.

### 4. Очистьте версії в медіа-бакетах Wagtail

У `wagtail-media-lesson5`, `wagtail-media-lesson5-dev` і `wagtail-media-lesson5-staging` увімкнено версіонування і не задано `force_destroy`. Об'єкти в бакеті змушують `terraform destroy` впасти з `BucketNotEmpty`. `delete-objects` приймає щонайбільше 1000 ключів за виклик. Повторіть цикл, якщо бакет і далі показує версії.

```
for bucket in wagtail-media-lesson5 wagtail-media-lesson5-dev wagtail-media-lesson5-staging; do
  OBJECTS=$(aws s3api list-object-versions --bucket "$bucket" --output json \
    --query '{Objects: [Versions, DeleteMarkers][?@ != null][].{Key:Key,VersionId:VersionId}}' 2>/dev/null || true)
  if echo "$OBJECTS" | grep -q '"Key"'; then
    aws s3api delete-objects --bucket "$bucket" --delete "$OBJECTS" >/dev/null
  fi
done

```

### 5. Виключіть бакет стейту зі state і знищіть решту

`module.s3_backend` керує бакетом `tfstate-bucket-lesson5`. У ньому лежить активний файл стану з `backend.tf`, тож Terraform не може видалити цей бакет під час `destroy`. Приберіть модуль зі state, а потім знищіть те, що лишилося: EKS, групи вузлів, ECR, медіа-бакети і VPC.

```
terraform state rm module.s3_backend
terraform destroy -auto-approve

```

Бакет стейту лишається в AWS і далі зберігає стан. Наступний apply може знову ним користуватися.

### 6. Видаліть бакет стейту (необов'язково)

Виконуйте це лише тоді, коли `tfstate-bucket-lesson5` більше не потрібен, зокрема для майбутнього розгортання. Те саме обмеження в 1000 ключів діє і тут. Повторіть очищення версій, якщо бакет і далі їх показує.

```
OBJECTS=$(aws s3api list-object-versions --bucket tfstate-bucket-lesson5 --output json \
  --query '{Objects: [Versions, DeleteMarkers][?@ != null][].{Key:Key,VersionId:VersionId}}')
if echo "$OBJECTS" | grep -q '"Key"'; then
  aws s3api delete-objects --bucket tfstate-bucket-lesson5 --delete "$OBJECTS" >/dev/null
fi
aws s3api delete-bucket --bucket tfstate-bucket-lesson5 --region eu-central-1

```
