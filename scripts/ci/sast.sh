#!/usr/bin/env sh
set -eu

export PIP_ROOT_USER_ACTION=ignore
export PIP_DISABLE_PIP_VERSION_CHECK=1

RUN_FULL_SCANS="${RUN_FULL_SCANS:-true}"

if [ "${RUN_FULL_SCANS}" = "true" ]; then
  pip install --quiet --no-cache-dir bandit semgrep
else
  pip install --quiet --no-cache-dir bandit
fi

echo "=== Running Bandit (Python AST security check) ==="
bandit -r Django/ -c Django/pyproject.toml -f json -o bandit-report.json || true
bandit -r Django/ -c Django/pyproject.toml --severity-level medium --confidence-level medium

if [ "${RUN_FULL_SCANS}" = "true" ]; then
  echo "=== Running Semgrep (Django / Wagtail / Dockerfile rules) ==="
  semgrep scan \
    --config p/python \
    --config p/django \
    --config p/dockerfile \
    --exclude "Django/mysite/settings/dev.py" \
    --exclude "Django/mysite/settings/test.py" \
    --severity ERROR \
    --error \
    --json-output=semgrep-report.json \
    Django/
else
  echo "=== Skipping Semgrep on dev (add [with scans] to commit message to enable) ==="
fi
