#!/usr/bin/env sh
set -eu

TRIVY_VERSION="0.76.2"
GITLEAKS_VERSION="8.21.2"

apk add --no-cache curl tar git >/dev/null

if ! command -v gitleaks >/dev/null 2>&1; then
  curl -sSfL "https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz" \
    | tar -xz -C /usr/local/bin gitleaks
fi

if ! command -v trivy >/dev/null 2>&1; then
  curl -sSfL "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/trivy_${TRIVY_VERSION}_Linux-64bit.tar.gz" \
    | tar -xz -C /usr/local/bin trivy
fi

# Контейнер sec-scan працює від root, а WORKSPACE належить UID 1000 (jenkins)
git config --global --add safe.directory "${WORKSPACE:-$(pwd)}"

gitleaks_cfg=""
if [ -f .gitleaks.toml ]; then
  gitleaks_cfg="--config=.gitleaks.toml"
fi

trivy_ignore=""
if [ -f .trivyignore ]; then
  trivy_ignore="--ignorefile=.trivyignore"
fi

echo "=== 1. Scanning Git history for leaked secrets (Gitleaks) ==="
# shellcheck disable=SC2086
gitleaks detect \
  --source . \
  ${gitleaks_cfg} \
  --report-format json \
  --report-path gitleaks-report.json \
  --verbose

echo "=== 2. Scanning Helm, Terraform & Dockerfile manifests (Trivy IaC) ==="
# shellcheck disable=SC2086
trivy config \
  ${trivy_ignore} \
  --skip-dirs .terraform \
  --helm-set createSecrets=false \
  --severity HIGH,CRITICAL \
  --format json \
  --output trivy-iac-report.json \
  .

# shellcheck disable=SC2086
trivy config \
  ${trivy_ignore} \
  --skip-dirs .terraform \
  --helm-set createSecrets=false \
  --severity CRITICAL \
  --exit-code 1 \
  .
  