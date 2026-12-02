# Архітектура CI/CD та DevSecOps пайплайну

> **Мова:** це копія українською. Основна версія англійською: [../CI_SECURITY_PIPELINE.md](../CI_SECURITY_PIPELINE.md).

Цей документ описує будову, етапи виконання, безпекові бар'єри (Security Gates) та механізм GitOps-доставки для застосунку Django/Wagtail у кластері Amazon EKS.

---

## 1. Загальна схема роботи пайплайну

Пайплайн побудований за принципом **Shift-Left Security**, **Commit-free GitOps** та адаптивної швидкості перевірок:
1. Статичні перевірки коду, секретів, конфігурацій інфраструктури та юніт-тести Django/Wagtail виконуються **до** збірки Docker-образу. Якщо виявлено критичну проблему, пайплайн зупиняється, не витрачаючи ресурси вузлів на Kaniko і не завантажуючи вразливий образ в Amazon ECR.
2. Після публікації образу в ECR виконується аналіз самого контейнерного образу (**Trivy Image Scan**) та динамічне тестування живого стенда (**OWASP ZAP DAST**) після автоматичного оновлення поду через Argo CD.
3. На гілці `dev` за замовчуванням запускається **швидкий базовий контур** (~2–2.5 хв), а важкі перевірки (**Semgrep**, **Trivy Image Scan**, **OWASP ZAP**) вмикаються маркером `[with scans]` у повідомленні коміту. На `staging` та `main` повний контур безпеки працює завжди (окрім DAST на `main`, щоб не сканувати продакшн).
4. Jenkins **ніколи не робить комітів у Git** для оновлення тегів образу. Доставкою нових версій у кластер керує **Argo CD Image Updater**.

```mermaid
flowchart TD
    Push(["git push у GitHub<br/>(dev / staging / main)"]) --> Webhook["GitHub Webhook<br/>POST /github-webhook/"]
    Webhook --> Jenkins["Jenkins Controller<br/>(jenkins-0 у namespace jenkins)"]

    Jenkins -->|"Створює Pod-агент<br/>(Django/jenkins-agent.yaml)"| Stage1["Stage 1: Verify Environment<br/>Перевірка гілки, Job, [skip ci], [with scans]"]

    Stage1 --> Stage2["Stage 2: SAST (scripts/ci/sast.sh)<br/>Контейнер sast: Bandit + Semgrep*"]
    Stage2 -->|"PASS"| Stage3["Stage 3: Secret & IaC Scan (scripts/ci/sec-scan.sh)<br/>Контейнер sec-scan: Gitleaks + Trivy IaC"]
    Stage3 -->|"PASS"| Stage4["Stage 4: Unit Tests (scripts/ci/unit-tests.sh)<br/>Контейнер sast: manage.py test"]
    Stage4 -->|"PASS"| Stage5["Stage 5: Build & Push (scripts/ci/build-push.sh)<br/>Контейнер kaniko + IRSA"]

    Stage5 -->|"Push тегів:<br/>dev-N / staging-N / N + latest"| ECR[("Amazon ECR<br/>lesson-5-ecr")]
    Stage5 -->|"PASS (staging / main / [with scans])"| Stage6["Stage 6: Container Image Scan (scripts/ci/image-scan.sh)<br/>Контейнер sec-scan: Trivy Image"]

    ECR -->|"Полінг щохвилини<br/>(newest-build)"| IU["Argo CD Image Updater<br/>(namespace argocd)"]
    IU -->|"Оновлює параметр image.tag<br/>(write-back-method: argocd)"| Argo["Argo CD Application"]
    Argo -->|"Rolling Update"| EKS["EKS Workloads<br/>wagtail-dev / wagtail-staging / wagtail"]

    Stage6 -->|"PASS (staging / dev + [with scans])"| Stage7["Stage 7: DAST (scripts/ci/dast.sh)<br/>Контейнер dast: очікування /readyz/ + OWASP ZAP"]
    EKS -.->|"GET /readyz/ -> version == IMAGE_TAG"| Stage7

    Stage2 -.->|"ALWAYS"| Reports["Архівація JSON/HTML-звітів<br/>у Jenkins Build Artifacts"]
    Stage3 -.->|"ALWAYS"| Reports
    Stage6 -.->|"ALWAYS"| Reports
    Stage7 -.->|"ALWAYS"| Reports

```

---

## 2. Матриця запусків перевірок по гілках

| Стадія / Інструмент | `dev` (за замовчуванням) | `dev` із `[with scans]` | `staging` | `main` (prod) |
| --- | --- | --- | --- | --- |
| **Bandit** (Python AST SAST) | Так | Так | Так | Так |
| **Semgrep** (глибокий SAST) | Ні | Так | Так | Так |
| **Gitleaks** (сканування секретів) | Так | Так | Так | Так |
| **Trivy Config** (Terraform / Helm / Dockerfile) | Так | Так | Так | Так |
| **Юніт-тести Django/Wagtail** (`manage.py test`) | Так | Так | Так | Так |
| **Kaniko Build & Push** | Так | Так | Так | Так |
| **Trivy Image** (вразливості в образі ECR) | Ні | Так | Так | Так |
| **OWASP ZAP** (DAST після деплою в EKS) | Ні | Так | Так | Ні |
| **Орієнтовний час білду** | **~2–2.5 хв** | **~8.5 хв** | **~8.5 хв** | **~4 хв** |

Час у таблиці знято до стадії юніт-тестів. Вона додатково встановлює `Django/requirements.txt` у контейнері `sast` і тому довший за цей орієнтир.

---

## 3. Структура файлів пайплайну

Щоб уникнути громіздкого коду в `Jenkinsfile` і забезпечити можливість локального запуску перевірок, конфігурація розділена на окремі файли:

| Файл | Призначення |
| --- | --- |
| `Django/Jenkinsfile` | Декларативний опис стадій, правил запуску (`[skip ci]`, `[with scans]`), перевірки гілок та архівації артефактів. |
| `Django/jenkins-agent.yaml` | Маніфест тимчасового Kubernetes Pod-агента з оптимізованими `requests` під вузли `t3.small` та `podAntiAffinity` типу `preferred` (вага 100). Планувальник намагається не садити агент на ноду `jenkins-0`, але це не жорстка заборона. |
| `scripts/ci/sast.sh` | POSIX-сумісний скрипт статичного аналізу коду: завжди запускає `Bandit`, а за `RUN_FULL_SCANS=true` — також `Semgrep`. |
| `scripts/ci/unit-tests.sh` | POSIX-сумісний скрипт юніт-тестів: ставить `Django/requirements.txt` і запускає `manage.py test` на SQLite (`mysite.settings.test`). |
| `scripts/ci/sec-scan.sh` | POSIX-сумісний скрипт пошуку секретів (`Gitleaks`) та перевірки інфраструктури (`Trivy Config`). |
| `scripts/ci/build-push.sh` | POSIX-сумісний скрипт збірки образу через `Kaniko` та відправки в Amazon ECR. |
| `scripts/ci/image-scan.sh` | POSIX-сумісний скрипт сканування зібраного образу в ECR на наявність виправних `CRITICAL` вразливостей (`Trivy Image`). |
| `scripts/ci/dast.sh` | POSIX-сумісний скрипт динамічного тестування: чекає оновлення тегу образу на `/readyz/` і запускає `zap-baseline.py`. |
| `.zap/rules.tsv` | Конфігурація правил OWASP ZAP Baseline (розділена символами табуляції `\t`). |
| `Django/pyproject.toml` | Конфігурація `Bandit`: виключені `migrations`, `venv`, `.venv`, `settings/dev.py` і `settings/test.py`. Правило `B101` (assert у тестах) вимкнене. |
| `.gitleaks.toml` | Винятки для `*.secrets.yaml.example`, `mysite/settings/dev.py` і `Django/Dockerfile`. |
| `.trivyignore` | Задокументовані архітектурні винятки `Trivy IaC` (публічний доступ до EKS API, безкоштовне шифрування SSE-S3 тощо). |

---

## 4. Контейнери Pod-агента (`Django/jenkins-agent.yaml`)

Для кожного білду Jenkins піднімає окремий Pod із сервісним акаунтом `jenkins-sa` (який має IAM-роль через IRSA для читання/запису в ECR) та п'ятьма контейнерами:

1. **`jnlp`** — стандартний агент зв'язку з контролером Jenkins (`requests: 50m CPU / 128Mi RAM`, `limits: 300m CPU / 256Mi RAM`).
2. **`sast`** (`python:3.13-slim-trixie`) — середовище для Python-аналізаторів і юніт-тестів (`requests: 50m / 128Mi`, `limits: 500m / 1150Mi`).
3. **`sec-scan`** (`public.ecr.aws/docker/library/alpine:3.21`) — легкий базовий образ для `gitleaks v8.21.2` та `trivy v0.76.2` (`requests: 50m / 128Mi`, `limits: 500m / 512Mi`).
4. **`kaniko`** (`gcr.io/kaniko-project/executor:v1.23.2-debug`) — збирач Docker-образів у userspace без привілейованого Docker-демона (`requests: 150m / 256Mi`, `limits: 1000m / 1450Mi`).
5. **`dast`** (`ghcr.io/zaproxy/zaproxy:stable`) — середовище OWASP ZAP для динамічного сканування живих стендів (`requests: 50m / 192Mi`, `limits: 500m / 768Mi`). Окремого ліміту JVM у специфікації контейнера немає. `scripts/ci/dast.sh` передає `-Xmx512m` лише процесу `zap-baseline.py`.

> **Керування пам'яттю на вузлах `t3.small`:** Стадії пайплайна виконуються послідовно, а неактивні контейнери утримуються командою `sleep 99d` (~2 MiB RAM). Сумарний запит пода становить **350m CPU** та **832Mi RAM**, що вкладається у вільну пам'ять окремої ноди `t3.small` (~1.2 GiB allocatable) без провокування зайвого масштабування Cluster Autoscaler. Планувальник дивиться на `requests`, тож ліміт пам'яті `sast` у `1150Mi` (потрібний для `pip install` залежностей і `manage.py test`) не змінює розміщення пода. Поки йде ця стадія, контейнер `kaniko` з лімітом `1450Mi` спить.

---

## 5. Детальний опис стадій

### Stage 1: `Verify Environment`

* Визначає актуальну гілку (`GIT_BRANCH` або через `git rev-parse`) і нормалізує її назву (`dev`, `staging`, `main`).
* Звіряє гілку з назвою джоби Jenkins (`JOB_NAME`), щоб запобігти випадковому деплою коду з `dev` у `main`:
* `django-wagtail-ci` ↔ `main` → формує тег `<BUILD_NUMBER>` та оновлює `:latest` (`PUSH_LATEST=true`).
* `django-wagtail-ci-staging` ↔ `staging` → формує тег `staging-<BUILD_NUMBER>` (`PUSH_LATEST=false`).
* `django-wagtail-ci-dev` ↔ `dev` → формує тег `dev-<BUILD_NUMBER>` (`PUSH_LATEST=false`).


* Перевіряє маркер `[skip ci]` у темі останнього коміту (`git log -1 --pretty=%s`), не в тілі. Для автоматичного запуску з webhook білд стає `NOT_BUILT` і наступні стадії не йдуть. Ручний запуск (`Build Now`) цей маркер не зупиняє.
* Визначає режим перевірок `RUN_FULL_SCANS`: `'true'` для `staging` і `main`, а для `dev` — лише якщо тема коміту містить `[with scans]`. Якщо спрацював `[skip ci]`, цей маркер уже не читається.

### Stage 2: `SAST (Bandit & Semgrep)` (`scripts/ci/sast.sh`)

Виконується у контейнері `sast`:

* **Bandit** (запускається завжди) аналізує AST-дерево Python-коду в директорії `Django/` згідно з `Django/pyproject.toml`. Команда, яка валить білд, вимагає одночасно severity `MEDIUM` і confidence `MEDIUM`. Знахідка medium з низькою confidence білд не зупиняє.
* **Semgrep** (запускається при `RUN_FULL_SCANS=true`) перевіряє проєкт за наборами правил `p/python`, `p/django` та `p/dockerfile`. Блокує збірку при помилках рівня `ERROR`.
* **Артефакти:** зберігає `bandit-report.json` та `semgrep-report.json` у розділі **Build Artifacts**.

### Stage 3: `Secret & IaC Scan (Gitleaks & Trivy)` (`scripts/ci/sec-scan.sh`)

Виконується у контейнері `sec-scan`:

* **Gitleaks (`v8.21.2`)** сканує історію комітів Git-репозиторію на наявність API-ключів, токенів AWS/GitHub, приватних ключів та паролів із урахуванням винятків у `.gitleaks.toml`.
* **Trivy Config (`v0.76.2`)** перевіряє Terraform (`*.tf`), Helm-чарти (`charts/`, `modules/**/charts/` із `--helm-set createSecrets=false`) та `Django/Dockerfile`. Зберігає повний звіт `HIGH,CRITICAL` у `trivy-iac-report.json` і блокує білд при виявленні `CRITICAL` помилок конфігурації.
* **Артефакти:** зберігає `gitleaks-report.json` та `trivy-iac-report.json`.

### Stage 4: `Unit Tests (Django / Wagtail)` (`scripts/ci/unit-tests.sh`)

Виконується у контейнері `sast` на кожній гілці (`dev`, `staging`, `main`), одразу після статичних перевірок і до Kaniko:

* Ставить залежності з `Django/requirements.txt` у той самий інтерпретатор, де вже відпрацював Bandit.
* Запускає `DJANGO_SETTINGS_MODULE=mysite.settings.test python manage.py test --noinput home search mysite`. Модуль `mysite.settings.test` тримає тести на SQLite і не чіпає PostgreSQL чи S3.
* Мітки `home search mysite` задані явно, щоб discovery не пішов у сторонні `test*.py`.
* Падіння тестів зупиняє пайплайн до збірки і пушу образу в ECR.

### Stage 5: `Build & Push Docker Image to ECR` (`scripts/ci/build-push.sh`)

Виконується у контейнері `kaniko` лише після успішного проходження статичних перевірок і юніт-тестів:

* Запускає `/kaniko/executor` із контекстом `${WORKSPACE}/Django` та прапорцями `--snapshot-mode=redo --use-new-run --compressed-caching=false`, щоб вкластися в ліміт пам'яті `1450Mi` на вузлах `t3.small`.
* Авторизується в Amazon ECR автоматично через IAM-роль сервісного акаунта `jenkins-sa` (IRSA) і публікує зібраний образ.

### Stage 6: `Container Image Scan (Trivy)` (`scripts/ci/image-scan.sh`)

Виконується у контейнері `sec-scan` при `RUN_FULL_SCANS=true`:

* Сканує зібраний образ безпосередньо з Amazon ECR (`${ECR_REPO_URL}:${IMAGE_TAG}`), авторизуючись через IRSA.
* Виводить у лог Jenkins таблицю лише **виправних** вразливостей рівня `HIGH` та `CRITICAL` (`--ignore-unfixed`), відсіюючи фонові CVE базового дистрибутиву без патчів.
* Зберігає JSON-звіт `trivy-image-report.json` і блокує білд (`--exit-code 1`), якщо в образі виявлено виправну вразливість рівня `CRITICAL`.

### Stage 7: `DAST (OWASP ZAP)` (`scripts/ci/dast.sh`)

Виконується у контейнері `dast` для гілки `staging` (завжди) та для гілки `dev` (за наявності `[with scans]`):

* **Синхронізація з деплоєм:** скрипт протягом 300 секунд опитує `https://django-app-<env>.dvankevich.pp.ua/readyz/`, доки Argo CD Image Updater не розгорне нову версію образу і ендпоінт не поверне `"status": "ready"` із `"version": "${IMAGE_TAG}"` (передається в контейнер через змінну `APP_VERSION` у Helm-шаблоні `deployment.yaml`).
* **Пасивне сканування (`zap-baseline.py`):** обходить публічні маршрути сайту (павук) і перевіряє HTTP-заголовки безпеки, прапорці cookies, витоки стектрейсів та конфігурацію CORS без надсилання деструктивних payload-ів у БД чи форми Wagtail.
* **Артефакти:** зберігає детальний вебзвіт `zap-report.html` та структурований `zap-report.json`.

---

## 6. Безперервна доставка (Argo CD Image Updater)

Після публікації образу в ECR вступає в дію GitOps-контур у namespace `argocd`:

1. **Argo CD Image Updater** опитує реєстр `lesson-5-ecr` щохвилини.
2. Кожен `ImageUpdater` налаштований на стратегію `newest-build` (сортування за часом створення образу в ECR) та власний регулярний вираз фільтрації тегів:
* `django-app-dev-updater` → `regexp:^dev-[0-9]+$` → оновлює `django-app-dev` (`wagtail-dev`).
* `django-app-staging-updater` → `regexp:^staging-[0-9]+$` → оновлює `django-app-staging` (`wagtail-staging`).
* `django-app-updater` → `regexp:^[0-9]+$` → оновлює `django-app` (`wagtail`).


3. Виявивши новий тег, Image Updater змінює параметр `image.tag` безпосередньо в ресурсі `Application` Argo CD (`write-back-method: argocd`), після чого Argo CD виконує Zero-Downtime Rolling Update подів у EKS і прокидає новий тег у змінну `APP_VERSION`.
