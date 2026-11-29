#!/usr/bin/env sh
set -eu

export PIP_ROOT_USER_ACTION=ignore
export PIP_DISABLE_PIP_VERSION_CHECK=1

pip install --quiet --no-cache-dir bandit semgrep

echo "=== Running Bandit (Python AST security check) ==="
bandit -r Django/ -c Django/pyproject.toml -f json -o bandit-report.json || true
bandit -r Django/ -c Django/pyproject.toml --severity-level medium --confidence-level medium

echo "=== Running Semgrep (Django / Wagtail / Dockerfile rules) ==="
semgrep scan \
  --config p/python \
  --config p/django \
  --config p/dockerfile \
  --exclude "Django/mysite/settings/dev.py" \
  --severity ERROR \
  --error \
  --json-output=semgrep-report.json \
  Django/
