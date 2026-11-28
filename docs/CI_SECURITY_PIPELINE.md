# Архітектура CI/CD та DevSecOps пайплайну

Цей документ описує будову, етапи виконання, безпекові бар'єри (Security Gates) та механізм GitOps-доставки для застосунку Django/Wagtail у кластері Amazon EKS.

---

## 1. Загальна схема роботи пайплайну

Пайплайн побудований за принципом **Shift-Left Security** та **Commit-free GitOps**:
1. Усі перевірки коду, секретів та конфігурацій інфраструктури виконуються **до** збірки Docker-образу. Якщо виявлено критичну проблему, пайплайн зупиняється, не витрачаючи ресурси вузлів на Kaniko і не завантажуючи вразливий образ в Amazon ECR.
2. Jenkins **ніколи не робить комітів у Git** для оновлення тегів образу. Доставкою нових версій у кластер керує **Argo CD Image Updater**.

```mermaid
flowchart TD
    Push(["git push у GitHub<br/>(dev / staging / main)"]) --> Webhook["GitHub Webhook<br/>POST /github-webhook/"]
    Webhook --> Jenkins["Jenkins Controller<br/>(jenkins-0 у namespace jenkins)"]

    Jenkins -->|"Створює Pod-агент<br/>(Django/jenkins-agent.yaml)"| Stage1["Stage 1: Verify Environment<br/>Перевірка гілки, Job, [skip ci]"]

    Stage1 --> Stage2["Stage 2: SAST (scripts/ci/sast.sh)<br/>Контейнер sast: Bandit + Semgrep"]
    Stage2 -->|"PASS"| Stage3["Stage 3: Secret & IaC Scan (scripts/ci/sec-scan.sh)<br/>Контейнер sec-scan: Gitleaks + Trivy 0.76.2"]
    Stage2 -.->|"FAIL / ALWAYS"| Reports["Архівація JSON-звітів<br/>у Jenkins Build Artifacts"]
    Stage3 -.->|"FAIL / ALWAYS"| Reports

    Stage3 -->|"PASS"| Stage4["Stage 4: Build & Push (scripts/ci/build-push.sh)<br/>Контейнер kaniko + IRSA"]
    Stage4 -->|"Push тегів:<br/>dev-N / staging-N / N + latest"| ECR[("Amazon ECR<br/>lesson-5-ecr")]

    ECR -->|"Полінг щохвилини<br/>(newest-build)"| IU["Argo CD Image Updater<br/>(namespace argocd)"]
    IU -->|"Оновлює параметр image.tag<br/>(write-back-method: argocd)"| Argo["Argo CD Application"]
    Argo -->|"Rolling Update"| EKS["EKS Workloads<br/>wagtail-dev / wagtail-staging / wagtail"]
```

---

## 2. Структура файлів пайплайну

Щоб уникнути громіздкого коду в `Jenkinsfile` і забезпечити можливість локального запуску перевірок, конфігурація розділена на окремі файли:

| Файл | Призначення |
| :--- | :--- |
| `Django/Jenkinsfile` | Декларативний опис стадій, правил запуску, перевірки гілок та архівації артефактів. |
| `Django/jenkins-agent.yaml` | Маніфест тимчасового Kubernetes Pod-агента з лімітами ресурсів під вузли `t3.small` та правилом `podAntiAffinity` (щоб агент не запускався на тій самій ноді, де працює `jenkins-0`). |
| `scripts/ci/sast.sh` | POSIX-сумісний скрипт статичного аналізу коду (Bandit + Semgrep). |
| `scripts/ci/sec-scan.sh` | POSIX-сумісний скрипт пошуку секретів (Gitleaks) та перевірки інфраструктури (Trivy IaC). |
| `scripts/ci/build-push.sh` | POSIX-сумісний скрипт збірки образу через Kaniko та відправки в Amazon ECR. |
| `Django/pyproject.toml` | Конфігурація Bandit (виключення директорій `migrations`, `venv` та локального `settings/dev.py`). |
| `.gitleaks.toml` | Правила винятків Gitleaks для шаблонів `*.secrets.yaml.example` та локальних заглушок у `dev.py`. |
| `.trivyignore` | Задокументовані архітектурні винятки Trivy IaC (наприклад, публічний доступ до EKS API чи безкоштовне шифрування SSE-S3 замість платних KMS CMK). |

---

## 3. Контейнери Pod-агента (`Django/jenkins-agent.yaml`)

Для кожного білду Jenkins піднімає окремий Pod із сервісним акаунтом `jenkins-sa` (який має IAM-роль через IRSA для запису в ECR) та чотирма контейнерами:

1. **`jnlp`** — стандартний агент зв'язку з контролером Jenkins (`requests: 100m CPU / 128Mi RAM`, `limits: 300m CPU / 256Mi RAM`).
2. **`sast`** (`python:3.13-slim-trixie`) — середовище для запуску Python-аналізаторів (`requests: 100m / 256Mi`, `limits: 500m / 768Mi`).
3. **`sec-scan`** (`public.ecr.aws/docker/library/alpine:3.21`) — легкий базовий образ, у який скрипт підвантажує бінарники `gitleaks v8.21.2` та `trivy v0.76.2` (`requests: 100m / 192Mi`, `limits: 500m / 512Mi`).
4. **`kaniko`** (`gcr.io/kaniko-project/executor:v1.23.2-debug`) — збирач Docker-образів у userspace без привілейованого Docker-демона (`requests: 200m / 350Mi`, `limits: 1000m / 1450Mi`).

---

## 4. Детальний опис стадій

### Stage 1: `Verify Environment`
* Визначає актуальну гілку (`GIT_BRANCH` або через `git rev-parse`) і нормалізує її назву (`dev`, `staging`, `main`).
* Звіряє гілку з назвою джоби Jenkins (`JOB_NAME`), щоб запобігти випадковому деплою коду з `dev` у `main`:
  * `django-wagtail-ci` ↔ `main` → формує тег `<BUILD_NUMBER>` та оновлює `:latest` (`PUSH_LATEST=true`).
  * `django-wagtail-ci-staging` ↔ `staging` → формує тег `staging-<BUILD_NUMBER>` (`PUSH_LATEST=false`).
  * `django-wagtail-ci-dev` ↔ `dev` → формує тег `dev-<BUILD_NUMBER>` (`PUSH_LATEST=false`).
* Перевіряє, чи містить повідомлення останнього коміту маркер `[skip ci]` (для автоматичних запусків по webhook). Якщо так — білд завершується зі статусом `NOT_BUILT` і пропускає наступні стадії.

### Stage 2: `SAST (Bandit & Semgrep)` (`scripts/ci/sast.sh`)
Виконується у контейнері `sast`:
* **Bandit** аналізує AST-дерево Python-коду в директорії `Django/` згідно з налаштуваннями `Django/pyproject.toml`. Блокує збірку при знахідках рівня `MEDIUM` і вище (наприклад, небезпечні виклики `subprocess`, `eval`, слабке хешування, захардкоджені паролі).
* **Semgrep** перевіряє проєкт за наборами правил `p/python`, `p/django` та `p/dockerfile`. Блокує збірку при помилках рівня `ERROR` (XSS у шаблонах Wagtail/Django, SQL-ін'єкції в `.raw()`, небезпечні інструкції `Dockerfile`).
* **Артефакти:** зберігає `bandit-report.json` та `semgrep-report.json` у розділі **Build Artifacts** незалежно від результату стадії.

### Stage 3: `Secret & IaC Scan (Gitleaks & Trivy)` (`scripts/ci/sec-scan.sh`)
Виконується у контейнері `sec-scan`:
* **Gitleaks (`v8.21.2`)** сканує всю історію комітів Git-репозиторію на наявність API-ключів, токенів AWS/GitHub, приватних ключів та паролів, враховуючи винятки з `.gitleaks.toml`. Будь-який знайдений витік миттєво зупиняє пайплайн.
* **Trivy Config (`v0.76.2`)** перевіряє всі інфраструктурні маніфести в репозиторії: Terraform (`*.tf`), Helm-чарти (`charts/`, `modules/**/charts/` із передачею `--helm-set createSecrets=false` для коректного рендерингу шаблонів) та `Django/Dockerfile`.
  * Перший прохід формує повний звіт рівня `HIGH` та `CRITICAL` у файл `trivy-iac-report.json`.
  * Другий прохід блокує білд (`--exit-code 1`), якщо виявлено вразливості рівня `CRITICAL` (наприклад, передача паролів через `ENV` у `Dockerfile` або відкриття секретів у конфігураціях).
* **Артефакти:** зберігає `gitleaks-report.json` та `trivy-iac-report.json`.

### Stage 4: `Build & Push Docker Image to ECR` (`scripts/ci/build-push.sh`)
Виконується у контейнері `kaniko` лише після успішного проходження всіх попередніх етапів:
* Запускає `/kaniko/executor` із контекстом `${WORKSPACE}/Django`.
* Використовує прапорці `--snapshot-mode=redo --use-new-run --compressed-caching=false`, щоб вкластися в ліміт пам'яті `1450Mi` на вузлах `t3.small`.
* Авторизується в Amazon ECR автоматично через IAM-роль сервісного акаунта `jenkins-sa` (IRSA) і публікує зібраний образ.

---

## 5. Безперервна доставка (Argo CD Image Updater)

Після публікації образу в ECR вступає в дію GitOps-контур у namespace `argocd`:

1. **Argo CD Image Updater** опитує реєстр `lesson-5-ecr` щохвилини.
2. Кожен `ImageUpdater` налаштований на стратегію `newest-build` (сортування за часом створення образу в ECR) та власний регулярний вираз фільтрації тегів:
   * `django-app-dev-updater` → `regexp:^dev-[0-9]+$` → оновлює `django-app-dev` (`wagtail-dev`).
   * `django-app-staging-updater` → `regexp:^staging-[0-9]+$` → оновлює `django-app-staging` (`wagtail-staging`).
   * `django-app-updater` → `regexp:^[0-9]+$` → оновлює `django-app` (`wagtail`).
3. Виявивши новий тег, Image Updater змінює параметр `image.tag` безпосередньо в ресурсі `Application` Argo CD (`write-back-method: argocd`), після чого Argo CD виконує Zero-Downtime Rolling Update подів у EKS.