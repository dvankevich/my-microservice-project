# Скрипт автоматизованих перевірок інфраструктури та навантаження (`run-tests.sh`)

> **Мова:** це копія українською. Основна версія англійською: [../AUTOMATED_TESTING.md](../AUTOMATED_TESTING.md).

`tests/run-tests.sh` — наскрізна перевірка продакшн-розгортання `django-app` на Amazon EKS. Він перевіряє TLS, високу доступність і самовідновлення, rolling update без простою, зовнішнє HTTPS-навантаження з моніторингом Horizontal Pod Autoscaler (HPA) і, з `--with-db`, керований інстанс Amazon RDS. Результати записуються в Markdown-звіт із позначкою часу.

Юніт-тести Django і Wagtail — окрема команда. Вони працюють на SQLite і описані в [`LOCAL-RUN.md`](./LOCAL-RUN.md).

## Передумови

### 1. Потрібні утиліти CLI

Переконайтеся, що наведені утиліти командного рядка встановлені й доступні у вашому `PATH`:

| Утиліта | Призначення | Приклад встановлення (Ubuntu / Debian) |
| :--- | :--- | :--- |
| `kubectl` | Перегляд подів, метрик HPA і запуск rollout | `sudo snap install kubectl --classic` |
| `curl` | Перевірка HTTP-перенаправлень і доступності ендпоінтів | `sudo apt install -y curl` |
| `openssl` | Перегляд живого ланцюжка TLS-сертифіката Let's Encrypt | `sudo apt install -y openssl` |
| `hey` | Генерація паралельного зовнішнього HTTPS-навантаження | `sudo apt install -y hey` |

### 2. Вимоги до кластера та застосунку

* Контекст `kubectl` налаштований на кластер `eks-cluster-demo` (`aws eks update-kubeconfig --region eu-central-1 --name eks-cluster-demo`).
* `metrics-server` працює в `kube-system` (його ставить `module.cluster_addons`), щоб HPA показував живе використання CPU.
* Розгорнуті `ingress-nginx` і `cert-manager` з чинним TLS-сертифікатом для цільового домену.

## Конфігурація

Скрипт читає `APP_DOMAIN` і збирає продакшн-хост як `django-app.$APP_DOMAIN`. Це `host_prefixes.django` плюс `terraform output -raw domain`. Неймспейс, deployment і регіон лишаються в скрипті.

```bash
APP_DOMAIN=$(terraform output -raw domain) ./run-tests.sh
```

## Використання

### 1. Надайте права на виконання

```bash
cd tests
chmod +x run-tests.sh
```

### 2. Режими запуску

* **Повний стандартний набір (~9–10 хвилин):**
  Виконує всі перевірки застосунку, 3-хвилинний тест навантаження `hey` і чекає до 7 хвилин, поки Kubernetes HPA завершить 5-хвилинне вікно стабілізації масштабування вниз назад до `2` реплік:
  ```bash
  APP_DOMAIN=$(terraform output -raw domain) ./run-tests.sh
  ```

* **Швидкий режим (`--fast`, ~4 хвилини):**
  Виконує всі перевірки і 3-хвилинний тест навантаження, але не чекає вікна масштабування HPA вниз після навантаження:
  ```bash
  APP_DOMAIN=$(terraform output -raw domain) ./run-tests.sh --fast
  ```

* **Перевірка Amazon RDS (`--with-db`):**
  Додає етап 5. Зсередини пода Django запускає `python manage.py check --database default`, а якщо доступний AWS CLI — записує статус інстанса RDS `wagtail-db`. Скрипт не перезапускає под бази. PostgreSQL у кластері вимкнено (`postgres.enabled: false` у `charts/django-app/values.yaml`).
  ```bash
  APP_DOMAIN=$(terraform output -raw domain) ./run-tests.sh --with-db
  ```

Будь-який інший прапорець, зокрема `--help`, відхиляється. Скрипт друкує два підтримувані варіанти і завершується зі статусом 1.

## Розбір етапів тесту

1. **Сертифікат TLS і перевірка HTTP-перенаправлення:**
   Надсилає незашифрований запит на `http://<DOMAIN>/`, щоб підтвердити автоматичне перенаправлення `301`/`308` на HTTPS, і опитує порт `443` через `openssl s_client`, щоб записати видавця сертифіката, subject і дати закінчення терміну.
2. **Висока доступність і самовідновлення:**
   Перевіряє `kubectl get pods -o wide`, щоб підтвердити, що репліки `django-app-django` заплановані на кілька робочих вузлів, потім видаляє один активний под і вимірює час, за який контролер ReplicaSet відновлює повну готовність.
3. **Rolling update без простою:**
   Запускає фоновий цикл HTTP-проб, що опитує HTTPS-ендпоінт кожні `0.5s`, паралельно виконуючи `kubectl rollout restart deployment/django-app-django`, і перевіряє, що під час заміни подів немає відповідей, відмінних від `200` (їх `0`).
4. **Зовнішній тест HTTPS-навантаження і масштабування HPA:**
   Знімає базові метрики HPA, запускає `hey -z 3m -c 30` проти публічного HTTPS URL, опитує `currentReplicas` кожні `15s`, щоб зафіксувати пік масштабування вгору, і (якщо не задано `--fast`) стежить за масштабуванням вниз до `minReplicas: 2`.
5. **Перевірка керованого Amazon RDS (необов'язково, `--with-db`):**
   Читає `POSTGRES_HOST` і `POSTGRES_PORT` з Deployment Django, запускає в поді `python manage.py check --database default` і додає вивід `aws rds describe-db-instances` для `wagtail-db`, якщо встановлено AWS CLI.

## Звіт

Після завершення скрипт записує самодостатній Markdown-звіт у поточний каталог з іменем:

```text
test-report-YYYY-MM-DD_HH-MM.md
```

Файл `.gitignore` репозиторію не ігнорує `test-report-*.md`. Комітьте звіт, лише коли цей запуск потрібно зберегти.
