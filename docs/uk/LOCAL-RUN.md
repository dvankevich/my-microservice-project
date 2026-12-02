# Локальне середовище розробки (Wagtail + PostgreSQL)

> **Мова:** це копія українською. Основна версія англійською: [../../Django/LOCAL-RUN.md](../../Django/LOCAL-RUN.md).

Цей документ описує, як запустити проєкт локально для розробки.

## Вимоги

- Python 3.12+ (образ проєкту використовує Python 3.13; Django 6.1 не підтримує 3.11)
- Docker (для запуску PostgreSQL)
- `pip` і `venv`

## 1. Запуск PostgreSQL у Docker

```bash
docker run -d \
  --name wagtail-postgres \
  -e POSTGRES_DB=wagtail \
  -e POSTGRES_USER=wagtail \
  -e POSTGRES_PASSWORD=wagtail \
  -p 5432:5432 \
  -v wagtail_postgres_data:/var/lib/postgresql/data \
  postgres:16-alpine
```

Перевірка статусу:

```bash
docker ps
docker logs wagtail-postgres
```

Зупинка / запуск контейнера:

```bash
docker stop wagtail-postgres
docker start wagtail-postgres
```

## 2. Створення віртуального середовища та встановлення залежностей

```bash
# У корені проєкту (де лежить manage.py)
python3 -m venv .venv
source .venv/bin/activate          # Linux / macOS
# .venv\Scripts\activate           # Windows

pip install -r requirements.txt
```

## 3. Налаштування змінних середовища

Створіть файл `.env` у корені проєкту (поруч із `manage.py`):

```env
POSTGRES_DB=wagtail
POSTGRES_USER=wagtail
POSTGRES_PASSWORD=wagtail
POSTGRES_HOST=localhost
POSTGRES_PORT=5432

DEBUG=True
SECRET_KEY=your-secret-key-here

# Необов'язково. Не задавайте, щоб лишити зображення і документи в ./media
# AWS_STORAGE_BUCKET_NAME=wagtail-media-lesson5
# AWS_S3_REGION_NAME=eu-central-1
```

## 4. Налаштування бази даних

`mysite/settings/dev.py` уже читає PostgreSQL зі змінних середовища вище. `django.contrib.postgres` уже є в `INSTALLED_APPS` у `mysite/settings/base.py`. Wagtail використовує його для полів повнотекстового пошуку PostgreSQL, коли рушій бази — PostgreSQL. Не додавайте цей застосунок вдруге.

## 5. Застосування міграцій і створення суперкористувача

```bash
python manage.py migrate
python manage.py createsuperuser
```

## 6. Запуск сервера розробки

```bash
python manage.py runserver
```

- Сайт: http://127.0.0.1:8000
- Адмінка Wagtail: http://127.0.0.1:8000/admin/

## Корисні команди

```bash
# Створити нові міграції після змін моделей
python manage.py makemigrations

# Застосувати міграції
python manage.py migrate

# Зібрати статичні файли (за потреби)
python manage.py collectstatic
```

## Юніт-тести

Тести застосунку використовують SQLite через `mysite.settings.test` і не потребують контейнера PostgreSQL. З каталогу, де лежить `manage.py`:

```bash
DJANGO_SETTINGS_MODULE=mysite.settings.test .venv/bin/python manage.py test home search mysite
```

Передавайте ці мітки явно. Django шукає тести з поточного каталогу, а в `.venv` є сторонні файли `test*.py`.

## Зупинка

```bash
# Зупинити Django (Ctrl+C у терміналі)
# Зупинити Postgres
docker stop wagtail-postgres
```
