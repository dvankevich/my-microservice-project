import os
from unittest import mock

from django.db.utils import OperationalError
from django.test import SimpleTestCase, TestCase


class HealthzTests(SimpleTestCase):
    """Liveness does not touch the database."""

    def test_healthz_ok_without_version(self):
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("APP_VERSION", None)
            response = self.client.get("/healthz/")

        self.assertEqual(response.status_code, 200)
        self.assertJSONEqual(
            response.content,
            {"status": "ok", "version": "unknown"},
        )

    def test_healthz_reports_app_version(self):
        with mock.patch.dict(os.environ, {"APP_VERSION": "dev-7"}):
            response = self.client.get("/healthz/")

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["version"], "dev-7")


class ReadyzTests(TestCase):
    def test_readyz_ok_reports_version(self):
        with mock.patch.dict(os.environ, {"APP_VERSION": "dev-7"}):
            response = self.client.get("/readyz/")

        self.assertEqual(response.status_code, 200)
        self.assertJSONEqual(
            response.content,
            {"status": "ready", "version": "dev-7"},
        )

    def test_readyz_returns_503_when_database_is_down(self):
        with mock.patch("mysite.health.connections") as connections:
            cursor = connections["default"].cursor.return_value.__enter__.return_value
            cursor.execute.side_effect = OperationalError("down")
            response = self.client.get("/readyz/")

        self.assertEqual(response.status_code, 503)
        self.assertJSONEqual(
            response.content,
            {"status": "unavailable", "db": "error"},
        )
