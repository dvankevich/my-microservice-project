# Практичний посібник з інтерфейсу Prometheus і PromQL

> **Мова:** це копія українською. Основна версія англійською: [../PROMETHEUS_PROMQL.md](../PROMETHEUS_PROMQL.md).

Цей посібник пояснює, як орієнтуватися у вебінтерфейсі Prometheus, переглядати цілі Kubernetes Service Discovery і виконувати корисні запити PromQL для цього кластера (`eks-cluster-demo`, робочі вузли `t3.small` і неймспейси `wagtail`, `jenkins`, `argocd`, `ingress-nginx` та `monitoring`).

---

## 1. Доступ до вебінтерфейсу Prometheus

Prometheus розгорнуто як внутрішній сервіс `ClusterIP` у неймспейсі `monitoring`. Запустіть локальний тунель port-forward з кореня репозиторію:

```bash
$(terraform output -raw prometheus_port_forward_command)
# Еквівалентна команда:
# kubectl port-forward -n monitoring svc/prometheus-server 9090:80
```

Відкрийте **`http://localhost:9090`** у браузері.

---

## 2. Ключові розділи інтерфейсу Prometheus

### A. `Status → Target health` (перше місце для перевірки)

Показує кожен HTTP-ендпоінт метрик, який Prometheus активно збирає, згрупований за іменем `job`:

* **State (`UP` / `DOWN` / `UNKNOWN`)**: Підтверджує, чи останній збір вдався (`HTTP 200`).
* **Endpoint і мітки**: Показує IP/порт цілі та прикріплені метадані (`instance`, `job`, `node`, `namespace`, `pod`).
* **Last Scrape і Scrape Duration**: Допомагає помітити повільні експортери або мережеві таймаути.

**Типові активні job у цьому кластері:**

| Job | Джерело | Що збирає |
| :--- | :--- | :--- |
| `kubernetes-apiservers` | Панель керування EKS (`https://10.0.x.x:443/metrics`) | Затримка запитів API, частота помилок, метрики etcd/controller |
| `kubernetes-nodes` | Проксі Kubelet API на кожному вузлі EC2 | Стан kubelet на вузлі, кількість подів, статистика томів (`t3.small`, `eu-central-1a/b/c`, `role="general"` або `role="production"`) |
| `kubernetes-nodes-cadvisor` | cAdvisor, вбудований у Kubelet | CPU контейнера, working set пам'яті, файлова система та мережевий I/O для кожного пода |
| `kubernetes-service-endpoints` | Service з анотацією `prometheus.io/scrape: "true"` | `kube-state-metrics`, `prometheus-node-exporter` і власні анотовані Service |
| `kubernetes-pods` | Поди з анотацією `prometheus.io/scrape: "true"` | Метрики рівня застосунку, які поди віддають напряму (наприклад, Django `/metrics`) |

### B. `Status → Service discovery`

Показує всі ресурси Kubernetes, знайдені через `kubernetes_sd_config`, **до** того, як правила relabeling і фільтрації вирішать, чи збирати з них метрики:

* **Discovered Labels (`_meta_kubernetes_*`)**: Сирі метадані з API Kubernetes, наприклад `_meta_kubernetes_namespace="wagtail"`, `_meta_kubernetes_pod_label_app="django-app-django"` і `_meta_kubernetes_pod_annotation_prometheus_io_scrape`.
* **Target Labels**: Кінцеві мітки, які лишаються на часових рядах після виконання `relabel_configs`.
* **Підказка для діагностики**: Якщо ви додаєте `prometheus.io/scrape: "true"` до Pod або Service, а ціль не з'являється в **Target health**, відкрийте **Service discovery → `kubernetes-pods`**, щоб перевірити, чи Prometheus бачить под, і як було перемарковано його анотації.

### C. `Graph` і `Table` (перегляд запитів)

* **Вкладка `Table`**: Обчислює **instant vector** на одну позначку часу — найкраще для поточного стану кластера (наприклад, поточна RAM на под, кількість подів на вузол, перезапуски контейнерів).
* **Вкладка `Graph`**: Будує **range vector** у часі (наприклад, `15m`, `1h`, `6h`) — найкраще, щоб побачити сплески CPU під час навантажувальних тестів (`tests/run-tests.sh`) або збірок образів Kaniko.

### D. `Status → TSDB Status` і `Runtime & Build Information`

* Показує загальну кількість активних часових рядів, обсяг пам'яті head block і використання диска на томі `5Gi` `ebs-gp3` (`retention: 3d`).

---

## 3. Корисні запити PromQL для цього проєкту

### A. Ємність вузлів EKS і обмеження `t3.small`

Кожен робочий вузол `t3.small` має **2 GiB RAM** і вміщує щонайбільше **11 подів на вузол** (ліміт ENI AWS VPC CNI). Terraform запитує 4 вузли в групі `general` і 2 у групі `prod` з taint. Cluster Autoscaler може змінити живу кількість у межах min/max. Ці запити показують ті вузли, які зараз працюють:

1. **Використання пам'яті (%) на робочий вузол:**
   ```promql
   100 * (1 - (node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes))
   ```

2. **Доступна RAM (у MiB) на робочий вузол:**
   ```promql
   node_memory_MemAvailable_bytes / 1024 / 1024
   ```

3. **Використання CPU (%) на робочий вузол (середнє за 5 хвилин):**
   ```promql
   100 - (avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[5m])) * 100)
   ```

4. **Заплановані поди на вузол проти ліміту ENI `t3.small` у 11 подів:**
   ```promql
   count by (node) (kube_pod_info{node!=""})
   ```
   *(Якщо на якомусь вузлі кількість наближається до `10` або `11`, нові поди — наприклад, тимчасові агенти Jenkins Kaniko або репліки від масштабування HPA — можуть чекати в `Pending`.)*

5. **Використання диска PersistentVolume (EBS `ebs-gp3`) (%) для Jenkins (`10Gi`) і Prometheus (`5Gi`):**
   ```promql
   100 * (
     kubelet_volume_stats_used_bytes{namespace=~"jenkins|monitoring"}
     /
     kubelet_volume_stats_capacity_bytes{namespace=~"jenkins|monitoring"}
   )
   ```

---

### B. Застосунок Django / Wagtail (`namespace="wagtail"`)

1. **Фактичне використання пам'яті (MiB) на под Django проти ліміту `400Mi`:**
   ```promql
   sum by (pod) (
     container_memory_working_set_bytes{namespace="wagtail", container="django"}
   ) / 1024 / 1024
   ```

2. **Використання CPU (%) відносно запиту `100m` (індикатор масштабування HPA):**
   HPA масштабує `django-app-django`, коли середнє CPU перевищує **70%** запиту `100m` (`0.1` ядра):
   ```promql
   100 * (
     sum by (pod) (rate(container_cpu_usage_seconds_total{namespace="wagtail", container="django"}[2m]))
     / 0.1
   )
   ```

3. **Поточні та бажані репліки HPA в часі (запускайте в `Graph` під час `tests/run-tests.sh`):**
   ```promql
   kube_horizontalpodautoscaler_status_current_replicas{namespace="wagtail"}
   ```
   ```promql
   kube_horizontalpodautoscaler_status_desired_replicas{namespace="wagtail"}
   ```

4. **Розподіл подів по вузлах (перевірка `topologySpreadConstraints`):**
   ```promql
   count by (node) (kube_pod_info{namespace="wagtail", created_by_kind="ReplicaSet"})
   ```

---

### C. Jenkins CI та Argo CD GitOps (`jenkins` і `argocd`)

1. **Використання пам'яті (MiB) контролером Jenkins і CI-агентом:**
   Контейнер Kaniko має ліміт `1450Mi`, контейнер `sast` — ліміт `1150Mi`. Контейнера `git` немає. Побудуйте цей запит у `Graph` під час CI-збірки, щоб побачити пікове споживання пам'яті:
   ```promql
   sum by (pod, container) (
     container_memory_working_set_bytes{namespace="jenkins", container=~"jenkins|jnlp|sast|sec-scan|kaniko|dast"}
   ) / 1024 / 1024
   ```

2. **Використання пам'яті (MiB) компонентами Argo CD:**
   ```promql
   sum by (pod, container) (
     container_memory_working_set_bytes{namespace="argocd", container!=""}
   ) / 1024 / 1024
   ```

3. **Мережевий трафік (прийом / передача, KB/s) для `ingress-nginx-controller`:**
   ```promql
   sum by (pod) (
     rate(container_network_receive_bytes_total{namespace="ingress-nginx"}[5m])
   ) / 1024
   ```

---

### D. Стан кластера, перезапуски та діагностика помилок

1. **Перезапуски контейнерів за останню годину в неймспейсах проєкту:**
   ```promql
   increase(
     kube_pod_container_status_restarts_total{namespace=~"wagtail|jenkins|argocd|monitoring|ingress-nginx"}[1h]
   ) > 0
   ```

2. **Контейнери, завершені через нестачу пам'яті (`OOMKilled`):**
   ```promql
   kube_pod_container_status_last_terminated_reason{
     namespace=~"wagtail|jenkins|argocd|monitoring|ingress-nginx",
     reason="OOMKilled"
   } == 1
   ```

3. **Поди, які зараз застрягли у фазі `Pending`, `Failed` або `Unknown`:**
   ```promql
   kube_pod_status_phase{phase=~"Pending|Failed|Unknown"} == 1
   ```

4. **Нестача реплік Deployment (бажаних більше, ніж доступних):**
   ```promql
   kube_deployment_spec_replicas - kube_deployment_status_replicas_available > 0
   ```

---

## 4. Збір власних метрик застосунку та зовнішніх цілей

### Варіант 1: Збір метрик застосунку Django (`/metrics`)

Helm-чарт `charts/django-app` уже підтримує `podAnnotations` у `templates/deployment.yaml`:

1. Додайте `django-prometheus` до `Django/requirements.txt` і налаштуйте його middleware та маршрут URL (`/metrics`) у `Django/mysite/`.
2. Увімкніть анотації Prometheus для подів у `charts/django-app/values.yaml`:
   ```yaml
   podAnnotations:
     prometheus.io/scrape: "true"
     prometheus.io/port: "8000"
     prometheus.io/path: "/metrics"
   ```
3. Після синхронізації Argo CD Prometheus автоматично знаходить кожен под `django-app-django` у **Target health → `kubernetes-pods`** і збирає затримку HTTP-запитів, коди стану (`2xx`/`4xx`/`5xx`) і метрики запитів до бази.

### Варіант 2: Реєстрація зовнішніх цілей через `monitoring-extras`

Щоб збирати метрики із зовнішнього експортера (наприклад, експортера PostgreSQL або власного сервісу, доступного всередині VPC), додайте запис до `modules/monitoring/charts/values.yaml` і виконайте `terraform apply -target=module.monitoring`:

```yaml
customTargets:
  - name: postgres-exporter
    ip: 10.0.4.15
    port: 9187
    metricsPath: /metrics
```

Це створює headless `Service` і об'єкт `Endpoints` у `monitoring` з `prometheus.io/scrape: "true"`, які Prometheus підхоплює автоматично через `kubernetes-service-endpoints`.
