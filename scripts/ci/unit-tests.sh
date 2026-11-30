#!/usr/bin/env sh
set -eu

export PIP_ROOT_USER_ACTION=ignore
export PIP_DISABLE_PIP_VERSION_CHECK=1

echo "=== Installing application dependencies ==="
pip install --quiet --no-cache-dir -r Django/requirements.txt

echo "=== Running Django / Wagtail unit tests ==="
cd Django
DJANGO_SETTINGS_MODULE=mysite.settings.test python manage.py test --noinput home search mysite
