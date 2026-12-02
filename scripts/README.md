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
