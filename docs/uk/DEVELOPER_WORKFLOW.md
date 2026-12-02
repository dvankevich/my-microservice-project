# Інструкція для розробників: робота з гілками, перевірки та релізи

> **Мова:** це копія українською. Основна версія англійською: [../DEVELOPER_WORKFLOW.md](../DEVELOPER_WORKFLOW.md).

Цей посібник описує щоденний процес розробки, тестування та просування змін у репозиторії `my-microservice-project`.

---

## 1. Модель розгалуження та середовища

У проєкті використовуються три довгоживучі гілки (`dev`, `staging`, `main`), кожна з яких прив'язана до власного CI-пайплайну в Jenkins, окремої бази даних PostgreSQL, окремого S3-бакета для медіа та ізольованого namespace у кластері EKS:

| Гілка Git | Джоба Jenkins | Тег образу в ECR | Namespace в EKS | Публічний URL | Режим Django, перевірки та ресурси |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`feature/*`** | *(не запускається)* | — | Локально (`manage.py runserver`) | `http://127.0.0.1:8000` | PostgreSQL у Docker, налаштування `mysite.settings.dev`. Див. `Django/LOCAL-RUN.md`. |
| **`dev`** | `django-wagtail-ci-dev` | `dev-<BUILD>` | `wagtail-dev` | `https://django-app-dev.dvankevich.pp.ua` | `DEBUG=True`, 1 репліка, БД `wagtail_dev`, бакет `wagtail-media-lesson5-dev`. За замовчуванням швидкий CI; повні скани + DAST за маркером `[with scans]`. |
| **`staging`** | `django-wagtail-ci-staging` | `staging-<BUILD>` | `wagtail-staging` | `https://django-app-staging.dvankevich.pp.ua` | `DEBUG=False`, 1 репліка, БД `wagtail_staging`, бакет `wagtail-media-lesson5-staging`. Повний SAST, Trivy Image та OWASP ZAP DAST завжди. |
| **`main`** | `django-wagtail-ci` | `<BUILD>` та `latest` | `wagtail` | `https://django-app.dvankevich.pp.ua` | `DEBUG=False`, 2–6 реплік (HPA) на виділених нодах `prod`, БД `wagtail`, бакет `wagtail-media-lesson5`. Повний SAST та Trivy Image завжди (без DAST). |

Локальна розробка через `python manage.py runserver` відкривається на `http://127.0.0.1:8000`. Файл `Django/docker-compose.yml` — це інший стек: nginx публікує порт 80, тож той сайт є на `http://localhost/`. Контейнер `web` назовні порт 8000 не відкриває і використовує `mysite.settings.docker`.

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
  --exclude "Django/mysite/settings/test.py" \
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

1. GitHub надсилає webhook у Jenkins і запускає **`django-wagtail-ci-dev`** у швидкому режимі (~2–2.5 хв плюс юніт-тести): виконуються `Bandit`, `Gitleaks`, `Trivy IaC`, `manage.py test` у контейнері `sast` і збірка образу через `Kaniko` (`lesson-5-ecr:dev-<N>`). Падіння тестів зупиняє білд до пушу образу.
2. Протягом 1–2 хвилин Argo CD Image Updater оновлює `django-app-dev`, а `entrypoint.sh` автоматично застосовує міграції в базі `wagtail_dev`.
3. Перевірте роботу змін на **`https://django-app-dev.dvankevich.pp.ua`** (та за потреби поточний тег розгорнутого образу на `/readyz/`).

**Запуск повного циклу перевірок безпеки на `dev` перед релізом:**
Якщо ви додали нові залежності у `requirements.txt`, змінили `Dockerfile`, налаштування безпеки чи публічні маршрути, перед злиттям у `staging` запустіть повний цикл сканування (`Semgrep` + `Trivy Image` + `OWASP ZAP DAST`), додавши `[with scans]` у повідомлення коміту:

```bash
git commit -m "feat(pages): add new landing block [with scans]"
git push origin dev

```

### Крок 3. Просування змін у `staging` (передрелізна перевірка)

Коли зміни перевірені на `dev` і готові до тестування в умовах, максимально наближених до продакшну (`DEBUG=False`, реальний `ALLOWED_HOSTS` та `CSRF_TRUSTED_ORIGINS`):

```bash
git checkout staging
git pull origin staging
git merge dev
git push origin staging

```

**Що відбувається автоматично:**

1. Jenkins запускає **`django-wagtail-ci-staging`** із **повним набором перевірок безпеки** (без потреби в `[with scans]`): `Bandit`, `Semgrep`, `Gitleaks`, `Trivy IaC`, юніт-тести Django/Wagtail, `Kaniko` (`lesson-5-ecr:staging-<N>`), `Trivy Image Scan`.
2. Після оновлення поду у `wagtail-staging` (перевіряється через `/readyz/`) Jenkins автоматично проводить динамічне сканування **OWASP ZAP** проти **`https://django-app-staging.dvankevich.pp.ua`**.
3. Переконайтеся, що статичні файли (WhiteNoise), завантаження медіа в S3 та форми авторизації (CSRF) працюють без помилок, а звіт `zap-report.html` у Jenkins не містить критичних попереджень.

### Крок 4. Реліз у продакшн (`main`)

Після підтвердження працездатності на `staging` виконайте реліз у `main`:

```bash
git checkout main
git pull origin main
git merge staging
git push origin main

```

**Що відбувається автоматично:**

1. Jenkins запускає **`django-wagtail-ci`**, виконує статичні перевірки, юніт-тести Django/Wagtail та `Trivy Image Scan`, і публікує образ із тегами `lesson-5-ecr:<N>` та `lesson-5-ecr:latest` (етап DAST на `main` пропускається, щоб не навантажувати та не павучити продакшн-середовище).
2. Argo CD Image Updater оновлює `django-app` у namespace `wagtail`.
3. Kubernetes виконує Zero-Downtime Rolling Update на виділених вузлах `prod` (`https://django-app.dvankevich.pp.ua`).
4. Перевірте статус синхронізації в Argo CD (`https://argocd.dvankevich.pp.ua`) та метрики навантаження в Grafana (`https://grafana.dvankevich.pp.ua`).

---

## 4. Правила безпеки та корисні поради

### Робота з секретами та змінними оточення

* **Ніколи не комітьте файли `secrets.yaml**` (`charts/django-app/secrets.yaml`, `modules/jenkins/secrets.yaml`). Використовуйте лише шаблони `*.secrets.yaml.example`.
* **Не додавайте паролі або ключі в `ENV` у `Django/Dockerfile`:** змінні `ENV` зберігаються в метаданих Docker-образу і блокуються правилом Trivy `AVD-DS-0031` (`CRITICAL`). Якщо значення потрібне лише під час збірки (як для `collectstatic`), передавайте його одноразово перед командою `RUN`:
```dockerfile
RUN SECRET_KEY="build-only-dummy-key" \
    POSTGRES_DB=build \
    POSTGRES_USER=build \
    POSTGRES_PASSWORD=build \
    POSTGRES_HOST=localhost \
    ALLOWED_HOSTS="*" \
    python manage.py collectstatic --noinput --clear

```



### Керування пайплайном через маркери комітів (`[skip ci]` та `[with scans]`)

* **`[skip ci]`** — для автоматичного запуску з webhook пропускає збірку образу та перевірки коду. Маркер має стояти в темі коміту. Ручний **Build Now** пайплайн усе одно виконує. Використовуйте **лише** тоді, коли коміт змінює виключно документацію (`README.md`, `docs/*.md`):
```bash
git commit -m "docs: update CI security pipeline documentation [skip ci]"

```


> **Увага:** Ніколи не ставте `[skip ci]`, якщо коміт містить зміни в `Django/`, `scripts/ci/`, `charts/`, `modules/`, `.gitleaks.toml`, `.trivyignore` або `.zap/rules.tsv`.


* **`[with scans]`** — на гілці `dev` вмикає важкі перевірки (`Semgrep`, `Trivy Image Scan` та `OWASP ZAP DAST`). На `staging` Semgrep, Trivy Image і DAST і так увімкнені. На `main` Semgrep і Trivy Image і так увімкнені, а DAST не запускається ніколи: маркер його на проді не вмикає.
* **Редагування `.zap/rules.tsv`:** колонки в цьому файлі (`id`, `action`, `description`) мають бути розділені виключно символом табуляції (`\t`), інакше парсер OWASP ZAP завершить стадію DAST із кодом помилки `3`.

### Що робити, якщо білд у Jenkins упав

1. Відкрийте білд у Jenkins (`https://jenkins.dvankevich.pp.ua`) та подивіться, на якій саме стадії зупинилося виконання.
2. Завантажте відповідний звіт із розділу **Build Artifacts**:
* `bandit-report.json` / `semgrep-report.json` — вказують точний файл і рядок коду з потенційною вразливістю в Python/Django/Dockerfile.
* `gitleaks-report.json` — показує коміт і рядок, де знайдено секрет. Якщо це хибне спрацювання на тестовому ключі, додайте шлях у `.gitleaks.toml`; якщо це реальний токен — негайно відкличте (revoke) його в сервісі та перевипустіть новий.
* `trivy-iac-report.json` — описує помилку конфігурації в Terraform, Helm або `Dockerfile` із посиланням на документацію `https://avd.aquasec.com/...`.
* `trivy-image-report.json` — містить список виправних вразливостей у пакетах ОС або Python-залежностях зібраного Docker-образу.
* `zap-report.html` / `zap-report.json` — звіти динамічного сканування OWASP ZAP із переліком знайдених зауважень (`WARN` / `FAIL`) та URL-адрес, на яких вони зафіксовані. Якщо DAST упав через таймаут очікування версії на `/readyz/`, перевірте статус синхронізації відповідного `Application` в Argo CD.
