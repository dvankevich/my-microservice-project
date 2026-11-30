import os

from django.db import connections
from django.db.utils import OperationalError
from django.http import JsonResponse


def healthz(request):
    """Liveness: перевіряє, що процес Django/Gunicorn відповідає на HTTP-запити."""
    return JsonResponse({
        "status": "ok",
        "version": os.getenv("APP_VERSION", "unknown"),
    })


def readyz(request):
    """Readiness: перевіряє підключення до PostgreSQL перед подачею трафіку."""
    try:
        with connections["default"].cursor() as cursor:
            cursor.execute("SELECT 1")
    except OperationalError:
        return JsonResponse({"status": "unavailable", "db": "error"}, status=503)
    return JsonResponse({
        "status": "ready",
        "version": os.getenv("APP_VERSION", "unknown"),
    })
