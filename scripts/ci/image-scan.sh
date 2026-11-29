#!/bin/sh
set -eu

: "${ECR_REPO_URL:?Змінна ECR_REPO_URL не задана}"
: "${IMAGE_TAG:?Змінна IMAGE_TAG не задана}"

IMAGE_REF="${ECR_REPO_URL}:${IMAGE_TAG}"
CACHE_DIR="/tmp/.trivy-cache"
REPORT_FILE="trivy-image-report.json"

echo "=== Scanning container image: ${IMAGE_REF} ==="

# 1. Вивід у лог лише виправних HIGH та CRITICAL вразливостей
trivy image \
  --cache-dir "${CACHE_DIR}" \
  --scanners vuln \
  --severity HIGH,CRITICAL \
  --ignore-unfixed \
  --format table \
  --exit-code 0 \
  "${IMAGE_REF}"

# 2. Збереження JSON-звіту та блокування білду при виправних CRITICAL вразливостях
trivy image \
  --cache-dir "${CACHE_DIR}" \
  --scanners vuln \
  --severity CRITICAL \
  --ignore-unfixed \
  --format json \
  --output "${REPORT_FILE}" \
  --exit-code 1 \
  "${IMAGE_REF}"

echo "=== Container image scan passed (no fixable CRITICAL vulnerabilities) ==="
