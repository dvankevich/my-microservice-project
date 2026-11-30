#!/bin/sh
set -eu

: "${DAST_TARGET_URL:?Змінна DAST_TARGET_URL не задана}"
: "${IMAGE_TAG:?Змінна IMAGE_TAG не задана}"

echo "=== Waiting for ${DAST_TARGET_URL} to deploy version ${IMAGE_TAG} ==="

python3 - <<'PY'
import json
import os
import sys
import time
import urllib.error
import urllib.request

target = os.environ["DAST_TARGET_URL"].rstrip("/") + "/readyz/"
expected_tag = os.environ["IMAGE_TAG"]
timeout_sec = 300
interval_sec = 10
deadline = time.time() + timeout_sec
attempt = 0

while time.time() < deadline:
    attempt += 1
    try:
        req = urllib.request.Request(target, headers={"User-Agent": "Jenkins-DAST-Waiter/1.0"})
        with urllib.request.urlopen(req, timeout=5) as resp:
            status = resp.status
            body = json.loads(resp.read().decode("utf-8"))
            current_ver = body.get("version", "unknown")
            if status == 200 and body.get("status") == "ready" and current_ver == expected_tag:
                print(f"[{attempt}] Ready! Deployed version matches {expected_tag}.")
                sys.exit(0)
            print(f"[{attempt}] HTTP {status}, deployed version={current_ver}, waiting for {expected_tag}...")
    except (urllib.error.URLError, TimeoutError, json.JSONDecodeError) as exc:
        print(f"[{attempt}] Endpoint not ready yet ({exc}), retrying in {interval_sec}s...")
    time.sleep(interval_sec)

print(f"ERROR: Timed out after {timeout_sec}s waiting for {expected_tag} on {target}", file=sys.stderr)
sys.exit(1)
PY

echo "=== Running OWASP ZAP Baseline Scan against ${DAST_TARGET_URL} ==="

mkdir -p /zap/wrk
ZAP_CONFIG_ARGS=""
if [ -f .zap/rules.tsv ]; then
  cp -f .zap/rules.tsv /zap/wrk/rules.tsv
  ZAP_CONFIG_ARGS="-c rules.tsv"
fi

set +e
# shellcheck disable=SC2086
zap-baseline.py \
  -t "${DAST_TARGET_URL}" \
  ${ZAP_CONFIG_ARGS} \
  -r zap-report.html \
  -J zap-report.json \
  -I \
  -z "-Xmx512m"
ZAP_EXIT=$?
set -e

cp -f /zap/wrk/zap-report.html ./zap-report.html 2>/dev/null || true
cp -f /zap/wrk/zap-report.json ./zap-report.json 2>/dev/null || true

if [ "${ZAP_EXIT}" -ne 0 ]; then
  echo "=== OWASP ZAP failed with exit code ${ZAP_EXIT} ==="
  exit "${ZAP_EXIT}"
fi

echo "=== OWASP ZAP Baseline Scan completed (no FAIL alerts) ==="
