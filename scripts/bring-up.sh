#!/usr/bin/env bash
# Розгортання інфраструктури з нуля (порожній акаунт) у явних фазах:
#   aws -> addons -> (ручні DNS-записи) -> rest
# Фази 1-2 ідуть через terraform -target, фаза rest - звичайний повний apply.
# Будь-яку фазу можна запустити повторно. Вивід англійською, як у решти CLI проєкту.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "${SCRIPT_DIR}/.." && pwd)
SELF="scripts/bring-up.sh"
PAUSE_SNAPSHOT="${SCRIPT_DIR}/.cluster-pause-state.json"

# Фаза 1: усе в AWS, кластер EKS включно. module.s3_backend імпортується вручну (docs/DEPLOYMENT.md).
AWS_TARGETS=(
  module.vpc
  module.ecr
  module.eks
  module.rds
  module.media_s3
  module.media_s3_dev
  module.media_s3_staging
)

# Фаза 2: аддони з ingress LB. ClusterIssuer (kubernetes_manifest) потребує CRD cert-manager
# вже під час plan і випускає сертифікати, тому він іде у фазу rest, після DNS.
ADDONS_TARGETS=(
  module.cluster_addons.helm_release.ingress_nginx
  module.cluster_addons.kubernetes_storage_class_v1.ebs_gp3
  module.cluster_addons.helm_release.metrics_server
  module.cluster_addons.helm_release.cert_manager
  module.cluster_addons.aws_iam_role.cluster_autoscaler
  module.cluster_addons.aws_iam_role_policy.cluster_autoscaler
  module.cluster_addons.helm_release.cluster_autoscaler
  module.cluster_addons.data.kubernetes_service_v1.ingress_nginx_controller
)

STATE_BUCKET_ADDR="module.s3_backend.aws_s3_bucket.terraform_state"
CLUSTER_ADDR="module.eks.aws_eks_cluster.eks"
NODEGROUP_ADDRS=(module.eks.aws_eks_node_group.general module.eks.aws_eks_node_group.prod)
CERT_MANAGER_ADDR="module.cluster_addons.helm_release.cert_manager"
INGRESS_DATA_ADDR="module.cluster_addons.data.kubernetes_service_v1.ingress_nginx_controller"
# Імена без публічного DNS-запису
EXCLUDED_HOSTS=(prometheus)

PLAN_ONLY=false
SKIP_DNS_CHECK=false
COMMAND=""
STATE_LIST=""
PUBLIC_HOSTS=""

export AWS_PAGER=""

log()  { echo -e "\n\033[1;34m==>\033[0m \033[1m$1\033[0m"; }
pass() { echo -e "\033[1;32m[OK]\033[0m $1"; }
warn() { echo -e "\033[1;33m[WARN]\033[0m $1"; }
fail() { echo -e "\033[1;31m[FAIL]\033[0m $1"; }

die() {
  echo "Error: $*" >&2
  exit 1
}

usage() {
  cat <<EOF
Usage: ${SELF} <aws|addons|dns-check|rest> [options]

Bring up the stack on an empty account in explicit phases, in this order:
  aws        Phase 1: VPC, ECR, EKS, RDS, media buckets (terraform apply -target)
  addons     Phase 2: ingress-nginx and its load balancer, cert-manager, metrics-server,
             cluster-autoscaler (terraform apply -target); then prints the DNS records to create
  dns-check  Phase 3: check that every public host resolves to the ingress load balancer
  rest       Phase 4: check DNS, then a plain full terraform apply (certificates, Jenkins,
             Argo CD, monitoring and everything else)

Options:
  --plan-only        Run terraform plan instead of apply; skip the pause and DNS checks
  --skip-dns-check   rest: do not check DNS first (for example, to test through port-forward)
  -h, --help         Show this help

Any phase can be run again. On an infrastructure that is already deployed,
use plain terraform plan / terraform apply instead.
EOF
}

tf() {
  terraform -chdir="$REPO_ROOT" "$@"
}

require_tools() {
  local tool
  for tool in terraform jq dig aws; do
    command -v "$tool" >/dev/null 2>&1 || die "'${tool}' is not installed."
  done
}

load_state() {
  STATE_LIST=$(tf state list 2>/dev/null) || die "terraform state list failed. Run terraform init first (see docs/DEPLOYMENT.md)."
}

in_state() {
  grep -qxF "$1" <<<"$STATE_LIST"
}

# Значення виразу з конфігурації та state, без звернень до API. Порожньо, якщо невідоме.
tf_eval() {
  # console пише помилки сусідніх виразів у stderr, але значення в stdout дає; дивимось лише на stdout
  local out
  out=$(echo "jsonencode($1)" | tf console 2>/dev/null | tail -n 1 || true)
  [[ "$out" == "(known after apply)" ]] && return 0
  jq -r 'fromjson | if type == "string" then . else tojson end' <<<"$out" 2>/dev/null || true
}

ingress_hostname() {
  in_state "$INGRESS_DATA_ADDR" || return 0
  tf_eval "module.cluster_addons.ingress_elb_hostname"
}

# Публічні імена (по одному на рядок), без EXCLUDED_HOSTS, у глобальну PUBLIC_HOSTS.
# Викликати в основному процесі, не в $(...) чи <(...): інакше die завершить лише підоболонку.
load_public_hosts() {
  local json excluded
  json=$(tf_eval "local.hosts")
  [[ -n "$json" ]] || die "Cannot read local.hosts from the configuration (terraform console failed; is the state locked?)."
  excluded=$(printf '%s\n' "${EXCLUDED_HOSTS[@]}" | jq -R . | jq -s .)
  PUBLIC_HOSTS=$(jq -r --argjson excluded "$excluded" \
    'to_entries[] | select(.key as $k | $excluded | index($k) | not) | .value' <<<"$json") \
    || die "Cannot parse local.hosts."
  [[ -n "$PUBLIC_HOSTS" ]] || die "local.hosts has no public hosts."
}

# --- Перевірки порядку фаз -------------------------------------------------

require_state_bucket() {
  in_state "$STATE_BUCKET_ADDR" && return 0
  local msg="The state bucket is not in the Terraform state. Import it first (docs/DEPLOYMENT.md, \"Import the state bucket\"), or the final phase 'rest' will fail trying to create it."
  if [[ "$PLAN_ONLY" == true ]]; then
    warn "$msg"
  else
    die "$msg"
  fi
}

require_cluster() {
  local addr
  for addr in "$CLUSTER_ADDR" "${NODEGROUP_ADDRS[@]}"; do
    in_state "$addr" || die "${addr} is not created yet. Run '${SELF} aws' first."
  done
}

require_addons() {
  require_cluster
  in_state "$CERT_MANAGER_ADDR" || die "cert-manager is not installed yet. Run '${SELF} addons' first."
  [[ -n "$(ingress_hostname)" ]] \
    || die "The ingress load balancer hostname is not known yet. Run '${SELF} addons' first (or again, if it just finished)."
}

# --- Пауза кластера --------------------------------------------------------

# apply повертає min розміри node group і скасовує паузу scripts/cluster-pause.sh
require_not_paused() {
  if [[ -f "$PAUSE_SNAPSHOT" ]]; then
    die "The cluster is paused (${PAUSE_SNAPSHOT#"${REPO_ROOT}/"} exists). Run 'scripts/cluster-pause.sh resume' first."
  fi
  in_state "$CLUSTER_ADDR" || return 0

  # Регіон береться з тих самих AWS_REGION / профілю, що й у Terraform (provider "aws" без region)
  local cluster min
  cluster=$(tf_eval "module.eks.eks_cluster_name")
  [[ -n "$cluster" ]] || return 0
  min=$(aws eks describe-nodegroup --cluster-name "$cluster" --nodegroup-name general \
    --query 'nodegroup.scalingConfig.minSize' --output text 2>/dev/null || true)
  if [[ "$min" == "0" ]]; then
    die "The cluster is paused (node group 'general' has minSize=0). Run 'scripts/cluster-pause.sh resume' first."
  fi
}

# --- DNS ------------------------------------------------------------------

is_ipv4() {
  grep -E '^[0-9]+(\.[0-9]+){3}$' || true
}

resolve_a() {
  dig +short A "$1" | is_ipv4 | sort -u
}

# Ланцюжок CNAME імені: нижній регістр, без крапки в кінці
resolve_cname_chain() {
  dig +short A "$1" | grep -vE '^[0-9]+(\.[0-9]+){3}$' | sed 's/\.$//' | tr '[:upper:]' '[:lower:]' || true
}

# Ім'я проходить, якщо його ланцюжок CNAME закінчується на LB. Для імені без CNAME (A-записи)
# усі адреси мають належати LB; IP не порівнюються для CNAME, бо адреси ELB змінюються і кешуються окремо.
dns_check() {
  local lb lb_lc lb_addrs host addrs chain last failed=0
  lb=$(ingress_hostname)
  lb_lc=$(tr '[:upper:]' '[:lower:]' <<<"${lb%.}")
  load_public_hosts

  log "Checking that public hosts resolve to ${lb}"
  while read -r host; do
    chain=$(resolve_cname_chain "$host")
    addrs=$(resolve_a "$host")
    last=$(tail -n 1 <<<"$chain")
    if [[ -n "$chain" ]]; then
      if [[ "$last" == "$lb_lc" ]]; then
        pass "${host} -> CNAME ${last}"
        continue
      fi
      fail "${host} is a CNAME to ${last}; expected CNAME ${lb}"
    elif [[ -n "$addrs" ]]; then
      [[ -n "${lb_addrs:-}" ]] || lb_addrs=$(resolve_a "$lb")
      if [[ -n "$lb_addrs" ]] && [[ -z "$(comm -23 <(echo "$addrs") <(echo "$lb_addrs"))" ]]; then
        pass "${host} -> A records ($(paste -sd ' ' <<<"$addrs")), all belong to the load balancer"
        continue
      fi
      fail "${host} has A records [$(paste -sd ' ' <<<"$addrs")] that are not all the load balancer's [$(paste -sd ' ' <<<"${lb_addrs}")]; expected CNAME ${lb}"
    else
      fail "${host} does not resolve; expected CNAME ${lb}"
    fi
    failed=1
  done <<<"$PUBLIC_HOSTS"

  if [[ "$failed" -ne 0 ]]; then
    echo
    echo "Some hosts do not point at the ingress load balancer yet."
    echo "Fix the records listed above, or wait for DNS to propagate, then run '${SELF} dns-check' again."
    return 1
  fi
  pass "All public hosts resolve to the ingress load balancer."
}

print_dns_instructions() {
  local lb host
  lb=$(ingress_hostname)
  [[ -n "$lb" ]] || die "The ingress load balancer hostname is not known yet. Run '${SELF} addons' again."
  load_public_hosts

  cat <<EOF

==================== ACTION REQUIRED: DNS ====================
The ingress load balancer is ready:

  ${lb}

At your domain registrar, create these CNAME records:

EOF
  while read -r host; do
    printf '  %-45s CNAME  %s\n' "$host" "$lb"
  done <<<"$PUBLIC_HOSTS"
  cat <<EOF

(Prometheus has no public record. A records with the load balancer's
current addresses also pass this script's check, but the addresses can
change, and plain terraform plan/apply will warn about them.)

Check each name; the output must start with ${lb}:

EOF
  while read -r host; do
    echo "  dig +short ${host}"
  done <<<"$PUBLIC_HOSTS"
  cat <<EOF

When all names resolve, run the next phase:

  ${SELF} rest

It checks DNS first. To check DNS without applying: ${SELF} dns-check
===============================================================
EOF
}

# --- Terraform --------------------------------------------------------------

run_targeted() {
  local args=() target
  for target in "$@"; do
    args+=("-target=${target}")
  done
  if [[ "$PLAN_ONLY" == true ]]; then
    tf plan "${args[@]}"
  else
    tf apply "${args[@]}"
  fi
}

run_full() {
  if [[ "$PLAN_ONLY" == true ]]; then
    tf plan
  else
    tf apply
  fi
}

# --- Команди ------------------------------------------------------------------

cmd_aws() {
  load_state
  require_state_bucket
  [[ "$PLAN_ONLY" == true ]] || require_not_paused
  log "Phase 1/4: AWS resources"
  run_targeted "${AWS_TARGETS[@]}"
  [[ "$PLAN_ONLY" == true ]] && return 0
  pass "Phase 1 done. Next: ${SELF} addons"
}

cmd_addons() {
  load_state
  require_cluster
  [[ "$PLAN_ONLY" == true ]] || require_not_paused
  log "Phase 2/4: cluster add-ons and the ingress load balancer"
  run_targeted "${ADDONS_TARGETS[@]}"
  [[ "$PLAN_ONLY" == true ]] && return 0
  load_state
  print_dns_instructions
}

cmd_dns_check() {
  load_state
  require_addons
  dns_check
}

cmd_rest() {
  load_state
  require_addons
  if [[ "$PLAN_ONLY" != true ]]; then
    require_not_paused
    if [[ "$SKIP_DNS_CHECK" == true ]]; then
      warn "DNS check skipped (--skip-dns-check). Certificates will not be issued until DNS points at the load balancer."
    else
      dns_check || die "DNS is not ready. Phase 'rest' did not start."
    fi
  fi
  log "Phase 4/4: plain full terraform apply"
  run_full
  [[ "$PLAN_ONLY" == true ]] && return 0
  pass "Bring-up done. From now on, use plain terraform plan / terraform apply."
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      aws|addons|dns-check|rest)
        [[ -z "$COMMAND" ]] || die "Only one phase per run."
        COMMAND="$1"
        ;;
      --plan-only) PLAN_ONLY=true ;;
      --skip-dns-check) SKIP_DNS_CHECK=true ;;
      -h|--help) usage; exit 0 ;;
      *) usage >&2; die "Unknown argument: $1" ;;
    esac
    shift
  done
  [[ -n "$COMMAND" ]] || { usage >&2; exit 1; }
  if [[ "$SKIP_DNS_CHECK" == true && "$COMMAND" != rest ]]; then
    die "--skip-dns-check applies only to 'rest'."
  fi
}

main() {
  parse_args "$@"
  require_tools
  case "$COMMAND" in
    aws) cmd_aws ;;
    addons) cmd_addons ;;
    dns-check) cmd_dns_check ;;
    rest) cmd_rest ;;
  esac
}

main "$@"
