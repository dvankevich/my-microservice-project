#!/usr/bin/env sh
set -eu

if ! command -v gitleaks >/dev/null 2>&1; then
  apk add --no-cache curl tar >/dev/null
  curl -sSfL https://github.com/gitleaks/gitleaks/releases/download/v8.21.2/gitleaks_8.21.2_linux_x64.tar.gz \
    | tar -xz -C /usr/local/bin gitleaks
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
  --skip-check-update \
  --skip-dirs .terraform \
  --helm-set createSecrets=false \
  --severity HIGH,CRITICAL \
  --format json \
  --output trivy-iac-report.json \
  .

# shellcheck disable=SC2086
trivy config \
  ${trivy_ignore} \
  --skip-check-update \
  --skip-dirs .terraform \
  --helm-set createSecrets=false \
  --severity CRITICAL \
  --exit-code 1 \
  .
