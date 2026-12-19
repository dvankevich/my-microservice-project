# Керування CI/CD стеком (`cicd.sh`)

> **Мова:** це копія українською. Основна версія англійською: [../../scripts/README.md](../../scripts/README.md).

Скрипт для швидкої зупинки та запуску **Jenkins**, **Argo CD** та **Argo CD Image Updater** в кластері EKS без впливу на роботу продакшн-застосунку (`wagtail`). Дозволяє звільнити слоти подів та оперативну пам'ять у періоди, коли активна розробка не ведеться.

## Вимоги

- Встановлений `kubectl` з налаштованим і активним контекстом EKS-кластера.
- Права на масштабування `Deployment`, `StatefulSet` та керування `CronJob` у неймспейсах `jenkins` і `argocd`.
- `APP_DOMAIN` для `start`. Це `terraform output -raw domain`. `stop`, `status` і `help` її не потребують.

## Використання

Надайте скрипту права на виконання (одноразово):

```bash
chmod +x scripts/cicd.sh
```

Запуск:

```bash
APP_DOMAIN=$(terraform output -raw domain) ./scripts/cicd.sh start
./scripts/cicd.sh status
```

| Команда | Опис |
| :--- | :--- |
| `start` | Запускає Jenkins, Argo CD та Image Updater і миттєво оновлює токен доступу до Amazon ECR. |
| `stop` | Масштабує Jenkins та Argo CD до `0` реплік і призупиняє `CronJob` оновлення ECR-токена. |
| `status` | Показує поточний стан вузлів EKS та подів у неймспейсах `jenkins`, `argocd`, `wagtail`, `wagtail-dev` і `wagtail-staging`. |
| `help` | Виводить коротку довідку щодо команд (`-h`, `--help`). |

## Особливості роботи

- **Збереження даних і продакшну (`stop`):** замість видалення ресурсів через `terraform destroy` скрипт обнуляє кількість реплік. Диск `ebs-gp3` для Jenkins (`10Gi`) та об'єкти `Application` в Argo CD залишаються недоторканими, а застосунок у `wagtail` разом із HPA продовжує штатно працювати.
- **Актуальний токен Amazon ECR (`start`):** оскільки пароль доступу до ECR діє 12 годин, під час старту скрипт знімає паузу з `cronjob/ecr-token-refresh` і одразу створює одноразову `Job` для його негайного оновлення.
- **Робота з Cluster Autoscaler:** зупинка CI/CD звільняє 6–7 слотів під поди, завдяки чому автоскейлер приблизно через 10 хвилин може прибрати незавантажену ноду `t3.small`. Під час запуску скрипт закладає таймаут очікування `300s`, щоб Cluster Autoscaler за потреби встиг підняти новий вузол.

## Спостереження за Cluster Autoscaler

Щоб відстежувати реакцію кластера на запуск або зупинку CI/CD у реальному часі, використовуйте логи контролера, його статусний `ConfigMap` та моніторинг нод:

```bash
# 1. Логи рішень Cluster Autoscaler у реальному часі
kubectl logs -n kube-system -l app.kubernetes.io/name=aws-cluster-autoscaler -f

# 2. Зведений стан групи вузлів, межі min/max та кандидати на видалення
kubectl get configmap cluster-autoscaler-status -n kube-system -o yaml

# 3. Відстеження появи або видалення EC2-вузлів у кластері
kubectl get nodes -w
```

### На що звертати увагу

- **Розширення кластера (`Scale-Up`):** якщо після запуску `./scripts/cicd.sh start` новим подам бракує слотів (11 подів на `t3.small`) або RAM і вони переходять у статус `Pending`, у логах з'явиться рядок `Scale-up: setting group eks-general-... size to X`. Поява нового EC2-вузла та його перехід у статус `Ready` займає 2–4 хвилини.
- **Очікування перед зменшенням (`Scale-Down`):** після зупинки CI/CD або спаду навантаження автоскейлер перевіряє кожну ноду на можливість безпечного звільнення (`Simulating node removal` → `Node may be removed`). Вузли зі stateful-подами на EBS (`jenkins`, `prometheus`, `grafana`) не чіпаються, а для порожніх нод запускається таймер `Node is unneeded ... duration="..."`.
- **Видалення зайвої ноди:** щойно таймер простою досягне налаштованого порогу (`10m`), у логах з'явиться `Scale-down: removing node ...` (за умови, що поточна кількість нод більша за `minSize` у `cluster-autoscaler-status`), після чого системні поди переїдуть на інші вузли, а EC2-інстанс буде зупинено.

# Керування dev і staging (`dev-staging.sh`)

Скрипт зупиняє і знову запускає застосунки в `wagtail-dev` і `wagtail-staging`. Продакшн у `wagtail` не змінюється. Ingress, сертифікати, секрети і бази лишаються на місці: зупинка лише прибирає поди.

Просте `kubectl scale --replicas=0` Argo CD одразу поверне назад, бо в Application увімкнені `selfHeal` і `replicas: 1`. Тому `stop` записує Helm-параметр `replicaCount=0` в Application, а `start` цей параметр знімає, і чарт знову дає одну репліку.

```bash
chmod +x scripts/dev-staging.sh
./scripts/dev-staging.sh stop
./scripts/dev-staging.sh stop dev
./scripts/dev-staging.sh start staging
./scripts/dev-staging.sh status
```

| Команда | Опис |
| :--- | :--- |
| `stop` | Масштабує dev і staging до 0 реплік. |
| `stop dev` / `stop staging` | Зупиняє лише одне оточення. |
| `start` | Повертає одну репліку для dev і staging. |
| `start dev` / `start staging` | Запускає лише одне оточення. |
| `status` | Показує Deployment продакшну, dev і staging і чи стоїть override `replicaCount`. |

# Пауза всього кластера (`cluster-pause.sh`)

`cicd.sh` і `dev-staging.sh` зупиняють лише частину кластера. `cluster-pause.sh` зупиняє весь кластер EKS без видалення і піднімає ті самі об'єкти назад.

Він масштабує навантаження до `0`, ставить групам вузлів `general` і `prod` `minSize=0` і `desiredSize=0` і зупиняє RDS `wagtail-db`. Неймспейси, PVC, Service, LoadBalancer, Ingress, Secrets, Application Argo CD, самі групи вузлів, NAT і control plane EKS лишаються. `maxSize` не змінюється. Terraform не запускається. `desired_size` у `modules/eks/node.tf` і так ігнорується, тож скрипт викликає `aws eks update-nodegroup-config`, як це вже описано в README для пізньої зміни розміру.

## Вимоги

- Контекст `kubectl`: `arn:aws:eks:eu-central-1:250284066941:cluster/eks-cluster-demo`.
- Облікові дані `aws` акаунта `250284066941`. Скрипт сам не ставить `AWS_PROFILE`. Потрібен `AWS_PROFILE=zd-admin`.
- Регіон `eu-central-1`. Якщо `AWS_REGION` або регіон профілю інший, скрипт зупиняється.
- `jq`.

## Використання

```bash
chmod +x scripts/cluster-pause.sh
AWS_PROFILE=zd-admin ./scripts/cluster-pause.sh pause --dry-run
AWS_PROFILE=zd-admin ./scripts/cluster-pause.sh pause
AWS_PROFILE=zd-admin ./scripts/cluster-pause.sh status
AWS_PROFILE=zd-admin ./scripts/cluster-pause.sh resume
```

`pause` і `resume` просять ввести `eks-cluster-demo`. `--yes` пропускає це підтвердження. `--dry-run` лише читає AWS і Kubernetes.

| Команда | Опис |
| :--- | :--- |
| `pause` | Зберігає знімок, масштабує навантаження до 0, ставить обом групам min=0 desired=0 і зупиняє RDS. |
| `resume` | Відновлює групи вузлів, RDS, навантаження і Helm-параметри зі знімка. |
| `status` | Показує вузли, розміри груп, статус RDS, репліки Django і чи є знімок. |

## Що змінює `pause`

Cluster Autoscaler масштабується до 0 першим. Інакше він додасть вузли, щойно з'являться поди `Pending`, і не опустить групу нижче `minSize`.

Django керує Argo CD із `selfHeal`. Простий `kubectl scale` буде відкочено. Скрипт ставить Helm-параметр `replicaCount=0` на `django-app`, `django-app-dev` і `django-app-staging`. Продакшн додатково отримує `autoscaling.enabled=false`, бо HPA з `minReplicas: 2` знову підніме Deployment. Інші Helm-параметри, зокрема `POSTGRES_HOST` і публічні імена хостів, лишаються.

Потім Argo CD масштабується до 0, щоб він не відтворив цей HPA. Далі йдуть Jenkins, моніторинг, ingress-nginx, cert-manager і metrics-server. Кількість реплік `coredns` і `ebs-csi-controller` не змінюється. Їхні PodDisruptionBudget не відпускають останній под, і група Auto Scaling лишається в `Terminating:Wait`. Скрипт видаляє ці поди, щоб drain завершився. Deployment створює їх знову як `Pending`, і `resume` садить їх на вузли. DaemonSet зникають разом із вузлами.

Перший `pause` пише `scripts/.cluster-pause-state.json` (файл у gitignore). Повторний `pause` його не перезаписує, щоб збережені репліки не стали нулем. `resume` відновлює саме цей знімок. Dev або Jenkins, які вже були на 0, на 0 і лишаються. Без файла `resume` зупиняється і просить `--state PATH`. Типові значення з Terraform він не вигадує.

## Що лишається платним

Control plane EKS, NAT Gateway і його публічна IPv4-адреса, LoadBalancer ingress-nginx і продакшн Django, томи EBS, сховище RDS, S3 і ECR. LoadBalancer лишаються, щоб DNS-ім'я ELB не змінилось. Під час паузи сайти не відповідають.

## Не робіть terraform apply під час паузи

`lifecycle.ignore_changes` покриває лише `desired_size`. Наступний apply поверне `min_size` на 3 і 2. EKS тоді підніме групи вузлів щонайменше до цієї підлоги.

RDS може запуститися сам через 7 днів. `status` попереджає, коли інстанс зупинений, і ще раз, коли знімку 6 днів або більше. Сертифікати Let's Encrypt не оновлюються, поки в ingress і cert-manager немає подів. `./scripts/cicd.sh start` під час паузи не повертає Django: групи вузлів лишаються на 0, а Helm-параметри тримають `replicaCount=0`. Для повного ввімкнення є `resume`.

# Розгортання на порожньому акаунті (`bring-up.sh`)

На порожньому акаунті звичайний `terraform plan` падає: провайдери Kubernetes і Helm читають кластер, якого ще немає. `bring-up.sh` піднімає стек явними фазами і між ними зупиняється на ручні DNS-записи. Повна процедура, з імпортом бакета стану, — у [`docs/uk/DEPLOYMENT.md`](DEPLOYMENT.md#розгортання-на-порожньому-акаунті).

## Вимоги

- `terraform` після `terraform init`, `jq`, `dig` і `aws` з тими самими обліковими даними AWS і регіоном, що й у Terraform.
- `modules/jenkins/secrets.yaml` і `charts/django-app/secrets.yaml`, створені з файлів `.example`.

## Використання

```bash
./scripts/bring-up.sh aws
./scripts/bring-up.sh addons
# створіть DNS-записи, які виведе скрипт
./scripts/bring-up.sh dns-check
./scripts/bring-up.sh rest
```

| Команда | Опис |
| :--- | :--- |
| `aws` | Фаза 1: VPC, ECR, EKS, RDS і медіа-бакети (`terraform apply -target`). |
| `addons` | Фаза 2: ingress-nginx і його load balancer, cert-manager, metrics-server, cluster-autoscaler (`terraform apply -target`), потім DNS-записи, які треба створити. |
| `dns-check` | Фаза 3: перевіряє, що кожне публічне ім'я, крім `prometheus`, резолвиться на ingress load balancer. Нічого не застосовує. |
| `rest` | Фаза 4: перевіряє DNS, потім запускає звичайний повний `terraform apply`. |
| `--plan-only` | Запускає `terraform plan` замість `apply`; пропускає перевірки паузи та DNS. |
| `--skip-dns-check` | Лише для `rest`: стартує без перевірки DNS. |

## Як це працює

- **Порядок:** кожна фаза шукає в стані Terraform те, що їй потрібно (кластер для `addons`, cert-manager і hostname load balancer для `dns-check` і `rest`), інакше називає фазу, яку треба запустити спочатку. `aws` відмовляється робити apply, поки бакет стану не імпортовано.
- **Перевірка DNS:** ім'я проходить, коли його ланцюжок `CNAME` закінчується на hostname load balancer (регістр і крапка в кінці не враховуються). Ім'я з простими `A`-записами проходить, коли всі його адреси належать load balancer. Адреси `CNAME` не порівнюються, бо адреси ELB змінюються і кешуються окремо. Ім'я, що не пройшло, виводиться разом з тим, куди воно резолвиться зараз.
- **Пауза кластера:** фаза, яка робить apply, не стартує, поки існує `scripts/.cluster-pause-state.json` або node group `general` має `minSize=0`, бо apply скасував би паузу. Спершу виконайте `./scripts/cluster-pause.sh resume`.
- **Повторний запуск:** будь-яку фазу можна запустити ще раз. Terraform створить те, чого бракує; відкату немає.
- Після `rest` користуйтеся звичайними `terraform plan` і `terraform apply`. Вони попереджають, але не падають, коли публічне ім'я не є `CNAME` на load balancer, зокрема й для імен з правильними `A`-записами.
