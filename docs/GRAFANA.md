# Working with Grafana in the project (`my-microservice-project`)

> **Language:** English is the canonical version of this guide. Ukrainian: [uk/GRAFANA.md](uk/GRAFANA.md).

This guide describes the architecture, access, data source setup, import of ready-made dashboards, and creation of custom visualizations in **Grafana** for our EKS cluster in `eu-central-1`. The code defines two `t3.small` groups: `general` with `desired_size = 4` and `prod` with `desired_size = 2`. Cluster Autoscaler can change the live node count within min/max.

---

## 1. How Grafana is deployed in the infrastructure

Grafana is integrated directly into the Terraform module **`./modules/monitoring`** (`monitoring.tf` + `grafana-values.yaml`) and runs in the `monitoring` namespace:

* **HTTPS access and TLS:** traffic to `https://grafana.dvankevich.pp.ua` is routed through Multi-AZ `ingress-nginx` with an automatically issued Let's Encrypt certificate (`ClusterIssuer: letsencrypt-prod`, secret `grafana-tls`). A permanent `kubectl port-forward` is not required.
* **Persistent storage (`ebs-gp3`):** a `2Gi` volume is attached (`/var/lib/grafana`) that stores the SQLite database (`grafana.db`) with all imported dashboards, settings, and changed passwords.
* **Credential management:** on the first `terraform apply`, the resource `random_password.grafana_admin` generates a password and stores it in the Kubernetes Secret `grafana-admin-secret`. On later `helm upgrade` runs or redeploys the password **does not change**, because it is fixed in Terraform State (`S3`) and in `grafana.db` on the EBS volume.
* **Prometheus preconfigured:** via `datasources.yaml`, Grafana automatically adds the **`Prometheus (main)`** data source at the internal address `http://prometheus-server.monitoring.svc.cluster.local`.
* **Resource budget for `t3.small`:** `requests: 50m CPU / 128Mi RAM`, `limits: 250m CPU / 256Mi RAM`.

---

## 2. Signing in to the web UI and checking the Prometheus data source

### Step 1. Get the administrator password

Run this command in the terminal (or take it from `terraform output -raw grafana_admin_password_command`):

```bash
kubectl get secret -n monitoring grafana-admin-secret \
  -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

### Step 2. Sign in to Grafana

1. Open **`https://grafana.dvankevich.pp.ua`**.
2. Enter the username **`admin`** and the password you obtained.
3. *(Optional)* In the profile menu (top right → **Profile → Change password**) set your own password — it is stored on the `ebs-gp3` EBS volume.

### Step 3. Check the connection to Prometheus

1. In the left menu open **Connections → Data sources** (or **Administration → Data sources**).
2. Click **`Prometheus (main)`** (marked as `default`).
3. Make sure **Connection → Prometheus server URL** is set to:
   ```text
   http://prometheus-server.monitoring.svc.cluster.local
   ```
4. Scroll to the bottom of the page and click **Save & test** — a green message **`Successfully queried the Prometheus API`** should appear.

---

## 3. Importing ready-made dashboards from Grafana.com

The fastest way to get a full picture of the EC2 nodes and Kubernetes pods is to import dashboards tested by the community.

### How to import a dashboard

1. In the top right (or in the left menu **Dashboards**) click **`+` → Import dashboard**.
2. Enter the numeric **dashboard ID** in the *Import via grafana.com* field and click **Load**.
3. In the data source field select **`Prometheus (main)`**.
4. Click **Import** and save the dashboard (the floppy-disk icon in the top menu).

### Recommended dashboards for our cluster

| Dashboard ID | Name | What it shows in our project |
| :--- | :--- | :--- |
| **`1860`** | **Node Exporter Full** | Detailed system metrics of the `t3.small` nodes in `eu-central-1a/b/c`: CPU load, used/available RAM, EBS volume IOPS, network traffic. The `node-exporter` DaemonSet runs on both `general` and `prod`. |
| **`15757`** | **Kubernetes / Views / Global** | Overall view of the EKS cluster (`v1.37`): total CPU/RAM consumption, number of running pods, nodes, and network packets. |
| **`15760`** | **Kubernetes / Views / Pods** | Convenient filtering by namespace (`wagtail`, `jenkins`, `argocd`, `monitoring`, `ingress-nginx`) showing restarts, CPU, and RAM of each pod. |

---

## 4. Creating custom panels (PromQL for EKS and `t3.small`)

To add a custom panel: open **Dashboards → New → New dashboard → Add visualization**, select **`Prometheus (main)`**, switch the query editor to **Code** mode (on the right), and paste the PromQL query you need.

### Metric specifics in our AWS EKS cluster

* **Cumulative CPU counters:** `container_cpu_usage_seconds_total` grows continuously from the moment the container starts, so it must always be passed to `rate(...[5m])` and pause containers must be filtered out (`container!=""`).
* **EC2 specifics (`t3.small`):** AWS EC2 virtual machines have no hardware temperature sensors (`node_hwmon_temp_celsius` returns no data), and the instance-type label (`eks_amazonaws_com_capacityType`) is on the `kube_node_labels` metric, not in cAdvisor metrics.

### Ready PromQL queries for our services

1. **CPU usage by Django pods (`namespace="wagtail"`, in vCPU cores):**
   ```promql
   sum by (pod) (rate(container_cpu_usage_seconds_total{namespace="wagtail", container!=""}[5m]))
   ```
   *Chart type:* **Time series**, unit (*Unit*): `Misc → short` (or `cores`).

2. **Actual RAM usage by Django pods (in MiB):**
   ```promql
   sum by (pod) (container_memory_working_set_bytes{namespace="wagtail", container!=""}) / 1024 / 1024
   ```
   *Unit:* `Data → mebibytes (MiB)`. Shows how close usage is to the `400 MiB` limit set in `charts/django-app/values.yaml`.

3. **Pod limit on `t3.small` nodes (maximum 11 pods per node):**
   ```promql
   count by (node) (kube_pod_info{node!=""})
   ```
   *Chart type:* **Bar gauge** or **Stat**. If a node approaches `10–11`, the scheduler cannot place new HPA or Kaniko pods on it.

4. **RAM actually used on each EC2 node (in MiB):**
   ```promql
   (node_memory_MemTotal_bytes - node_memory_MemAvailable_bytes) / 1024 / 1024
   ```

5. **Reserved memory (`requests.memory`) per node (in MiB):**
   ```promql
   sum by (node) (kube_pod_container_resource_requests{resource="memory"}) / 1024 / 1024
   ```

6. **Peak RAM usage during Jenkins Kaniko builds (in MiB):**
   ```promql
   sum by (pod, container) (container_memory_working_set_bytes{namespace="jenkins", container!=""}) / 1024 / 1024
   ```

---

## 5. Saving custom dashboards in Git (Backup)

Although dashboards are stored on the `ebs-gp3` EBS volume, a full cluster deletion (`terraform destroy`) deletes the disk. To keep a custom dashboard in the repository:

1. Open the dashboard you created in Grafana and click **Share → Export** (the export icon in the top bar).
2. Turn on **Export for sharing externally** (so the dashboard is not bound to the internal data source UID) and click **Save to file**.
3. Save the JSON file in the `docs/dashboards/` directory and commit it in Git with `[skip ci]`.
