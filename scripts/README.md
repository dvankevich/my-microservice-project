# Managing the CI/CD stack (`cicd.sh`)

> **Language:** English is the canonical version of this guide. Ukrainian: [docs/uk/scripts-README.md](../docs/uk/scripts-README.md).

A script to quickly stop and start **Jenkins**, **Argo CD**, and **Argo CD Image Updater** in the EKS cluster without affecting the production application (`wagtail`). It frees pod slots and memory during periods when active development is not going on.

## Requirements

- `kubectl` installed, with a configured and active EKS cluster context.
- Permission to scale `Deployment` and `StatefulSet`, and to manage `CronJob`, in the `jenkins` and `argocd` namespaces.
- `APP_DOMAIN` for `start`. It is `terraform output -raw domain`. `stop`, `status`, and `help` do not need it.

## Usage

Make the script executable (once):

```bash
chmod +x scripts/cicd.sh
```

Run:

```bash
APP_DOMAIN=$(terraform output -raw domain) ./scripts/cicd.sh start
./scripts/cicd.sh status
```

| Command | Description |
| :--- | :--- |
| `start` | Starts Jenkins, Argo CD, and Image Updater and immediately refreshes the Amazon ECR access token. |
| `stop` | Scales Jenkins and Argo CD to `0` replicas and suspends the ECR token refresh `CronJob`. |
| `status` | Shows the current state of the EKS nodes and of pods in the `jenkins`, `argocd`, `wagtail`, `wagtail-dev`, and `wagtail-staging` namespaces. |
| `help` | Prints a short command reference (`-h`, `--help`). |

## How it behaves

- **Keeping data and production (`stop`):** instead of deleting resources with `terraform destroy`, the script sets the replica count to zero. The `ebs-gp3` disk for Jenkins (`10Gi`) and the `Application` objects in Argo CD stay untouched, and the application in `wagtail`, together with the HPA, keeps running normally.
- **A current Amazon ECR token (`start`):** because the ECR access password lasts 12 hours, on start the script unsuspends `cronjob/ecr-token-refresh` and immediately creates a one-off `Job` to refresh it.
- **Working with Cluster Autoscaler:** stopping CI/CD frees 6–7 pod slots, so after about 10 minutes the autoscaler can remove an idle `t3.small` node. On start the script allows a wait timeout of `300s` so that Cluster Autoscaler can bring up a new node if needed.

## Watching Cluster Autoscaler

To follow the cluster's reaction to starting or stopping CI/CD in real time, use the controller logs, its status `ConfigMap`, and node monitoring:

```bash
# 1. Cluster Autoscaler decision logs in real time
kubectl logs -n kube-system -l app.kubernetes.io/name=aws-cluster-autoscaler -f

# 2. Summary of the node group, min/max bounds, and removal candidates
kubectl get configmap cluster-autoscaler-status -n kube-system -o yaml

# 3. Watch EC2 nodes appear or disappear in the cluster
kubectl get nodes -w
```

### What to look for

- **Cluster scale-up (`Scale-Up`):** if after `./scripts/cicd.sh start` new pods lack slots (11 pods on a `t3.small`) or RAM and move to `Pending`, the logs show `Scale-up: setting group eks-general-... size to X`. A new EC2 node appearing and becoming `Ready` takes 2–4 minutes.
- **Wait before scale-down (`Scale-Down`):** after CI/CD is stopped or load drops, the autoscaler checks each node for safe removal (`Simulating node removal` → `Node may be removed`). Nodes with stateful pods on EBS (`jenkins`, `prometheus`, `grafana`) are left alone, and empty nodes start a timer `Node is unneeded ... duration="..."`.
- **Removing an extra node:** once the idle timer reaches the configured threshold (`10m`), the logs show `Scale-down: removing node ...` (provided the current node count is greater than `minSize` in `cluster-autoscaler-status`). System pods then move to other nodes, and the EC2 instance is stopped.

# Managing dev and staging (`dev-staging.sh`)

The script stops and starts the applications in `wagtail-dev` and `wagtail-staging` again. Production in `wagtail` is not changed. Ingress, certificates, secrets, and databases stay in place: stopping only removes the pods.

A plain `kubectl scale --replicas=0` is reverted by Argo CD immediately, because the Application has `selfHeal` and `replicas: 1` enabled. Therefore `stop` writes the Helm parameter `replicaCount=0` on the Application, and `start` removes that parameter so the chart returns one replica.

```bash
chmod +x scripts/dev-staging.sh
./scripts/dev-staging.sh stop
./scripts/dev-staging.sh stop dev
./scripts/dev-staging.sh start staging
./scripts/dev-staging.sh status
```

| Command | Description |
| :--- | :--- |
| `stop` | Scales dev and staging to 0 replicas. |
| `stop dev` / `stop staging` | Stops only one environment. |
| `start` | Restores one replica for dev and staging. |
| `start dev` / `start staging` | Starts only one environment. |
| `status` | Shows the production, dev, and staging Deployments and whether a `replicaCount` override is set. |

# Pausing the whole cluster (`cluster-pause.sh`)

`cicd.sh` and `dev-staging.sh` stop only part of the cluster. `cluster-pause.sh` stops the whole EKS cluster without deleting it, and brings the same objects back.

It scales workloads to `0`, sets node groups `general` and `prod` to `minSize=0` and `desiredSize=0`, and stops RDS `wagtail-db`. Namespaces, PVCs, Services, LoadBalancers, Ingress, Secrets, Argo CD Applications, the node groups, NAT, and the EKS control plane stay. `maxSize` is not changed. Terraform is not run. `desired_size` in `modules/eks/node.tf` is already ignored, so the script uses `aws eks update-nodegroup-config`, the same way a later size change is described in the README.

## Requirements

- `kubectl` context `arn:aws:eks:eu-central-1:250284066941:cluster/eks-cluster-demo`.
- `aws` credentials for account `250284066941`. The script does not set `AWS_PROFILE`. Use `AWS_PROFILE=zd-admin`.
- Region `eu-central-1`. If `AWS_REGION` or the profile region is something else, the script stops.
- `jq`.

## Usage

```bash
chmod +x scripts/cluster-pause.sh
AWS_PROFILE=zd-admin ./scripts/cluster-pause.sh pause --dry-run
AWS_PROFILE=zd-admin ./scripts/cluster-pause.sh pause
AWS_PROFILE=zd-admin ./scripts/cluster-pause.sh status
AWS_PROFILE=zd-admin ./scripts/cluster-pause.sh resume
```

`pause` and `resume` ask you to type `eks-cluster-demo`. `--yes` skips that prompt. `--dry-run` only reads AWS and Kubernetes.

| Command | Description |
| :--- | :--- |
| `pause` | Saves a snapshot, scales workloads to 0, sets both node groups to min=0 desired=0, and stops RDS. |
| `resume` | Restores node groups, RDS, workloads, and Helm parameters from the snapshot. |
| `status` | Shows nodes, node-group sizes, RDS status, Django replica counts, and whether a snapshot exists. |

## What `pause` changes

Cluster Autoscaler is scaled to 0 first. Otherwise it would add nodes again as soon as pods are `Pending`, and it will not go below `minSize`.

Django is managed by Argo CD with `selfHeal`. A plain `kubectl scale` is reverted. The script sets Helm parameter `replicaCount=0` on `django-app`, `django-app-dev`, and `django-app-staging`. Production also gets `autoscaling.enabled=false`, because the HPA `minReplicas: 2` would raise the Deployment again. Other Helm parameters, including `POSTGRES_HOST` and the public host names, stay in place.

Argo CD is then scaled to 0 so it cannot recreate that HPA. Jenkins, monitoring, ingress-nginx, cert-manager, and metrics-server follow. Replica counts of `coredns` and `ebs-csi-controller` stay as they are. Their PodDisruptionBudgets refuse to evict the last pod, which leaves the Auto Scaling group in `Terminating:Wait`. The script deletes those pods so the drain can finish. The Deployments recreate them as `Pending`, and `resume` schedules them again. DaemonSets disappear with the nodes.

The first `pause` writes `scripts/.cluster-pause-state.json` (gitignored). A second `pause` does not overwrite it, so saved replica counts do not become 0. `resume` restores that snapshot. Dev or Jenkins that was already at 0 stays at 0. Without the file, `resume` stops and asks for `--state PATH`. It does not invent the Terraform defaults.

## What keeps billing

The EKS control plane, NAT Gateway and its public IPv4 address, the ingress-nginx and production Django LoadBalancers, EBS volumes, RDS storage, S3, and ECR. The LoadBalancers stay so the ELB DNS name does not change. Sites do not answer during the pause.

## Do not apply Terraform during a pause

`lifecycle.ignore_changes` covers `desired_size` only. The next apply sets `min_size` back to 3 and 2. EKS then raises the node groups to at least that floor.

RDS may start itself after 7 days. `status` warns when the instance is stopped, and again when the snapshot is 6 days old or older. Let's Encrypt certificates are not renewed while ingress and cert-manager have no pods. `./scripts/cicd.sh start` during a pause does not bring Django back: the node groups stay at 0, and the Helm parameters keep `replicaCount=0`. Use `resume`.

# Bring-up on an empty account (`bring-up.sh`)

On an empty account a plain `terraform plan` fails: the Kubernetes and Helm providers read a cluster that does not exist yet. `bring-up.sh` brings the stack up in explicit phases and stops for the manual DNS records in between. The full procedure, including the state bucket import, is in [`docs/DEPLOYMENT.md`](../docs/DEPLOYMENT.md#bring-up-on-an-empty-account).

## Requirements

- `terraform` after `terraform init`, `jq`, `dig`, and `aws`, with the same AWS credentials and region as Terraform.
- `modules/jenkins/secrets.yaml` and `charts/django-app/secrets.yaml` created from their `.example` files.

## Usage

```bash
./scripts/bring-up.sh aws
./scripts/bring-up.sh addons
# create the DNS records the script prints
./scripts/bring-up.sh dns-check
./scripts/bring-up.sh rest
```

| Command | Description |
| :--- | :--- |
| `aws` | Phase 1: VPC, ECR, EKS, RDS, and media buckets (`terraform apply -target`). |
| `addons` | Phase 2: ingress-nginx and its load balancer, cert-manager, metrics-server, cluster-autoscaler (`terraform apply -target`), then the DNS records to create. |
| `dns-check` | Phase 3: checks that every public host except `prometheus` resolves to the ingress load balancer. Applies nothing. |
| `rest` | Phase 4: checks DNS, then runs a plain full `terraform apply`. |
| `--plan-only` | Runs `terraform plan` instead of `apply`; skips the pause and DNS checks. |
| `--skip-dns-check` | `rest` only: starts without the DNS check. |

## How it behaves

- **Order:** each phase checks the Terraform state for what it needs (the cluster for `addons`, cert-manager and the load balancer hostname for `dns-check` and `rest`) and otherwise names the phase to run first. `aws` refuses to apply until the state bucket is imported.
- **DNS check:** a name passes when its `CNAME` chain ends at the load balancer hostname (case and a trailing dot are ignored). A name with plain `A` records passes when all its addresses belong to the load balancer. Addresses of a `CNAME` are not compared, because ELB addresses rotate and are cached separately. A failing name is listed with what it resolves to now.
- **Cluster pause:** a phase that applies does not start while `scripts/.cluster-pause-state.json` exists or node group `general` has `minSize=0`, because an apply would undo the pause. Run `./scripts/cluster-pause.sh resume` first.
- **Reruns:** any phase can be run again. Terraform creates what is missing; nothing is rolled back.
- Once `rest` is done, use plain `terraform plan` and `terraform apply`. They warn, without failing, when a public host is not a `CNAME` to the load balancer, including hosts with correct `A` records.
