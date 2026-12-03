#!/usr/bin/env bash
# Pause eks-cluster-demo without deleting it, and bring the same objects back.
# Workloads scale to zero, both node groups go to min=0 desired=0, and RDS stops.
# Namespaces, PVCs, Services, Ingress, Argo CD Applications, node groups, and RDS stay.
set -euo pipefail

CLUSTER_NAME="eks-cluster-demo"
EXPECTED_ACCOUNT="250284066941"
EXPECTED_CONTEXT="arn:aws:eks:eu-central-1:250284066941:cluster/eks-cluster-demo"
REGION="eu-central-1"
RDS_ID="wagtail-db"
ARGOCD_NS="argocd"
NODEGROUP_TIMEOUT=900
ROLLOUT_TIMEOUT="300s"
APP_SYNC_TIMEOUT=180
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
STATE_FILE="${SCRIPT_DIR}/.cluster-pause-state.json"
LOCK_DIR="${STATE_FILE}.lock"

DJANGO_APPS=(django-app django-app-dev django-app-staging)
PLATFORM_NAMESPACES=(jenkins argocd monitoring ingress-nginx cert-manager)

ASSUME_YES=false
DRY_RUN=false
STATE_PATH=""
COMMAND=""

export AWS_PAGER=""
export AWS_CLI_AUTO_PROMPT=off

log()  { echo -e "\n\033[1;34m==>\033[0m \033[1m$1\033[0m"; }
pass() { echo -e "\033[1;32m[OK]\033[0m $1"; }
warn() { echo -e "\033[1;33m[WARN]\033[0m $1"; }

die() {
  echo "Error: $*" >&2
  exit 1
}

usage() {
  cat <<EOF
Usage: $(basename "$0") <pause|resume|status> [options]

Pause eks-cluster-demo without deleting it, then bring the same objects back.
Pods, EC2 nodes, and RDS compute stop. Namespaces, PVCs, Services, LoadBalancers,
Ingress, Secrets, Argo CD Applications, node groups, NAT, and the EKS control plane stay.

Commands:
  pause     Scale workloads to 0, set both node groups to min=0 desired=0, stop RDS
  resume    Restore node groups, RDS, workloads, and Helm parameters from the snapshot
  status    Show nodes, node groups, RDS, and whether a pause snapshot exists
  help      Show this help message

Options:
  --yes       Skip the confirmation prompt
  --dry-run   Print the actions. Reads AWS and Kubernetes, changes nothing
  --state PATH
              Resume from this snapshot instead of ${STATE_FILE}

Examples:
  AWS_PROFILE=zd-admin $(basename "$0") pause --dry-run
  AWS_PROFILE=zd-admin $(basename "$0") pause
  AWS_PROFILE=zd-admin $(basename "$0") status
  AWS_PROFILE=zd-admin $(basename "$0") resume
EOF
}

cleanup() {
  local owner=""
  [[ -f "$LOCK_DIR/pid" ]] || return 0
  owner=$(cat "$LOCK_DIR/pid" 2>/dev/null || true)
  # Background RDS helpers inherit this trap. $$ stays the parent pid there,
  # so compare BASHPID and only let the process that took the lock remove it.
  if [[ "$owner" == "$BASHPID" ]]; then
    rm -rf "$LOCK_DIR"
  fi
}
trap cleanup EXIT

acquire_lock() {
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    echo "$BASHPID" >"$LOCK_DIR/pid"
    return 0
  fi

  local old=""
  old=$(cat "$LOCK_DIR/pid" 2>/dev/null || true)
  if [[ -n "$old" ]] && ! kill -0 "$old" 2>/dev/null; then
    warn "Removing a stale lock left by pid ${old}."
    rm -rf "$LOCK_DIR"
    mkdir "$LOCK_DIR"
    echo "$BASHPID" >"$LOCK_DIR/pid"
    return 0
  fi

  die "Another pause or resume holds ${LOCK_DIR} (pid ${old:-unknown})."
}

aws_cli() {
  aws --region "$REGION" "$@"
}

app_namespace() {
  case "$1" in
    django-app) printf '%s\n' wagtail ;;
    django-app-dev) printf '%s\n' wagtail-dev ;;
    django-app-staging) printf '%s\n' wagtail-staging ;;
    *) die "Unknown Application '$1'." ;;
  esac
}

app_deploy() {
  printf '%s\n' "$1-django"
}

require_tools() {
  local tool
  for tool in aws kubectl jq; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      die "'${tool}' is not installed or not in PATH."
    fi
  done
}

check_region() {
  local effective="${AWS_REGION:-${AWS_DEFAULT_REGION:-}}"
  if [[ -z "$effective" ]]; then
    effective=$(aws configure get region 2>/dev/null || true)
  fi
  if [[ -n "$effective" && "$effective" != "$REGION" ]]; then
    die "AWS region is '${effective}'. Export AWS_REGION=${REGION} and run: AWS_PROFILE=zd-admin $0 $COMMAND"
  fi
}

check_account() {
  local account
  account=$(aws_cli sts get-caller-identity --query Account --output text) || die "aws sts get-caller-identity failed. Run: AWS_PROFILE=zd-admin $0 $COMMAND"
  if [[ "$account" != "$EXPECTED_ACCOUNT" ]]; then
    die "AWS account is '${account}', expected ${EXPECTED_ACCOUNT}. Run: AWS_PROFILE=zd-admin $0 $COMMAND"
  fi
  pass "AWS account ${account}."
}

check_context() {
  local context
  context=$(kubectl config current-context 2>/dev/null || true)
  if [[ "$context" != "$EXPECTED_CONTEXT" ]]; then
    die "kubectl context is '${context:-<none>}', expected ${EXPECTED_CONTEXT}. Run: AWS_PROFILE=zd-admin aws eks update-kubeconfig --region ${REGION} --name ${CLUSTER_NAME}"
  fi
  pass "Kubernetes context ${context}."
}

nodegroup_json() {
  aws_cli eks describe-nodegroup \
    --cluster-name "$CLUSTER_NAME" \
    --nodegroup-name "$1" \
    --output json
}

nodegroup_scaling_json() {
  nodegroup_json "$1" | jq '{minSize:.nodegroup.scalingConfig.minSize,maxSize:.nodegroup.scalingConfig.maxSize,desiredSize:.nodegroup.scalingConfig.desiredSize,status:.nodegroup.status}'
}

rds_status() {
  aws_cli rds describe-db-instances \
    --db-instance-identifier "$RDS_ID" \
    --query 'DBInstances[0].DBInstanceStatus' \
    --output text
}

check_cluster_objects() {
  local name scaling
  aws_cli eks describe-cluster --name "$CLUSTER_NAME" --query 'cluster.status' --output text >/dev/null \
    || die "EKS cluster '${CLUSTER_NAME}' was not found in ${REGION}."

  for name in general prod; do
    if ! scaling=$(nodegroup_scaling_json "$name" 2>/dev/null); then
      die "Node group '${name}' was not found on ${CLUSTER_NAME}."
    fi
    pass "Node group ${name}: $(jq -r '"min=\(.minSize) max=\(.maxSize) desired=\(.desiredSize) status=\(.status)"' <<<"$scaling")"
  done

  if ! rds_status >/dev/null 2>&1; then
    die "RDS instance '${RDS_ID}' was not found in ${REGION}."
  fi
  pass "RDS ${RDS_ID} is $(rds_status)."

  local app
  for app in "${DJANGO_APPS[@]}"; do
    if ! kubectl get application "$app" -n "$ARGOCD_NS" >/dev/null 2>&1; then
      die "Argo CD Application '${app}' was not found in namespace '${ARGOCD_NS}'."
    fi
  done
  pass "Argo CD Applications ${DJANGO_APPS[*]} exist."
}

preflight() {
  require_tools
  check_region
  check_account
  check_context
  check_cluster_objects
}

confirm_cluster() {
  local purpose="$1"
  if [[ "$ASSUME_YES" == true ]]; then
    return 0
  fi
  if [[ ! -r /dev/tty ]]; then
    die "No terminal for confirmation. Re-run with --yes."
  fi

  echo
  echo "$purpose"
  echo "Type ${CLUSTER_NAME} to continue. Any other answer aborts."
  local answer=""
  read -r answer </dev/tty
  if [[ "$answer" != "$CLUSTER_NAME" ]]; then
    die "Aborted."
  fi
}

state_file() {
  if [[ -n "$STATE_PATH" ]]; then
    printf '%s\n' "$STATE_PATH"
  else
    printf '%s\n' "$STATE_FILE"
  fi
}

require_state_file() {
  local path
  path=$(state_file)
  if [[ ! -f "$path" ]]; then
    die "No pause snapshot at ${path}. Refusing to guess node counts from Terraform. Pass --state PATH, or abort."
  fi
  jq -e '
    .version == 1
    and .cluster == "eks-cluster-demo"
    and (.nodegroups.general | (.minSize|type=="number") and (.maxSize|type=="number") and (.desiredSize|type=="number") and .minSize >= 0 and .desiredSize >= .minSize and .maxSize >= .desiredSize)
    and (.nodegroups.prod | (.minSize|type=="number") and (.maxSize|type=="number") and (.desiredSize|type=="number") and .minSize >= 0 and .desiredSize >= .minSize and .maxSize >= .desiredSize)
    and (.applications | type == "object")
    and (.workloads | type == "array")
  ' "$path" >/dev/null || die "Pause snapshot ${path} is missing or has an unexpected shape."
  printf '%s\n' "$path"
}

capture_platform_workloads() {
  local combined='[]'
  local ns part
  for ns in "${PLATFORM_NAMESPACES[@]}"; do
    if ! kubectl get namespace "$ns" >/dev/null 2>&1; then
      warn "Namespace '${ns}' not found. It will be skipped."
      continue
    fi
    part=$(kubectl get deploy,sts -n "$ns" -o json | jq --arg ns "$ns" '
      [.items[] | {
        namespace: $ns,
        kind: (.kind | ascii_downcase),
        name: .metadata.name,
        replicas: (.spec.replicas // 0)
      }]
    ')
    combined=$(jq -n --argjson a "$combined" --argjson b "$part" '$a + $b')
  done
  printf '%s\n' "$combined"
}

capture_kube_system_workloads() {
  kubectl get deploy -n kube-system -o json | jq '
    [.items[]
      | select(
          .metadata.name == "metrics-server"
          or .metadata.name == "cluster-autoscaler"
          or .metadata.labels["app.kubernetes.io/name"] == "metrics-server"
          or .metadata.labels["app.kubernetes.io/name"] == "aws-cluster-autoscaler"
        )
      | {
          namespace: "kube-system",
          kind: "deployment",
          name: .metadata.name,
          replicas: (.spec.replicas // 0)
        }
    ]
    | unique_by(.name)
  '
}

capture_workloads() {
  local platform kube
  platform=$(capture_platform_workloads)
  kube=$(capture_kube_system_workloads)
  jq -n --argjson platform "$platform" --argjson kube "$kube" '$platform + $kube'
}

require_autoscaler() {
  local workloads="$1"
  if ! jq -e 'any(.[]; .namespace=="kube-system" and (.name | test("autoscaler")))' <<<"$workloads" >/dev/null; then
    die "cluster-autoscaler Deployment was not found in kube-system. Refusing to scale nodes to 0 while it might still be running under another name."
  fi
}

capture_applications() {
  local result='{}'
  local app params
  for app in "${DJANGO_APPS[@]}"; do
    params=$(kubectl get application "$app" -n "$ARGOCD_NS" -o json | jq '.spec.source.helm.parameters')
    result=$(jq -n --argjson base "$result" --arg app "$app" --argjson params "$params" '. + {($app): $params}')
  done
  printf '%s\n' "$result"
}

capture_cron() {
  if ! kubectl get cronjob ecr-token-refresh -n "$ARGOCD_NS" >/dev/null 2>&1; then
    jq -n '{namespace:"argocd", name:"ecr-token-refresh", found:false, suspend:false}'
    return 0
  fi
  kubectl get cronjob ecr-token-refresh -n "$ARGOCD_NS" -o json | jq '{
    namespace: "argocd",
    name: "ecr-token-refresh",
    found: true,
    suspend: (.spec.suspend // false)
  }'
}

write_snapshot() {
  local workloads="$1"
  local path applications cron rds_json tmp
  path=$(state_file)
  applications=$(capture_applications)
  cron=$(capture_cron)
  rds_json=$(jq -n --arg status "$(rds_status)" '{identifier:"wagtail-db", status:$status}')

  tmp=$(mktemp)
  jq -n \
    --arg captured_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --argjson general "$(nodegroup_scaling_json general | jq 'del(.status)')" \
    --argjson prod "$(nodegroup_scaling_json prod | jq 'del(.status)')" \
    --argjson applications "$applications" \
    --argjson workloads "$workloads" \
    --argjson ecr "$cron" \
    --argjson rds "$rds_json" \
    '{
      version: 1,
      captured_at: $captured_at,
      cluster: "eks-cluster-demo",
      region: "eu-central-1",
      account: "250284066941",
      nodegroups: {general: $general, prod: $prod},
      applications: $applications,
      workloads: $workloads,
      ecr_cronjob: $ecr,
      rds: $rds
    }' >"$tmp"
  chmod 600 "$tmp"
  mv -f "$tmp" "$path"
  pass "Wrote pause snapshot to ${path}."
}

apply_helm_parameters() {
  local app="$1"
  local params="$2"
  local current has patch tmp

  if [[ "$DRY_RUN" == true ]]; then
    log "dry-run: set Helm parameters on Application ${app}"
    return 0
  fi

  current=$(kubectl get application "$app" -n "$ARGOCD_NS" -o json)
  has=$(jq -r '.spec.source.helm.parameters != null' <<<"$current")

  if [[ "$params" == "null" ]]; then
    if [[ "$has" != "true" ]]; then
      pass "Application '${app}' has no Helm parameters."
      return 0
    fi
    patch='[{"op":"remove","path":"/spec/source/helm/parameters"}]'
  elif [[ "$has" == "true" ]]; then
    patch=$(jq -n --argjson value "$params" '[{op:"replace", path:"/spec/source/helm/parameters", value:$value}]')
  else
    patch=$(jq -n --argjson value "$params" '[{op:"add", path:"/spec/source/helm/parameters", value:$value}]')
  fi

  tmp=$(mktemp)
  printf '%s\n' "$patch" >"$tmp"
  kubectl patch application "$app" -n "$ARGOCD_NS" --type json --patch-file "$tmp" >/dev/null
  rm -f "$tmp"
  kubectl annotate application "$app" -n "$ARGOCD_NS" argocd.argoproj.io/refresh=normal --overwrite >/dev/null
  pass "Updated Helm parameters on Application '${app}'."
}

pause_parameters() {
  local app="$1"
  local current params
  current=$(kubectl get application "$app" -n "$ARGOCD_NS" -o json | jq '.spec.source.helm.parameters // []')
  params=$(jq --arg app "$app" '
    map(select(.name != "replicaCount" and .name != "autoscaling.enabled"))
    + [{name:"replicaCount", value:"0"}]
    + (if $app == "django-app" then [{name:"autoscaling.enabled", value:"false"}] else [] end)
  ' <<<"$current")
  apply_helm_parameters "$app" "$params"
}

workload_rows() {
  local mode="$1"
  local workloads="$2"
  jq -c --arg mode "$mode" '
    .[]
    | select(
        (($mode == "autoscaler") and .namespace == "kube-system" and (.name | test("autoscaler")))
        or (($mode == "argocd") and .namespace == "argocd")
        or (($mode == "platform") and .namespace != "argocd"
            and ((.namespace == "kube-system" and (.name | test("autoscaler"))) | not))
      )
  ' <<<"$workloads"
}

scale_to() {
  local ns="$1"
  local kind="$2"
  local name="$3"
  local replicas="$4"

  if [[ "$DRY_RUN" == true ]]; then
    echo "dry-run: scale ${kind}/${name} -n ${ns} --replicas=${replicas}"
    return 0
  fi
  if ! kubectl get "$kind" "$name" -n "$ns" >/dev/null 2>&1; then
    warn "Missing ${kind}/${name} in '${ns}', skipping."
    return 0
  fi
  kubectl scale "${kind}/${name}" -n "$ns" --replicas="$replicas" >/dev/null
  if [[ "$replicas" == "0" ]]; then
    kubectl rollout status "${kind}/${name}" -n "$ns" --timeout=180s >/dev/null 2>&1 \
      || warn "${kind}/${name} in '${ns}' did not reach 0 replicas within 180s."
  fi
  pass "Scaled ${kind}/${name} in '${ns}' to ${replicas}."
}

scale_mode() {
  local mode="$1"
  local replicas="$2"
  local workloads="$3"
  local row ns kind name
  while IFS= read -r row; do
    [[ -z "$row" ]] && continue
    ns=$(jq -r '.namespace' <<<"$row")
    kind=$(jq -r '.kind' <<<"$row")
    name=$(jq -r '.name' <<<"$row")
    scale_to "$ns" "$kind" "$name" "$replicas"
  done < <(workload_rows "$mode" "$workloads")
}

deployment_replicas() {
  local ns="$1"
  local name="$2"
  if ! kubectl get deploy "$name" -n "$ns" >/dev/null 2>&1; then
    printf '%s\n' "missing"
    return 0
  fi
  kubectl get deploy "$name" -n "$ns" -o jsonpath='{.spec.replicas}'
  printf '\n'
}

wait_django_scaled_down() {
  local app ns deploy start now replicas
  for app in "${DJANGO_APPS[@]}"; do
    ns=$(app_namespace "$app")
    deploy=$(app_deploy "$app")
    start=$(date +%s)
    while true; do
      replicas=$(deployment_replicas "$ns" "$deploy")
      if [[ "$replicas" == "0" || "$replicas" == "missing" ]]; then
        if [[ "$replicas" == "missing" ]]; then
          warn "Deployment ${ns}/${deploy} not found."
        else
          kubectl wait --for=delete pod -l "app=${deploy}" -n "$ns" --timeout=120s >/dev/null 2>&1 || true
          pass "Deployment ${ns}/${deploy} is at 0 replicas."
        fi
        break
      fi
      now=$(date +%s)
      if (( now - start >= APP_SYNC_TIMEOUT )); then
        warn "Argo CD did not scale ${ns}/${deploy}. Scaling it directly."
        scale_to "$ns" deployment "$deploy" 0
        if [[ "$app" == "django-app" ]]; then
          delete_prod_hpa
        fi
        break
      fi
      sleep 5
    done
  done

  if kubectl get hpa -n wagtail django-app-django-hpa >/dev/null 2>&1; then
    warn "Production HPA still exists after the sync window. Removing django-app-django-hpa."
    delete_prod_hpa
  fi
}

delete_prod_hpa() {
  # Fallback only. Argo CD prune removes this HPA when autoscaling.enabled=false.
  # A direct scale to 0 is undone by minReplicas=2 while the HPA remains.
  local name
  while IFS= read -r name; do
    [[ -z "$name" ]] && continue
    kubectl delete hpa "$name" -n wagtail --ignore-not-found >/dev/null
    pass "Removed HPA '${name}' in wagtail."
  done < <(kubectl get hpa -n wagtail -o json | jq -r '
    .items[]
    | select(.spec.scaleTargetRef.kind == "Deployment" and .spec.scaleTargetRef.name == "django-app-django")
    | .metadata.name
  ')
}

suspend_ecr_cron() {
  if ! kubectl get cronjob ecr-token-refresh -n "$ARGOCD_NS" >/dev/null 2>&1; then
    warn "CronJob ecr-token-refresh not found, skipping."
    return 0
  fi
  if [[ "$DRY_RUN" == true ]]; then
    log "dry-run: suspend cronjob/ecr-token-refresh"
    return 0
  fi
  kubectl patch cronjob ecr-token-refresh -n "$ARGOCD_NS" -p '{"spec":{"suspend":true}}' >/dev/null
  pass "Suspended CronJob ecr-token-refresh."
}

delete_jenkins_pods() {
  if ! kubectl get namespace jenkins >/dev/null 2>&1; then
    return 0
  fi
  if [[ "$DRY_RUN" == true ]]; then
    log "dry-run: delete pods in namespace jenkins (PVCs stay)"
    return 0
  fi
  # Same as cicd.sh: agent pods are not part of the StatefulSet. The Jenkins PVC stays.
  kubectl delete pod --all -n jenkins --ignore-not-found >/dev/null 2>&1 || true
  kubectl wait --for=delete pod --all -n jenkins --timeout=120s >/dev/null 2>&1 || true
  pass "Removed Jenkins pods. The EBS volume stays."
}

update_nodegroup() {
  local name="$1"
  local min="$2"
  local max="$3"
  local desired="$4"
  local current status cmin cmax cdesired deadline

  deadline=$((SECONDS + NODEGROUP_TIMEOUT))
  while (( SECONDS < deadline )); do
    current=$(nodegroup_scaling_json "$name")
    status=$(jq -r '.status' <<<"$current")
    if [[ "$status" == "ACTIVE" || "$status" == "DEGRADED" ]]; then
      break
    fi
    log "Node group ${name} is ${status}. Waiting before the next update."
    sleep 15
  done

  current=$(nodegroup_scaling_json "$name")
  status=$(jq -r '.status' <<<"$current")
  cmin=$(jq -r '.minSize' <<<"$current")
  cmax=$(jq -r '.maxSize' <<<"$current")
  cdesired=$(jq -r '.desiredSize' <<<"$current")

  if [[ "$status" != "ACTIVE" && "$status" != "DEGRADED" ]]; then
    warn "Node group ${name} is still ${status}."
    return 1
  fi
  if [[ "$cmin" == "$min" && "$cmax" == "$max" && "$cdesired" == "$desired" ]]; then
    pass "Node group ${name} is already min=${min} max=${max} desired=${desired}."
    return 0
  fi
  if [[ "$DRY_RUN" == true ]]; then
    echo "dry-run: node group ${name} ${cmin}/${cmax}/${cdesired} -> min=${min} max=${max} desired=${desired}"
    return 0
  fi

  aws_cli eks update-nodegroup-config \
    --cluster-name "$CLUSTER_NAME" \
    --nodegroup-name "$name" \
    --scaling-config "minSize=${min},maxSize=${max},desiredSize=${desired}" \
    >/dev/null
  pass "Updating node group ${name} to min=${min} max=${max} desired=${desired}."
}

# EKS drain uses the eviction API. coredns and ebs-csi-controller have a
# PodDisruptionBudget of maxUnavailable=1. Once one replica is Pending, the
# last Running pod has 0 allowed disruptions, the ASG stays in Terminating:Wait,
# and the instance is not stopped. Deleting the pod bypasses that budget.
# The Deployment replica count is unchanged, so resume schedules it again.
release_drain_blockers() {
  local rows ns name
  rows=$(kubectl get pods -A -o json | jq -r '
    .items[]
    | select(.spec.nodeName != null)
    | select((.metadata.ownerReferences // []) | all(.kind != "DaemonSet"))
    | "\(.metadata.namespace) \(.metadata.name)"
  ')
  [[ -z "$rows" ]] && return 0
  warn "PodDisruptionBudgets are holding the last non-DaemonSet pods. Deleting them so the node group can leave Terminating:Wait."
  while read -r ns name; do
    [[ -z "${ns:-}" ]] && continue
    kubectl delete pod "$name" -n "$ns" --ignore-not-found --wait=false >/dev/null
    pass "Deleted ${ns}/${name}. Its controller keeps the replica count."
  done <<<"$rows"
}

wait_nodegroups_zero() {
  local deadline current g_status p_status g_desired p_desired nodes
  deadline=$((SECONDS + NODEGROUP_TIMEOUT))
  while (( SECONDS < deadline )); do
    g_status=$(nodegroup_scaling_json general | jq -r '.status')
    p_status=$(nodegroup_scaling_json prod | jq -r '.status')
    g_desired=$(nodegroup_scaling_json general | jq -r '.desiredSize')
    p_desired=$(nodegroup_scaling_json prod | jq -r '.desiredSize')
    nodes=$(kubectl get nodes --no-headers 2>/dev/null | wc -l | tr -d ' ')
    if [[ "$g_status" == "ACTIVE" && "$p_status" == "ACTIVE" && "$g_desired" == "0" && "$p_desired" == "0" && "$nodes" == "0" ]]; then
      pass "Both node groups are at desired 0 and no worker nodes remain."
      return 0
    fi
    if [[ "$g_desired" == "0" && "$p_desired" == "0" && "$nodes" != "0" ]]; then
      release_drain_blockers
    fi
    log "Waiting for nodes to leave: nodes=${nodes} general=${g_status}/${g_desired} prod=${p_status}/${p_desired}"
    sleep 20
  done
  warn "Timed out waiting for node groups to reach 0."
  return 1
}

ready_nodes() {
  local group="$1"
  kubectl get nodes -l "eks.amazonaws.com/nodegroup=${group}" -o json | jq '
    [.items[]
      | select(any(.status.conditions[]?; .type=="Ready" and .status=="True"))
    ]
    | length
  '
}

wait_nodegroups_restored() {
  local path="$1"
  local deadline g_desired p_desired g_ready p_ready g_status p_status
  g_desired=$(jq -r '.nodegroups.general.desiredSize' "$path")
  p_desired=$(jq -r '.nodegroups.prod.desiredSize' "$path")
  deadline=$((SECONDS + NODEGROUP_TIMEOUT))
  while (( SECONDS < deadline )); do
    g_status=$(nodegroup_scaling_json general | jq -r '.status')
    p_status=$(nodegroup_scaling_json prod | jq -r '.status')
    g_ready=$(ready_nodes general)
    p_ready=$(ready_nodes prod)
    if [[ "$g_status" == "ACTIVE" && "$p_status" == "ACTIVE" && "$g_ready" -ge "$g_desired" && "$p_ready" -ge "$p_desired" ]]; then
      pass "Node groups are Active. Ready nodes: general=${g_ready}/${g_desired} prod=${p_ready}/${p_desired}."
      return 0
    fi
    log "Waiting for nodes: general=${g_status} ready=${g_ready}/${g_desired} prod=${p_status} ready=${p_ready}/${p_desired}"
    sleep 20
  done
  warn "Timed out waiting for node groups to return."
  return 1
}

# aws rds wait has db-instance-available, but not db-instance-stopped
# (confirmed on AWS CLI 2.34). Poll the instance status instead.
wait_rds_status() {
  local target="$1"
  local status deadline
  deadline=$((SECONDS + NODEGROUP_TIMEOUT))
  while (( SECONDS < deadline )); do
    status=$(rds_status)
    if [[ "$status" == "$target" ]]; then
      return 0
    fi
    log "RDS ${RDS_ID} is ${status}. Waiting for ${target}."
    sleep 20
  done
  warn "Timed out waiting for RDS ${RDS_ID} to become ${target}. Last status: $(rds_status)."
  return 1
}

stop_rds() {
  local status deadline
  deadline=$((SECONDS + NODEGROUP_TIMEOUT))
  while (( SECONDS < deadline )); do
    status=$(rds_status)
    case "$status" in
      stopped)
        pass "RDS ${RDS_ID} is already stopped."
        return 0
        ;;
      available)
        if [[ "$DRY_RUN" == true ]]; then
          echo "dry-run: stop RDS ${RDS_ID}"
          return 0
        fi
        aws_cli rds stop-db-instance --db-instance-identifier "$RDS_ID" >/dev/null
        pass "Stop requested for RDS ${RDS_ID}."
        wait_rds_status stopped
        pass "RDS ${RDS_ID} is stopped. AWS may start it again after 7 days."
        return 0
        ;;
      stopping)
        log "RDS ${RDS_ID} is already stopping."
        wait_rds_status stopped
        pass "RDS ${RDS_ID} is stopped. AWS may start it again after 7 days."
        return 0
        ;;
      starting|backing-up|modifying|configuring-enhanced-monitoring|resetting-master-credentials|upgrading|rebooting|storage-optimization)
        log "RDS ${RDS_ID} is ${status}. Waiting until it can be stopped."
        sleep 20
        ;;
      *)
        log "RDS ${RDS_ID} is ${status}. Waiting."
        sleep 20
        ;;
    esac
  done
  warn "Timed out before RDS ${RDS_ID} could be stopped. Last status: $(rds_status)."
  return 1
}

start_rds() {
  local status deadline
  deadline=$((SECONDS + NODEGROUP_TIMEOUT))
  while (( SECONDS < deadline )); do
    status=$(rds_status)
    case "$status" in
      available)
        pass "RDS ${RDS_ID} is available."
        return 0
        ;;
      stopped)
        if [[ "$DRY_RUN" == true ]]; then
          echo "dry-run: start RDS ${RDS_ID}"
          return 0
        fi
        aws_cli rds start-db-instance --db-instance-identifier "$RDS_ID" >/dev/null
        pass "Start requested for RDS ${RDS_ID}."
        aws_cli rds wait db-instance-available --db-instance-identifier "$RDS_ID"
        pass "RDS ${RDS_ID} is available."
        return 0
        ;;
      starting|backing-up|modifying|configuring-enhanced-monitoring|rebooting|storage-optimization)
        log "RDS ${RDS_ID} is ${status}. Waiting until it is available."
        sleep 20
        ;;
      stopping)
        log "RDS ${RDS_ID} is still stopping. Waiting before start."
        sleep 20
        ;;
      *)
        log "RDS ${RDS_ID} is ${status}. Waiting."
        sleep 20
        ;;
    esac
  done
  warn "Timed out waiting for RDS ${RDS_ID} to become available. Last status: $(rds_status)."
  return 1
}

print_pause_footer() {
  cat <<EOF

While workloads and nodes are stopped, these keep billing:
  - EKS control plane
  - NAT Gateway and its public IPv4 address
  - LoadBalancers for ingress-nginx and the production Django Service
  - EBS volumes for Jenkins, Prometheus, and Grafana
  - RDS storage while ${RDS_ID} is stopped
  - S3 and ECR

Do not run terraform apply during this pause.
ignore_changes covers desired_size only. The next apply sets min_size back to 3 and 2,
and EKS raises both node groups to at least that floor.

RDS may start itself after 7 days. Run status, then pause again or resume before that.
Let's Encrypt certificates are not renewed while ingress and cert-manager have no pods.
./scripts/cicd.sh start does not end this pause. Resume with $0 resume.
EOF
}

snapshot_age_warning() {
  local path="$1"
  local captured now age
  [[ -f "$path" ]] || return 0
  captured=$(jq -r '.captured_at // empty' "$path")
  [[ -n "$captured" ]] || return 0
  captured=$(date -u -d "$captured" +%s 2>/dev/null || true)
  [[ -n "$captured" ]] || return 0
  now=$(date -u +%s)
  age=$(( (now - captured) / 86400 ))
  if [[ "$age" -ge 6 ]]; then
    warn "Pause snapshot is ${age} days old. AWS starts a stopped RDS instance after 7 days."
  fi
}

cmd_status() {
  local path=""
  preflight
  log "Cluster pause status"

  path=$(state_file)
  if [[ -f "$path" ]]; then
    echo "Snapshot: ${path}"
    echo "Captured: $(jq -r '.captured_at' "$path")"
    echo "Saved general: $(jq -r '.nodegroups.general | "min=\(.minSize) max=\(.maxSize) desired=\(.desiredSize)"' "$path")"
    echo "Saved prod:    $(jq -r '.nodegroups.prod | "min=\(.minSize) max=\(.maxSize) desired=\(.desiredSize)"' "$path")"
    snapshot_age_warning "$path"
  else
    echo "Snapshot: none at ${path}"
  fi

  echo
  echo "--- Node groups ---"
  local name
  for name in general prod; do
    nodegroup_scaling_json "$name" | jq -r --arg name "$name" '"\($name): min=\(.minSize) max=\(.maxSize) desired=\(.desiredSize) status=\(.status)"'
  done

  echo
  echo "--- Nodes ---"
  kubectl get nodes -o wide 2>/dev/null || echo "No nodes, or the API did not return them."

  echo
  echo "--- RDS ${RDS_ID} ---"
  local status
  status=$(rds_status)
  echo "Status: ${status}"
  if [[ "$status" == "stopped" || "$status" == "stopping" ]]; then
    warn "A stopped RDS instance starts itself after 7 days. Pause again or resume before that."
  fi

  echo
  echo "--- Django ---"
  local app ns deploy
  for app in "${DJANGO_APPS[@]}"; do
    ns=$(app_namespace "$app")
    deploy=$(app_deploy "$app")
    echo "${ns}/${deploy}: replicas=$(deployment_replicas "$ns" "$deploy")"
  done
}

print_live_plan() {
  local workloads="$1"
  log "Dry run. Nothing will be changed."
  echo "Would write a snapshot to $(state_file) unless one already exists."
  echo "Would scale cluster-autoscaler to 0, then set replicaCount=0 on ${DJANGO_APPS[*]}."
  echo "Would set autoscaling.enabled=false on django-app so the production HPA is removed."
  echo "Would suspend cronjob/ecr-token-refresh and delete Jenkins pods (PVC stays)."
  echo "Would scale these workloads to 0:"
  jq -r '.[] | "  \(.namespace)/\(.kind)/\(.name) replicas=\(.replicas)"' <<<"$workloads"
  echo "Would set node groups general and prod to min=0 desired=0 and keep their current maxSize."
  echo "Would stop RDS ${RDS_ID} (storage stays). Current status: $(rds_status)."
  print_pause_footer
}

cmd_pause() {
  local workloads path gmax pmax nodes_rc=0 rds_rc=0 rds_log rds_pid=""

  preflight
  workloads=$(capture_workloads)
  require_autoscaler "$workloads"

  if [[ "$DRY_RUN" == true ]]; then
    print_live_plan "$workloads"
    return 0
  fi

  confirm_cluster "This pauses ${CLUSTER_NAME}: workloads to 0, node groups general and prod to min=0 desired=0, and RDS ${RDS_ID} stopped. LoadBalancers, NAT, PVCs, and the control plane stay."
  acquire_lock

  workloads=$(capture_workloads)
  require_autoscaler "$workloads"

  path=$(state_file)
  if [[ -f "$path" ]]; then
    warn "Keeping the existing snapshot ${path} from $(jq -r '.captured_at' "$path"). A second pause must not replace saved replica counts with 0."
    require_state_file >/dev/null
  else
    write_snapshot "$workloads"
  fi

  log "Stopping Cluster Autoscaler before anything else."
  scale_mode autoscaler 0 "$workloads"
  kubectl wait --for=delete pod -l app.kubernetes.io/name=aws-cluster-autoscaler -n kube-system --timeout=120s >/dev/null 2>&1 || true

  log "Pinning Django Applications at 0 replicas so Argo CD selfHeal cannot restore them."
  local app
  for app in "${DJANGO_APPS[@]}"; do
    pause_parameters "$app"
  done
  wait_django_scaled_down

  log "Stopping Argo CD now that Django is at 0, so selfHeal cannot recreate the HPA."
  suspend_ecr_cron
  scale_mode argocd 0 "$workloads"
  delete_prod_hpa
  for app in "${DJANGO_APPS[@]}"; do
    scale_to "$(app_namespace "$app")" deployment "$(app_deploy "$app")" 0
  done

  log "Stopping the rest of the platform."
  scale_mode platform 0 "$workloads"
  delete_jenkins_pods

  log "Stopping RDS ${RDS_ID} and scaling both node groups to 0."
  gmax=$(jq -r '.nodegroups.general.maxSize' "$(state_file)")
  pmax=$(jq -r '.nodegroups.prod.maxSize' "$(state_file)")
  rds_log=$(mktemp)
  stop_rds >"$rds_log" 2>&1 &
  rds_pid=$!

  update_nodegroup general 0 "$gmax" 0 || nodes_rc=$?
  update_nodegroup prod 0 "$pmax" 0 || nodes_rc=$?
  if [[ "$nodes_rc" -eq 0 ]]; then
    wait_nodegroups_zero || nodes_rc=$?
  fi

  set +e
  wait "$rds_pid"
  rds_rc=$?
  set -e
  cat "$rds_log"
  rm -f "$rds_log"

  print_pause_footer
  if [[ "$nodes_rc" -ne 0 || "$rds_rc" -ne 0 ]]; then
    die "Pause is incomplete (nodes=${nodes_rc}, rds=${rds_rc}). The snapshot was kept. Re-run pause after checking status. Nodes were not rolled back."
  fi
  pass "Cluster pause completed."
}

expected_replicas() {
  local path="$1"
  local app="$2"
  local value
  value=$(jq -r --arg app "$app" '
    (.applications[$app] // [])
    | map(select(.name == "replicaCount"))
    | if length == 0 then "" else .[0].value end
  ' "$path")
  if [[ -z "$value" || "$value" == "null" ]]; then
    if [[ "$app" == "django-app" ]]; then
      printf '%s\n' 2
    else
      printf '%s\n' 1
    fi
  else
    printf '%s\n' "$value"
  fi
}

restore_cron() {
  local path="$1"
  local found suspend
  found=$(jq -r '.ecr_cronjob.found' "$path")
  suspend=$(jq -r '.ecr_cronjob.suspend' "$path")
  if [[ "$found" != "true" ]]; then
    warn "Snapshot has no ecr-token-refresh CronJob."
    return 0
  fi
  if [[ "$suspend" == "true" ]]; then
    pass "ecr-token-refresh stays suspended, as it was before the pause."
    return 0
  fi
  if [[ "$DRY_RUN" == true ]]; then
    echo "dry-run: unsuspend ecr-token-refresh and create a one-off refresh Job"
    return 0
  fi
  if ! kubectl get cronjob ecr-token-refresh -n "$ARGOCD_NS" >/dev/null 2>&1; then
    warn "CronJob ecr-token-refresh not found."
    return 0
  fi
  kubectl patch cronjob ecr-token-refresh -n "$ARGOCD_NS" -p '{"spec":{"suspend":false}}' >/dev/null
  local job_name
  job_name="ecr-token-manual-$(date +%s)"
  kubectl create job --from=cronjob/ecr-token-refresh "$job_name" -n "$ARGOCD_NS" >/dev/null
  pass "Unsuspended ecr-token-refresh and started Job ${job_name}."
}

restore_workloads() {
  local path="$1"
  local row ns kind name replicas failed=0
  while IFS= read -r row; do
    [[ -z "$row" ]] && continue
    ns=$(jq -r '.namespace' <<<"$row")
    kind=$(jq -r '.kind' <<<"$row")
    name=$(jq -r '.name' <<<"$row")
    replicas=$(jq -r '.replicas' <<<"$row")
    if [[ "$DRY_RUN" == true ]]; then
      echo "dry-run: restore ${ns}/${kind}/${name} to ${replicas}"
      continue
    fi
    scale_to "$ns" "$kind" "$name" "$replicas" || failed=1
    if [[ "$replicas" != "0" ]]; then
      if ! kubectl rollout status "${kind}/${name}" -n "$ns" --timeout="$ROLLOUT_TIMEOUT"; then
        warn "Rollout of ${kind}/${name} in '${ns}' did not finish."
        failed=1
      fi
    fi
  done < <(jq -c '
    .workloads
    | sort_by(
        if .namespace == "kube-system" and (.name | test("autoscaler")) then 10
        elif .namespace == "kube-system" then 20
        elif .namespace == "cert-manager" then 30
        elif .namespace == "ingress-nginx" then 40
        elif .namespace == "monitoring" then 50
        elif .namespace == "jenkins" then 60
        elif .namespace == "argocd" then 70
        else 80 end
      )
    | .[]
  ' "$path")
  return "$failed"
}

wait_rollout_if_present() {
  local kind="$1"
  local name="$2"
  local ns="$3"
  if ! kubectl get "$kind" "$name" -n "$ns" >/dev/null 2>&1; then
    warn "${kind}/${name} not found in '${ns}'."
    return 1
  fi
  kubectl rollout status "${kind}/${name}" -n "$ns" --timeout="$ROLLOUT_TIMEOUT"
}

wait_system_workloads() {
  local failed=0
  local ebs_deploy="" ebs_ds=""
  wait_rollout_if_present deployment coredns kube-system || failed=1
  wait_rollout_if_present daemonset aws-node kube-system || failed=1
  wait_rollout_if_present daemonset kube-proxy kube-system || failed=1

  ebs_deploy=$(kubectl get deploy -n kube-system -o json | jq -r '
    [.items[].metadata.name | select(test("ebs-csi"))] | .[0] // ""
  ')
  ebs_ds=$(kubectl get daemonset -n kube-system -o json | jq -r '
    [.items[].metadata.name | select(test("ebs-csi"))] | .[0] // ""
  ')
  if [[ -n "$ebs_deploy" ]]; then
    wait_rollout_if_present deployment "$ebs_deploy" kube-system || failed=1
  else
    warn "EBS CSI controller Deployment was not found."
    failed=1
  fi
  if [[ -n "$ebs_ds" ]]; then
    wait_rollout_if_present daemonset "$ebs_ds" kube-system || failed=1
  else
    warn "EBS CSI node DaemonSet was not found."
    failed=1
  fi
  return "$failed"
}

argo_controller_running() {
  local count
  count=$(kubectl get pods -n "$ARGOCD_NS" -l app.kubernetes.io/name=argocd-application-controller --field-selector=status.phase=Running --no-headers 2>/dev/null | wc -l | tr -d ' ')
  [[ "${count:-0}" -ge 1 ]]
}

restore_django() {
  local path="$1"
  local app ns deploy expected start now current failed=0
  for app in "${DJANGO_APPS[@]}"; do
    local params
    params=$(jq -c --arg app "$app" '.applications[$app]' "$path")
    apply_helm_parameters "$app" "$params"
  done

  for app in "${DJANGO_APPS[@]}"; do
    ns=$(app_namespace "$app")
    deploy=$(app_deploy "$app")
    expected=$(expected_replicas "$path" "$app")
    if [[ "$DRY_RUN" == true ]]; then
      echo "dry-run: wait until ${ns}/${deploy} reaches ${expected} replicas"
      continue
    fi

    start=$(date +%s)
    while true; do
      current=$(deployment_replicas "$ns" "$deploy")
      if [[ "$current" == "$expected" ]]; then
        if [[ "$expected" == "0" ]]; then
          pass "${ns}/${deploy} stays at 0 replicas, matching the snapshot."
        elif ! kubectl rollout status "deployment/${deploy}" -n "$ns" --timeout="$ROLLOUT_TIMEOUT"; then
          warn "Rollout of ${ns}/${deploy} did not finish."
          failed=1
        else
          pass "${ns}/${deploy} is running with ${expected} replicas."
        fi
        break
      fi
      now=$(date +%s)
      if (( now - start >= 60 )) && ! argo_controller_running; then
        warn "Argo CD application controller is not running. Scaling ${ns}/${deploy} to ${expected} directly."
        warn "The production HPA returns when Argo CD is started and syncs the restored Application."
        scale_to "$ns" deployment "$deploy" "$expected"
        if [[ "$expected" != "0" ]]; then
          kubectl rollout status "deployment/${deploy}" -n "$ns" --timeout="$ROLLOUT_TIMEOUT" || failed=1
        fi
        break
      fi
      if (( now - start >= APP_SYNC_TIMEOUT )); then
        warn "Timed out waiting for ${ns}/${deploy} to reach ${expected} replicas."
        failed=1
        break
      fi
      sleep 5
    done
  done
  return "$failed"
}

cmd_resume() {
  local path nodes_rc=0 rds_rc=0 system_rc=0 work_rc=0 django_rc=0 rds_pid=""
  local gmin gmax gdesired pmin pmax pdesired

  path=$(state_file)
  if [[ ! -f "$path" ]]; then
    die "No pause snapshot at ${path}. Refusing to guess node counts from Terraform. Pass --state PATH, or abort."
  fi

  preflight
  path=$(require_state_file)

  gmin=$(jq -r '.nodegroups.general.minSize' "$path")
  gmax=$(jq -r '.nodegroups.general.maxSize' "$path")
  gdesired=$(jq -r '.nodegroups.general.desiredSize' "$path")
  pmin=$(jq -r '.nodegroups.prod.minSize' "$path")
  pmax=$(jq -r '.nodegroups.prod.maxSize' "$path")
  pdesired=$(jq -r '.nodegroups.prod.desiredSize' "$path")

  if [[ "$DRY_RUN" == true ]]; then
    log "Dry run. Nothing will be changed. Snapshot: ${path}"
    echo "Would start RDS ${RDS_ID} if it is stopped. Current status: $(rds_status)."
    echo "Would restore general to min=${gmin} max=${gmax} desired=${gdesired}."
    echo "Would restore prod to min=${pmin} max=${pmax} desired=${pdesired}."
    echo "Would wait for coredns, aws-node, kube-proxy, and the EBS CSI addon."
    restore_workloads "$path"
    restore_cron "$path"
    restore_django "$path"
    echo "Would delete ${path} only after those rollouts succeed."
    return 0
  fi

  confirm_cluster "This resumes ${CLUSTER_NAME} from ${path}: node group general to desired ${gdesired}, prod to desired ${pdesired}, and RDS ${RDS_ID} started. Production Django comes back unless the snapshot had already scaled it to 0."
  acquire_lock

  log "Starting RDS and restoring node groups."
  start_rds &
  rds_pid=$!

  update_nodegroup general "$gmin" "$gmax" "$gdesired" || nodes_rc=$?
  update_nodegroup prod "$pmin" "$pmax" "$pdesired" || nodes_rc=$?
  if [[ "$nodes_rc" -eq 0 ]]; then
    wait_nodegroups_restored "$path" || nodes_rc=$?
  fi

  set +e
  wait "$rds_pid"
  rds_rc=$?
  set -e

  if [[ "$nodes_rc" -ne 0 || "$rds_rc" -ne 0 ]]; then
    die "Resume stopped before workloads were restored (nodes=${nodes_rc}, rds=${rds_rc}). The snapshot was kept."
  fi

  log "Waiting for system add-ons."
  wait_system_workloads || system_rc=$?
  if [[ "$system_rc" -ne 0 ]]; then
    die "System add-ons did not become ready. Workloads were not restored. The snapshot was kept."
  fi

  log "Restoring platform workloads from the snapshot, then Django."
  restore_workloads "$path" || work_rc=$?
  restore_cron "$path"
  restore_django "$path" || django_rc=$?

  if [[ "$work_rc" -ne 0 || "$django_rc" -ne 0 ]]; then
    die "Resume is incomplete (workloads=${work_rc}, django=${django_rc}). The snapshot was kept. Re-run resume."
  fi

  rm -f "$path"
  pass "Cluster resume completed. Removed snapshot ${path}."
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      pause|resume|status)
        if [[ -n "$COMMAND" && "$COMMAND" != "help" ]]; then
          die "Only one command is allowed."
        fi
        COMMAND="$1"
        ;;
      help|-h|--help)
        COMMAND="help"
        ;;
      --yes)
        ASSUME_YES=true
        ;;
      --dry-run)
        DRY_RUN=true
        ;;
      --state)
        shift
        [[ $# -ge 1 ]] || die "--state needs a path."
        STATE_PATH="$1"
        ;;
      --state=*)
        STATE_PATH="${1#--state=}"
        ;;
      *)
        die "Unknown argument '$1'."
        ;;
    esac
    shift
  done

  if [[ -z "$COMMAND" ]]; then
    usage
    die "Missing command."
  fi
  if [[ "$COMMAND" == "help" ]]; then
    usage
    exit 0
  fi
  if [[ "$COMMAND" == "status" && "$DRY_RUN" == true ]]; then
    die "status is already read-only. Do not combine it with --dry-run."
  fi
  if [[ "$COMMAND" == "pause" && -n "$STATE_PATH" ]]; then
    die "pause always uses ${STATE_FILE}. --state is for resume."
  fi
  if [[ -n "$STATE_PATH" && ! -f "$STATE_PATH" && "$DRY_RUN" == false && "$COMMAND" == "resume" ]]; then
    die "Snapshot not found: ${STATE_PATH}"
  fi
}

parse_args "$@"

case "$COMMAND" in
  pause) cmd_pause ;;
  resume) cmd_resume ;;
  status) cmd_status ;;
  *)
    usage
    die "Unknown command '${COMMAND}'."
    ;;
esac
