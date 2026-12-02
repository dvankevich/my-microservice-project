# Розгортання

> **Мова:** це копія українською. Основна версія англійською: [../../Django/DEPLOYMENTS.md](../../Django/DEPLOYMENTS.md).

Цей документ описує, як запустити проєкт Wagtail локально, в одному контейнері Docker і через Docker Compose.

## Локальна розробка (без Docker)

Повні інструкції — у [LOCAL-RUN.md](LOCAL-RUN.md).

Коротко:

```bash
# Запустити контейнер PostgreSQL
docker run -d \
  --name wagtail-postgres \
  -e POSTGRES_DB=wagtail \
  -e POSTGRES_USER=wagtail \
  -e POSTGRES_PASSWORD=wagtail \
  -p 5432:5432 \
  -v wagtail_postgres_data:/var/lib/postgresql/data \
  postgres:16-alpine

# Створити віртуальне середовище і встановити залежності
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt

# Налаштувати .env і settings (див. LOCAL-RUN.md)
# django.contrib.postgres уже є в INSTALLED_APPS у base.py

python manage.py migrate
python manage.py createsuperuser
python manage.py runserver
```

---

## Один контейнер Docker

Один образ використовується для всіх оточень (dev, staging, production).  
Конфігурація задається змінними середовища та `mysite.settings.docker`.

Міграції виконуються автоматично під час старту контейнера через `entrypoint.sh`.

### Збірка образу

```bash
docker build -t mysite-wagtail .
```

### Запуск контейнера

```bash
docker run -d \
  --name wagtail-app \
  --add-host=host.docker.internal:host-gateway \
  -p 8000:8000 \
  -e SECRET_KEY="your-secret-key" \
  -e DEBUG=True \
  -e ALLOWED_HOSTS="*" \
  -e POSTGRES_DB=wagtail \
  -e POSTGRES_USER=wagtail \
  -e POSTGRES_PASSWORD=wagtail \
  -e POSTGRES_HOST=host.docker.internal \
  -e POSTGRES_PORT=5432 \
  -v $(pwd)/media:/app/media \
  mysite-wagtail
```

### Створення суперкористувача (лише перший раз)

```bash
docker exec -it wagtail-app python manage.py createsuperuser
```

### Виправлення прав на медіа

```bash
docker exec wagtail-app id
sudo chown -R 1000:1000 media/
sudo chmod -R 755 media/
docker restart wagtail-app
```

---

## Docker Compose

Усі сервіси (web, db, nginx) описані в `docker-compose.yml`.

Міграції виконуються автоматично під час старту контейнера через `entrypoint.sh`.

### Запуск стека

```bash
# Створити файл .env, якщо його ще немає
echo 'SECRET_KEY=your-secret-key-here' > .env

# Зібрати і запустити
docker compose up --build -d
```

### Створення суперкористувача (лише перший раз)

```bash
docker compose exec web python manage.py createsuperuser
```

### Виправлення прав на медіа (за потреби)

```bash
docker compose exec -u root web chown -R wagtail:wagtail /app/media
docker compose restart web
```

### Корисні команди

```bash
# Переглянути логи
docker compose logs -f web

# Зупинити
docker compose down

# Зупинити і видалити томи
docker compose down -v

# Перезібрати після змін коду
docker compose up --build -d
```

### Сервіси

| Сервіс | Опис               | Порт |
|---------|--------------------|------|
| web     | Wagtail / Gunicorn | 8000 |
| db      | PostgreSQL         | 5432 |
| nginx   | Зворотний проксі   | 80   |

Сайт доступний за адресою http://localhost (через Nginx).

---

## Змінні середовища

| Змінна            | Опис           | Приклад                        |
|---------------------|-----------------------|--------------------------------|
| `SECRET_KEY`        | Секретний ключ Django     | `your-secret-key`              |
| `DEBUG`             | Режим налагодження            | `True` / `False`               |
| `ALLOWED_HOSTS`     | Хости через кому | `*` або `example.com`           |
| `POSTGRES_DB`       | Ім'я бази         | `wagtail`                      |
| `POSTGRES_USER`     | Користувач бази         | `wagtail`                      |
| `POSTGRES_PASSWORD` | Пароль бази     | `wagtail`                      |
| `POSTGRES_HOST`     | Хост бази         | `db` або `host.docker.internal` |
| `POSTGRES_PORT`     | Порт бази         | `5432`                         |
| `AWS_STORAGE_BUCKET_NAME` | Бакет S3 для зображень і документів. Порожнє значення лишає файли на локальному диску | `wagtail-media-lesson5` |
| `AWS_S3_REGION_NAME` | Регіон бакета | `eu-central-1` |
| `AWS_S3_CUSTOM_DOMAIN` | Публічний хост у URL медіа. Порожнє значення збирає `<bucket>.s3.<region>.amazonaws.com` | |
| `AWS_QUERYSTRING_AUTH` | `True` додає до URL медіа підписи з обмеженим терміном дії | `False` |

### Примітки

- Той самий образ використовується для dev, staging і production.
- Між оточеннями відрізняються лише змінні середовища.
- На EKS зображення і документи йдуть у медіа-бакет оточення. Продакшн використовує `wagtail-media-lesson5` у неймспейсі `wagtail`. Dev — `wagtail-media-lesson5-dev` у `wagtail-dev`. Staging — `wagtail-media-lesson5-staging` у `wagtail-staging`. Поди пишуть через IRSA (`ServiceAccount: django`). Прямі URL об'єктів публічні. Статичні CSS і JavaScript лишаються в образі.
- Юніт-тести ці бакети не використовують. З каталогу `Django/`: `DJANGO_SETTINGS_MODULE=mysite.settings.test python manage.py test home search mysite`.
- Локальний Docker зберігає том `media_data`. Файли потрапляють у S3, лише коли задано `AWS_STORAGE_BUCKET_NAME`. Тоді для локальних завантажень потрібні облікові дані AWS в оточенні (`aws configure` або `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`). Не кладіть ці ключі в Helm-чарт.
- Один раз скопіюйте наявні локальні медіа з каталогу Django:

  ```bash
  aws s3 sync media/ s3://wagtail-media-lesson5/
  ```

- Міграції виконуються автоматично під час старту контейнера через `entrypoint.sh`.
- Суперкористувача потрібно створити вручну один раз.
