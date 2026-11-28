#!/usr/bin/env sh
set -eu

if [ -z "${ECR_REPO_URL:-}" ]; then
  echo "ECR_REPO_URL is empty" >&2
  exit 1
fi

if [ -z "${IMAGE_TAG:-}" ]; then
  echo "IMAGE_TAG is empty" >&2
  exit 1
fi

destinations="--destination=${ECR_REPO_URL}:${IMAGE_TAG}"
if [ "${PUSH_LATEST:-false}" = "true" ]; then
  destinations="${destinations} --destination=${ECR_REPO_URL}:latest"
fi

# shellcheck disable=SC2086
/kaniko/executor \
  --context="${WORKSPACE}/Django" \
  --dockerfile="${WORKSPACE}/Django/Dockerfile" \
  ${destinations} \
  --snapshot-mode=redo \
  --use-new-run \
  --compressed-caching=false
