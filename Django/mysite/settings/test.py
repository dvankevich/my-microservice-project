"""Settings for `manage.py test`. SQLite only, no S3."""

from .base import *

DEBUG = False
SECRET_KEY = "test-only-not-a-secret"

ALLOWED_HOSTS = ["*"]

PASSWORD_HASHERS = [
    "django.contrib.auth.hashers.MD5PasswordHasher",
]

EMAIL_BACKEND = "django.core.mail.backends.locmem.EmailBackend"

WAGTAILADMIN_BASE_URL = "http://localhost"
