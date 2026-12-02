# Посібник із тестування навантаження, HPA та перевірки високої доступності (`django-app`)

> **Мова:** це копія українською. Основна версія англійською: [../LOAD_TESTING.md](../LOAD_TESTING.md).

Цей документ описує, як перевірити поведінку **Horizontal Pod Autoscaler (HPA)** і стійкість **високої доступності (HA) / самовідновлення** для Deployment `django-app-django` на Amazon EKS, разом із записаними результатами тестів.

Налаштування HPA нижче збігаються з `charts/django-app/values.yaml` для продакшн-неймспейсу `wagtail`. Dev і staging запускають одну репліку з вимкненим HPA. Термінальні стенограми від 20 листопада 2026 року все ще показують под `django-app-postgres` у кластері. Це навантаження більше не розгортається: `postgres.enabled` дорівнює `false`, а застосунок використовує інстанс Amazon RDS `wagtail-db`.

## Конфігурація HPA та пороги масштабування

Helm-чарт `charts/django-app` описує ресурс HPA `autoscaling/v2` (`django-app-django-hpa`) з такими параметрами:

* **Цільовий Deployment:** `django-app-django`
* **Мінімум реплік (`minReplicas`):** `2`
* **Максимум реплік (`maxReplicas`):** `6`
* **Цільове використання CPU:** `70%`
* **CPU request пода:** `100m` (`0.1` vCPU) — масштабування вгору спрацьовує, коли середнє використання CPU по подах перевищує **`70m`** (`70%` від `100m`).
* **CPU limit пода:** `400m` (`0.4` vCPU)
* **Вікно стабілізації масштабування вниз:** `300s` (5 хвилин за замовчуванням у Kubernetes, щоб кількість реплік не коливалася).

## Команди моніторингу

Перед тестом відкрийте окреме вікно термінала, щоб у реальному часі бачити метрики HPA, розміщення на вузлах і події життєвого циклу подів:

```bash
# Дивитися цілі HPA, кількість реплік і статуси подів кожні 2–10 секунд
watch -n 2 kubectl get hpa,pods -n wagtail

# Перевірити розподіл подів по вузлах і зонах доступності
kubectl get pods -n wagtail -o wide

# Живе споживання CPU і пам'яті на под (потрібен metrics-server)
kubectl top pods -n wagtail

# Детальні рішення HPA про масштабування та події
kubectl describe hpa django-app-django-hpa -n wagtail
```

## Сценарії перевірки та тестування навантаження

### Сценарій 1: Генератор HTTP-навантаження всередині кластера (`busybox`)

Безперервно надсилає внутрішні HTTP-запити на DNS-ім'я Service `django-app-django`, не проходячи через публічний ingress. У продакшені цей Service має тип `LoadBalancer` і все одно має cluster IP, тож ім'я резолвиться всередині кластера. Dev і staging ставлять Service у `ClusterIP`.

```bash
kubectl run load-generator --rm -it --image=busybox:1.36 --restart=Never -n wagtail -- \
  /bin/sh -c "while true; do wget -q -O- http://django-app-django > /dev/null; done"
```

Натисніть `Ctrl+C`, щоб зупинити тест; `--rm` автоматично видаляє тимчасовий под `load-generator`.

### Сценарій 2: Зовнішнє тестування HTTPS-навантаження (`hey`)

Генерує зовнішній паралельний HTTPS-трафік через продакшн-шлях ingress (`Internet -> спільний ingress ELB -> ingress-nginx (TLS) -> Service django-app-django -> поди Django`). У продакшені є ще окремий LoadBalancer Service на порту 80. Цей сценарій б'є в хост ingress, а не в той LoadBalancer.

```bash
hey -z 3m -c 30 https://django-app.dvankevich.pp.ua/
```

* `-z 3m`: Запускає бенчмарк на 3 хвилини (достатньо, щоб побачити масштабування HPA вгору і стабілізацію).
* `-c 30`: Тримає 30 паралельних робочих з'єднань.

### Сценарій 3: Розподіл по кількох вузлах і самовідновлення (`High Availability`)

Перевіряє, що репліки `django-app-django` заплановані на окремі робочі вузли / зони доступності і що контролер ReplicaSet автоматично замінює завершений под без переривання сервісу:

```bash
# 1. Перевірити розміщення на вузлах у підмережах/AZ
kubectl get pods -n wagtail -o wide

# 2. Зімітувати несподіване падіння пода, видаливши одну активну репліку Django
kubectl delete pod <django-pod-name> -n wagtail
```

---

## Записані результати тесту навантаження (сценарій 1 — `busybox` у кластері)

* **Дата:** 20 листопада 2026
* **Кластер:** `eks-cluster-demo` (`eu-central-1`, 2x `t3.small` робочі вузли)
* **Неймспейс:** `wagtail`

### Зведена шкала часу (сценарій 1)

| Етап | Час | Використання CPU (`ціль: 70%`) | Бажані / активні репліки | Спостереження |
| ----- | ----- | ----- | ----- | ----- |
| **1. Базовий стан** | `19:53:38` | `1% / 70%` | `2` | Простій на `minReplicas: 2`. |
| **2. Стрибок навантаження** | `19:55:18` | `92% / 70%` | `2 -> 3+` | `load-generator` працює `41s`; CPU перевищує `70%`, HPA починає масштабування вгору (створено `24dwz`). |
| **3. Тривале навантаження** | `19:56:33` | `57% / 70%` | `4` | HPA масштабується до `4` подів (`24dwz`, `cddjz`, `lbg46`, `vcflh`), і середнє CPU на под падає до `57%`. |
| **4. Навантаження зупинено** | `19:58:24` | `18% / 70%` | `4` | `load-generator` видалено; CPU падає до `18%`, репліки лишаються на `4` протягом 5-хвилинного вікна стабілізації. |
| **5. Масштабування вниз** | `20:05:26` | `1% / 70%` | `2` | Після завершення стабілізації HPA зупиняє зайві поди і повертається до `minReplicas: 2`. |

### Детальні виводи консолі (сценарій 1)

#### 1. Початковий стан (базовий)

Два поди `django-app-django` працюють із мінімальним використанням CPU (`1%`):

```text
Every 10,0s: kubectl get hpa,pods -n wagtail                                 v14: Fri Nov 20 19:53:38 2026

NAME                                                        REFERENCE                      TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
horizontalpodautoscaler.autoscaling/django-app-django-hpa   Deployment/django-app-django   cpu: 1%/70%   2         6         2          22h

NAME                                       READY   STATUS    RESTARTS   AGE
pod/django-app-django-9d4964c78-cddjz      1/1     Running   0          53m
pod/django-app-django-9d4964c78-vcflh      1/1     Running   0          14m
pod/django-app-postgres-8578df859b-tbcrl   1/1     Running   0          5h12m
```

#### 2. Під активним навантаженням (запущено масштабування вгору)

Через 41 секунду після старту `load-generator` середнє CPU зростає до `92%` (поріг `> 70%`), і HPA починає масштабування вгору (`pod/django-app-django-9d4964c78-24dwz` заплановано і працює):

```text
Every 10,0s: kubectl get hpa,pods -n wagtail                                 v14: Fri Nov 20 19:55:18 2026

NAME                                                        REFERENCE                      TARGETS        MINPODS   MAXPODS   REPLICAS   AGE
horizontalpodautoscaler.autoscaling/django-app-django-hpa   Deployment/django-app-django   cpu: 92%/70%   2         6         2          22h

NAME                                       READY   STATUS    RESTARTS   AGE
pod/django-app-django-9d4964c78-24dwz      1/1     Running   0          15s
pod/django-app-django-9d4964c78-cddjz      1/1     Running   0          54m
pod/django-app-django-9d4964c78-vcflh      1/1     Running   0          16m
pod/django-app-postgres-8578df859b-tbcrl   1/1     Running   0          5h14m
pod/load-generator                         1/1     Running   0          41s
```

#### 3. Тривале навантаження стабілізувалося на 4 репліках

Коли трафік обробляють `4` репліки, середнє використання CPU падає до `57%` (`< 70%`), і кількість реплік стабілізується без подальшого зайвого масштабування:

```text
Every 10,0s: kubectl get hpa,pods -n wagtail                                 v14: Fri Nov 20 19:56:33 2026

NAME                                                        REFERENCE                      TARGETS        MINPODS   MAXPODS   REPLICAS   AGE
horizontalpodautoscaler.autoscaling/django-app-django-hpa   Deployment/django-app-django   cpu: 57%/70%   2         6         4          22h

NAME                                       READY   STATUS    RESTARTS   AGE
pod/django-app-django-9d4964c78-24dwz      1/1     Running   0          89s
pod/django-app-django-9d4964c78-cddjz      1/1     Running   0          55m
pod/django-app-django-9d4964c78-lbg46      1/1     Running   0          74s
pod/django-app-django-9d4964c78-vcflh      1/1     Running   0          17m
pod/django-app-postgres-8578df859b-tbcrl   1/1     Running   0          5h15m
pod/load-generator                         1/1     Running   0          115s
```

#### 4. Одразу після зупинки навантаження (вікно стабілізації)

Після завершення `load-generator` (`Ctrl+C`) використання CPU падає до `18%`. Усі `4` репліки лишаються активними, поки Kubernetes чекає 5-хвилинний період охолодження масштабування вниз:

```text
Every 10,0s: kubectl get hpa,pods -n wagtail                                 v14: Fri Nov 20 19:58:24 2026

NAME                                                        REFERENCE                      TARGETS        MINPODS   MAXPODS   REPLICAS   AGE
horizontalpodautoscaler.autoscaling/django-app-django-hpa   Deployment/django-app-django   cpu: 18%/70%   2         6         4          22h

NAME                                       READY   STATUS    RESTARTS   AGE
pod/django-app-django-9d4964c78-24dwz      1/1     Running   0          3m20s
pod/django-app-django-9d4964c78-cddjz      1/1     Running   0          57m
pod/django-app-django-9d4964c78-lbg46      1/1     Running   0          3m5s
pod/django-app-django-9d4964c78-vcflh      1/1     Running   0          19m
pod/django-app-postgres-8578df859b-tbcrl   1/1     Running   0          5h17m
```

#### 5. Масштабування вниз після стабілізації

Приблизно через 7 хвилин після зняття навантаження HPA зменшує Deployment назад до `minReplicas: 2` (`cpu: 1%/70%`):

```text
Every 10,0s: kubectl get hpa,pods -n wagtail                                 v14: Fri Nov 20 20:05:26 2026

NAME                                                        REFERENCE                      TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
horizontalpodautoscaler.autoscaling/django-app-django-hpa   Deployment/django-app-django   cpu: 1%/70%   2         6         2          22h

NAME                                       READY   STATUS    RESTARTS   AGE
pod/django-app-django-9d4964c78-cddjz      1/1     Running   0          64m
pod/django-app-django-9d4964c78-vcflh      1/1     Running   0          26m
pod/django-app-postgres-8578df859b-tbcrl   1/1     Running   0          5h24m
```

---

## Записані результати тесту навантаження (сценарій 2 — зовнішній HTTPS через `hey`)

* **Дата:** 20 листопада 2026
* **Кластер:** `eks-cluster-demo` (`eu-central-1`, 2x `t3.small` робочі вузли)
* **Цільовий ендпоінт:** `https://django-app.dvankevich.pp.ua/` (через AWS ELB + `ingress-nginx` + TLS Let's Encrypt)
* **Команда:** `hey -z 3m -c 30 https://django-app.dvankevich.pp.ua/`

### Зведена шкала часу (сценарій 2)

| Етап | Час | Використання CPU (`ціль: 70%`) | Активні поди Django | Спостереження |
| ----- | ----- | ----- | ----- | ----- |
| **1. Базовий стан** | `20:12:39` | `1% / 70%` | `2` | Простій перед зовнішнім тестом (`cddjz`, `vcflh`). |
| **2. Стрибок навантаження** | `20:13:40` | `115% / 70%` | `4` | CPU злітає до `115%`; HPA масштабує з `2` до `4` подів (додано `6c9vf` і `kdwg2`). |
| **3. Тривале навантаження** | `20:14:28` | `60% / 70%` | `4` | `4` поди приймають 30 паралельних HTTPS-з'єднань за середнього CPU `60%` (`< 70%`). |
| **4. Навантаження зупинено** | `20:16:41` | `1% / 70%` | `4` | Бенчмарк завершується (`181.9s`); CPU падає до `1%`, `4` поди утримуються під час охолодження стабілізації. |
| **5. Масштабування вниз** | `20:21:03` | `1% / 70%` | `2` | Зайві поди (`6c9vf`, `kdwg2`) завершено; Deployment повертається до `minReplicas: 2`. |

### Підсумок HTTP-бенчмарку (`hey`)

| Метрика | Значення | Примітки |
| ----- | ----- | ----- |
| **Усього запитів** | `2,311` | Завершено за `181.90s` (`~3 хвилини`) |
| **Частка успіху (HTTP 200)** | `100%` (`2,311 / 2,311`) | **Нуль помилок `502`/`503`/`504`** під час живого масштабування подів |
| **Пропускна здатність** | `12.71 req/s` | Утримувалася на `30` паралельних з'єднаннях |
| **Передано даних** | `15.69 MB` (`6,790 B/req`) | Повна HTML-відповідь через HTTPS |
| **Найшвидша / середня затримка** | `0.11s` / `2.35s` | Включає TLS handshake + Django + запит PostgreSQL |
| **Затримка p50 / p95 / p99** | `1.01s` / `7.89s` / `8.50s` | Хвостова затримка відображає початкове насичення черги до масштабування вгору |

#### Сирий вивід `hey`

```text
Summary:
  Total:	181.8955 secs
  Slowest:	8.9953 secs
  Fastest:	0.1099 secs
  Average:	2.3496 secs
  Requests/sec:	12.7051
  
  Total data:	15691690 bytes
  Size/request:	6790 bytes

Response time histogram:
  0.110 [1]	|
  0.998 [1129]	|■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■
  1.887 [377]	|■■■■■■■■■■■■■
  2.775 [102]	|■■■■
  3.664 [209]	|■■■■■■■
  4.553 [62]	|■■
  5.441 [37]	|■
  6.330 [10]	|
  7.218 [91]	|■■■
  8.107 [235]	|■■■■■■■■
  8.995 [58]	|■■


Latency distribution:
  10% in 0.3170 secs
  25% in 0.5069 secs
  50% in 1.0092 secs
  75% in 3.3832 secs
  90% in 7.5036 secs
  95% in 7.8949 secs
  99% in 8.5015 secs

Details (average, fastest, slowest):
  DNS+dialup:	0.0083 secs, 0.1099 secs, 8.9953 secs
  DNS-lookup:	0.0037 secs, 0.0000 secs, 0.2906 secs
  req write:	0.0001 secs, 0.0000 secs, 0.0006 secs
  resp wait:	2.3407 secs, 0.1095 secs, 8.9951 secs
  resp read:	0.0005 secs, 0.0000 secs, 0.0148 secs

Status code distribution:
  [200]	2311 responses
```

### Детальні виводи консолі (сценарій 2)

#### 1. Перед зовнішнім навантаженням (базовий стан)

```text
Every 10,0s: kubectl get hpa,pods -n wagtail                                 v14: Fri Nov 20 20:12:39 2026

NAME                                                        REFERENCE                      TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
horizontalpodautoscaler.autoscaling/django-app-django-hpa   Deployment/django-app-django   cpu: 1%/70%   2         6         2          23h

NAME                                       READY   STATUS    RESTARTS   AGE
pod/django-app-django-9d4964c78-cddjz      1/1     Running   0          72m
pod/django-app-django-9d4964c78-vcflh      1/1     Running   0          33m
pod/django-app-postgres-8578df859b-tbcrl   1/1     Running   0          5h31m
```

#### 2. Під зовнішнім навантаженням (стрибок CPU до 115%, масштаб до 4 подів)

```text
Every 10,0s: kubectl get hpa,pods -n wagtail                                 v14: Fri Nov 20 20:13:40 2026

NAME                                                        REFERENCE                      TARGETS         MINPODS   MAXPODS   REPLICAS   AGE
horizontalpodautoscaler.autoscaling/django-app-django-hpa   Deployment/django-app-django   cpu: 115%/70%   2         6         4          23h

NAME                                       READY   STATUS    RESTARTS   AGE
pod/django-app-django-9d4964c78-6c9vf      1/1     Running   0          20s
pod/django-app-django-9d4964c78-cddjz      1/1     Running   0          73m
pod/django-app-django-9d4964c78-kdwg2      1/1     Running   0          20s
pod/django-app-django-9d4964c78-vcflh      1/1     Running   0          34m
pod/django-app-postgres-8578df859b-tbcrl   1/1     Running   0          5h32m
```

#### 3. Тривале зовнішнє навантаження (CPU стабілізувався на 60%)

```text
Every 10,0s: kubectl get hpa,pods -n wagtail                                 v14: Fri Nov 20 20:14:28 2026

NAME                                                        REFERENCE                      TARGETS        MINPODS   MAXPODS   REPLICAS   AGE
horizontalpodautoscaler.autoscaling/django-app-django-hpa   Deployment/django-app-django   cpu: 60%/70%   2         6         4          23h

NAME                                       READY   STATUS    RESTARTS   AGE
pod/django-app-django-9d4964c78-6c9vf      1/1     Running   0          68s
pod/django-app-django-9d4964c78-cddjz      1/1     Running   0          73m
pod/django-app-django-9d4964c78-kdwg2      1/1     Running   0          68s
pod/django-app-django-9d4964c78-vcflh      1/1     Running   0          35m
pod/django-app-postgres-8578df859b-tbcrl   1/1     Running   0          5h33m
```

#### 4. Одразу після зупинки зовнішнього навантаження

```text
Every 10,0s: kubectl get hpa,pods -n wagtail                                 v14: Fri Nov 20 20:16:41 2026

NAME                                                        REFERENCE                      TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
horizontalpodautoscaler.autoscaling/django-app-django-hpa   Deployment/django-app-django   cpu: 1%/70%   2         6         4          23h

NAME                                       READY   STATUS    RESTARTS   AGE
pod/django-app-django-9d4964c78-6c9vf      1/1     Running   0          3m21s
pod/django-app-django-9d4964c78-cddjz      1/1     Running   0          76m
pod/django-app-django-9d4964c78-kdwg2      1/1     Running   0          3m21s
pod/django-app-django-9d4964c78-vcflh      1/1     Running   0          37m
pod/django-app-postgres-8578df859b-tbcrl   1/1     Running   0          5h35m
```

#### 5. Масштабування вниз після стабілізації

Зайві поди (`6c9vf` і `kdwg2`) завершуються, коли спливає вікно стабілізації, і активне навантаження повертається до `2` подів:

```text
Every 10,0s: kubectl get hpa,pods -n wagtail                                 v14: Fri Nov 20 20:21:03 2026

NAME                                                        REFERENCE                      TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
horizontalpodautoscaler.autoscaling/django-app-django-hpa   Deployment/django-app-django   cpu: 1%/70%   2         6         4          23h

NAME                                       READY   STATUS    RESTARTS   AGE
pod/django-app-django-9d4964c78-cddjz      1/1     Running   0          80m
pod/django-app-django-9d4964c78-vcflh      1/1     Running   0          42m
pod/django-app-postgres-8578df859b-tbcrl   1/1     Running   0          5h40m
```

---

## Записані результати тесту стійкості (сценарій 3 — висока доступність і самовідновлення)

* **Дата:** 20 листопада 2026
* **Кластер:** `eks-cluster-demo` (`eu-central-1`, розгортання Multi-AZ у `eu-central-1a` і `eu-central-1b`)

### Зведені результати (сценарій 3)

| Перевірка | Результат | Деталі |
| ----- | ----- | ----- |
| **Розміщення вузлів Multi-AZ** | **Пройдено** | Активні репліки Django (`cddjz` і `vcflh`) заплановані на окремі робочі вузли в різних зонах доступності (`10.0.2.0/24` і `10.0.1.0/24`). |
| **Самовідновлення пода** | **Пройдено** | Після видалення `django-app-django-9d4964c78-vcflh` Kubernetes запланував заміну `django-app-django-9d4964c78-h4j7h` (`1/1 Running` протягом `17s`), зберігши `REPLICAS: 2` без простою. |

### Детальні виводи консолі (сценарій 3)

#### 1. Розподіл подів по кількох вузлах / кількох AZ

`kubectl get pods -n wagtail -o wide` підтверджує, що дві базові репліки Django розподілені по обох робочих вузлах (`ip-10-0-2-95` у `eu-central-1b` і `ip-10-0-1-228` у `eu-central-1a`):

```text
kubectl get pods -n wagtail -o wide
NAME                                   READY   STATUS    RESTARTS   AGE     IP           NODE                                          NOMINATED NODE   READINESS GATES
django-app-django-9d4964c78-cddjz      1/1     Running   0          84m     10.0.2.170   ip-10-0-2-95.eu-central-1.compute.internal    <none>           <none>
django-app-django-9d4964c78-vcflh      1/1     Running   0          46m     10.0.1.69    ip-10-0-1-228.eu-central-1.compute.internal   <none>           <none>
django-app-postgres-8578df859b-tbcrl   1/1     Running   0          5h44m   10.0.1.150   ip-10-0-1-228.eu-central-1.compute.internal   <none>           <none>
```

#### 2. Стан перед завершенням пода (`20:26:02`)

```text
Every 10,0s: kubectl get hpa,pods -n wagtail                                 v14: Fri Nov 20 20:26:02 2026

NAME                                                        REFERENCE                      TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
horizontalpodautoscaler.autoscaling/django-app-django-hpa   Deployment/django-app-django   cpu: 1%/70%   2         6         2          23h

NAME                                       READY   STATUS    RESTARTS   AGE
pod/django-app-django-9d4964c78-cddjz      1/1     Running   0          85m
pod/django-app-django-9d4964c78-vcflh      1/1     Running   0          47m
pod/django-app-postgres-8578df859b-tbcrl   1/1     Running   0          5h45m
```

#### 3. Автоматичне відновлення пода (`20:27:28`)

Після ручного завершення `pod/django-app-django-9d4964c78-vcflh` контролер ReplicaSet одразу створює заміну `pod/django-app-django-9d4964c78-h4j7h` (`1/1 Running`, `AGE: 17s`):

```text
Every 10,0s: kubectl get hpa,pods -n wagtail                                 v14: Fri Nov 20 20:27:28 2026

NAME                                                        REFERENCE                      TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
horizontalpodautoscaler.autoscaling/django-app-django-hpa   Deployment/django-app-django   cpu: 1%/70%   2         6         2          23h

NAME                                       READY   STATUS    RESTARTS   AGE
pod/django-app-django-9d4964c78-cddjz      1/1     Running   0          86m
pod/django-app-django-9d4964c78-h4j7h      1/1     Running   0          17s
pod/django-app-postgres-8578df859b-tbcrl   1/1     Running   0          5h46m
```
