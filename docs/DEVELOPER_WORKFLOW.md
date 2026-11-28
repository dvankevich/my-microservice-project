# Інструкція для розробників: робота з гілками, перевірки та релізи

Цей посібник описує щоденний процес розробки, тестування та просування змін у репозиторії `my-microservice-project`.

---

## 1. Модель розгалуження та середовища

У проєкті використовуються три довгоживучі гілки (`dev`, `staging`, `main`), кожна з яких прив'язана до власного CI-пайплайну в Jenkins, окремої бази даних PostgreSQL, окремого S3-бакета для медіа та ізольованого namespace у кластері EKS:

| Гілка Git | Джоба Jenkins | Тег образу в ECR | Namespace в EKS | Публічний URL | Режим Django та ресурси |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`feature/*`** | *(не запускається)* | — | Локально (`docker-compose`) | `http://localhost:8000` | Локальний PostgreSQL у Docker |
| **`dev`** | `django-wagtail-ci-dev` | `dev-<BUILD>` | `wagtail-dev` | `https://django-app-dev.dvankevich.pp.ua` | `DEBUG=True`, 1 репліка, БД `wagtail_dev`, бакет `wagtail-media-lesson5-dev` |
| **`staging`** | `django-wagtail-ci-staging` | `staging-<BUILD>` | `wagtail-staging` | `https://django-app-staging.dvankevich.pp.ua` | `DEBUG=False`, 1 репліка, БД `wagtail_staging`, бакет `wagtail-media-lesson5-staging` |
| **`main`** | `django-wagtail-ci` | `<BUILD>` та `latest` | `wagtail` | `https://django-app.dvankevich.pp.ua` | `DEBUG=False`, 2–6 реплік (HPA) на виділених нодах `prod`, БД `wagtail`, бакет `wagtail-media-lesson5` |

> **Важливо про Helm-чарт (`charts/django-app/`):** Усі три застосунки в Argo CD (`django-app`, `django-app-dev`, `django-app-staging`) рендерять шаблони Helm-чарту з гілки **`main`**. Зміни в коді Python (`Django/`) підхоплюються одразу при пуші у відповідну гілку (`dev` або `staging`), а зміни в шаблонах Kubernetes (`charts/django-app/templates/*.yaml`) або `values-*.yaml` застосовуються в кластері після злиття в `main`.

---

## 2. Локальна перевірка безпеки перед комітом

Оскільки в Jenkins працюють автоматичні перевірки **SAST**, **Gitleaks** та **Trivy IaC**, рекомендується проганяти їх локально перед відправкою коду в GitHub, щоб не чекати завершення білду в разі дрібної помилки.

### Встановлення інструментів (одноразово)

```bash
pip install bandit semgrep
# На macOS (через Homebrew):
brew install gitleaks trivy
```

### Команди перевірки перед `git push`

```bash
# 1. Перевірка Python-коду (Bandit)
bandit -r Django/ -c Django/pyproject.toml --severity-level medium --confidence-level medium

# 2. Перевірка правил Django, Wagtail та Dockerfile (Semgrep)
semgrep scan \
  --config p/python \
  --config p/django \
  --config p/dockerfile \
  --exclude "Django/mysite/settings/dev.py" \
  --severity ERROR \
  Django/

# 3. Перевірка комітів на випадкові секрети (Gitleaks)
gitleaks detect --source . --config .gitleaks.toml --verbose

# 4. Перевірка Helm, Terraform та Dockerfile (Trivy IaC)
trivy config \
  --ignorefile .trivyignore \
  --skip-dirs .terraform \
  --helm-set createSecrets=false \
  --severity HIGH,CRITICAL \
  .
```

---

## 3. Покроковий процес роботи над задачею

### Крок 1. Створення `feature`-гілки від `dev`

Ніколи не ведіть розробку напряму в `main` або `staging`. Завжди відгалужуйтеся від актуальної гілки `dev`:

```bash
git checkout dev
git pull origin dev
git checkout -b feature/my-new-feature
```

Для локальної розробки та прогону міграцій використовуйте Docker Compose:

```bash
cd Django
docker compose up --build
```

### Крок 2. Перевірка на стенді `dev`

Коли фіча готова і локальні тести пройдені, злийте її в гілку `dev` та відправте в GitHub:

```bash
git checkout dev
git pull origin dev
git merge feature/my-new-feature
git push origin dev
```

**Що відбувається автоматично:**
1. GitHub надсилає webhook у Jenkins і запускає **`django-wagtail-ci-dev`**.
2. Після успішного проходження SAST та Gitleaks/Trivy Kaniko публікує образ `lesson-5-ecr:dev-<N>`.
3. Протягом 1–2 хвилин Argo CD Image Updater оновлює `django-app-dev`, а `entrypoint.sh` автоматично застосовує міграції в базі `wagtail_dev`.
4. Перевірте роботу змін на **`https://django-app-dev.dvankevich.pp.ua`**.

### Крок 3. Просування змін у `staging` (передрелізна перевірка)

Коли зміни перевірені на `dev` і готові до тестування в умовах, максимально наближених до продакшну (`DEBUG=False`, реальний `ALLOWED_HOSTS` та `CSRF_TRUSTED_ORIGINS`):

```bash
git checkout staging
git pull origin staging
git merge dev
git push origin staging
```

**Що відбувається автоматично:**
1. Jenkins запускає **`django-wagtail-ci-staging`** і пушить тег `lesson-5-ecr:staging-<N>`.
2. Argo CD розгортає нову версію у namespace `wagtail-staging` (`https://django-app-staging.dvankevich.pp.ua`).
3. Переконайтеся, що статичні файли, завантаження медіа в S3 та форми авторизації (CSRF) працюють без помилок.

### Крок 4. Реліз у продакшн (`main`)

Після підтвердження працездатності на `staging` виконайте реліз у `main`:

```bash
git checkout main
git pull origin main
git merge staging
git push origin main
```

**Що відбувається автоматично:**
1. Jenkins запускає **`django-wagtail-ci`**, збирає образ із тегами `lesson-5-ecr:<N>` та `lesson-5-ecr:latest`.
2. Argo CD Image Updater оновлює `django-app` у namespace `wagtail`.
3. Kubernetes виконує Zero-Downtime Rolling Update на виділених вузлах `prod` (`https://django-app.dvankevich.pp.ua`).
4. Перевірте статус синхронізації в Argo CD (`https://argocd.dvankevich.pp.ua`) та метрики навантаження в Grafana (`https://grafana.dvankevich.pp.ua`).

---

## 4. Правила безпеки та корисні поради

### Робота з секретами та змінними оточення
* **Ніколи не комітьте файли `secrets.yaml`** (`charts/django-app/secrets.yaml`, `modules/jenkins/secrets.yaml`). Використовуйте лише шаблони `*.secrets.yaml.example`.
* **Не додавайте паролі або ключі в `ENV` у `Django/Dockerfile`:** змінні `ENV` зберігаються в метаданих Docker-образу і блокуються правилом Trivy `AVD-DS-0031` (`CRITICAL`). Якщо значення потрібне лише під час збірки (як для `collectstatic`), передавайте його одноразово перед командою `RUN`:
  ```dockerfile
  RUN SECRET_KEY="build-only-dummy-key" python manage.py collectstatic --noinput --clear
  ```

### Коли використовувати `[skip ci]` у повідомленні коміту
Якщо ви змінюєте **виключно документацію** (`README.md`, `docs/*.md`), додайте `[skip ci]` у повідомлення коміту, щоб не запускати повний цикл збірки образу:

```bash
git commit -m "docs: update API usage notes [skip ci]"
```

> **Увага:** Ніколи не ставте `[skip ci]`, якщо коміт містить зміни в `Django/`, `scripts/ci/`, `charts/`, `modules/`, `.gitleaks.toml` або `.trivyignore` — інакше перевірки безпеки та оновлення образу будуть пропущені.

### Що робити, якщо білд у Jenkins упав
1. Відкрийте білд у Jenkins (`https://jenkins.dvankevich.pp.ua`) та подивіться, на якій саме стадії зупинилося виконання.
2. Завантажте відповідний JSON-звіт із розділу **Build Artifacts**:
   * `bandit-report.json` / `semgrep-report.json` — вказують точний файл і рядок коду з потенційною вразливістю в Python/Django/Dockerfile.
   * `gitleaks-report.json` — показує коміт і рядок, де знайдено секрет. Якщо це хибне спрацювання на тестовому ключі, додайте шлях у `.gitleaks.toml`; якщо це реальний токен — негайно відкличте (revoke) його в сервісі та перевипустіть новий.
   * `trivy-iac-report.json` — описує помилку конфігурації в Terraform, Helm або `Dockerfile` із посиланням на документацію `https://avd.aquasec.com/...`.