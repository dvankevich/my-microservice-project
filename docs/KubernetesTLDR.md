> **Language:** English is the canonical version of this guide. Ukrainian: [uk/KubernetesTLDR.md](uk/KubernetesTLDR.md).

### 1. Nodes and cluster capacity

```bash
# List all nodes, their status (Ready/NotReady), and the Kubernetes version
kubectl get nodes

# More detail: internal/external IPs, OS version, and kernel
kubectl get nodes -o wide

# Availability zones (AZ) and the EC2 instance type of each node
kubectl get nodes -L topology.kubernetes.io/zone,node.kubernetes.io/instance-type

# Exact node count in the cluster
kubectl get nodes --no-headers | wc -l

# Full information about a node: available resources, pod limit, and running pods
kubectl describe node <node-name>

```

---

### 2. Pods and how to count them

```bash
# All pods in all namespaces
kubectl get pods -A

# Pods in a specific namespace, with IP and node
kubectl get pods -n <namespace> -o wide

# Total pod count in the cluster
kubectl get pods -A --no-headers | wc -l

# Pod count in a specific namespace
kubectl get pods -n <namespace> --no-headers | wc -l

# Show only unhealthy pods (Pending, CrashLoopBackOff, Error, and so on)
kubectl get pods -A --field-selector=status.phase!=Running

# Count how many pods are running on each node (check the per-node pod limit)
kubectl get pods -A -o wide --no-headers | awk '{print $8}' | sort | uniq -c

```

---

### 3. Resource usage (CPU / RAM / Requests & Limits)

```bash
# Current CPU and RAM usage by node (requires metrics-server)
kubectl top nodes

# Current CPU and RAM usage by pods in a namespace
kubectl top pods -n <namespace>

# Top pods in the whole cluster by memory (RAM)
kubectl top pods -A --sort-by=memory

# Top pods in the whole cluster by CPU
kubectl top pods -A --sort-by=cpu

# Reserved resources (Requests and Limits as % of capacity) per node
kubectl describe nodes | grep -A 5 "Allocated resources"

```

---

### 4. Autoscaling (HPA and Cluster Autoscaler)

```bash
# Horizontal Pod Autoscaler state (current CPU %, min/max, and active replicas)
kubectl get hpa -A

# HPA details and scaling events
kubectl describe hpa <hpa-name> -n <namespace>

# Cluster Autoscaler status: minSize/maxSize bounds and node-removal candidates
kubectl get configmap cluster-autoscaler-status -n kube-system -o yaml

# Latest Cluster Autoscaler decisions in the logs
kubectl logs -n kube-system -l app.kubernetes.io/name=aws-cluster-autoscaler --tail=50

```

---

### 5. Controllers, networking, and disks

```bash
# List of all Deployments, StatefulSets, and DaemonSets
kubectl get deploy,sts,ds -A

# Services (ClusterIP, LoadBalancer) and Ingress routing rules
kubectl get svc,ingress -A

# Disk and storage-claim state (PVC / PV)
kubectl get pvc,pv -A

# Periodic tasks (CronJob) and one-off tasks (Job)
kubectl get cronjob,jobs -A

```

---

### 6. Diagnostics, logs, and quick control

```bash
# Last 20 events in the cluster (scheduling errors, restarts, disk problems)
kubectl get events -A --sort-by='.lastTimestamp' | tail -n 20

# Diagnose a specific pod (reasons for Pending or CrashLoopBackOff)
kubectl describe pod <pod-name> -n <namespace>

# Pod logs in real time (add --previous if the container crashed and restarted)
kubectl logs -f <pod-name> -n <namespace>

# Open an interactive terminal inside the container
kubectl exec -it <pod-name> -n <namespace> -- /bin/sh

# Manually change the replica count (for example, 0 to stop temporarily)
kubectl scale deployment <deploy-name> --replicas=<N> -n <namespace>

# Restart the application with no downtime (Zero-Downtime Rolling Restart)
kubectl rollout restart deployment <deploy-name> -n <namespace>

```
