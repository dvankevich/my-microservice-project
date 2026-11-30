import os
from unittest import mock

from django.test import SimpleTestCase

from mysite.settings.s3 import apply_s3_media_storage

FILESYSTEM_BACKEND = "django.core.files.storage.FileSystemStorage"
STATIC_BACKEND = "django.contrib.staticfiles.storage.StaticFilesStorage"
S3_BACKEND = "storages.backends.s3.S3Storage"


def base_settings():
    return {
        "INSTALLED_APPS": ["home", "wagtail"],
        "STORAGES": {
            "default": {"BACKEND": FILESYSTEM_BACKEND},
            "staticfiles": {"BACKEND": STATIC_BACKEND},
        },
        "MEDIA_URL": "/media/",
    }


class ApplyS3MediaStorageTests(SimpleTestCase):
    def test_missing_bucket_keeps_filesystem_storage(self):
        settings = base_settings()
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("AWS_STORAGE_BUCKET_NAME", None)
            apply_s3_media_storage(settings)

        self.assertEqual(settings["STORAGES"]["default"]["BACKEND"], FILESYSTEM_BACKEND)
        self.assertEqual(settings["STORAGES"]["staticfiles"]["BACKEND"], STATIC_BACKEND)
        self.assertEqual(settings["MEDIA_URL"], "/media/")
        self.assertNotIn("storages", settings["INSTALLED_APPS"])

    def test_blank_bucket_keeps_filesystem_storage(self):
        settings = base_settings()
        with mock.patch.dict(os.environ, {"AWS_STORAGE_BUCKET_NAME": "   "}):
            apply_s3_media_storage(settings)

        self.assertEqual(settings["STORAGES"]["default"]["BACKEND"], FILESYSTEM_BACKEND)
        self.assertEqual(settings["MEDIA_URL"], "/media/")
        self.assertNotIn("storages", settings["INSTALLED_APPS"])

    def test_bucket_switches_default_storage_to_s3(self):
        settings = base_settings()
        with mock.patch.dict(
            os.environ,
            {
                "AWS_STORAGE_BUCKET_NAME": "wagtail-media-lesson5",
                "AWS_S3_CUSTOM_DOMAIN": "",
                "AWS_QUERYSTRING_AUTH": "False",
            },
            clear=False,
        ):
            os.environ.pop("AWS_S3_REGION_NAME", None)
            apply_s3_media_storage(settings)

        self.assertEqual(settings["STORAGES"]["default"]["BACKEND"], S3_BACKEND)
        self.assertEqual(settings["STORAGES"]["staticfiles"]["BACKEND"], STATIC_BACKEND)
        self.assertEqual(
            settings["MEDIA_URL"],
            "https://wagtail-media-lesson5.s3.eu-central-1.amazonaws.com/",
        )
        self.assertIsNone(settings["AWS_DEFAULT_ACL"])
        self.assertFalse(settings["AWS_QUERYSTRING_AUTH"])
        self.assertEqual(settings["INSTALLED_APPS"].count("storages"), 1)

    def test_custom_domain_and_querystring_auth(self):
        settings = base_settings()
        with mock.patch.dict(
            os.environ,
            {
                "AWS_STORAGE_BUCKET_NAME": "wagtail-media-lesson5",
                "AWS_S3_REGION_NAME": "eu-west-1",
                "AWS_S3_CUSTOM_DOMAIN": "media.example.com",
                "AWS_QUERYSTRING_AUTH": "True",
            },
        ):
            apply_s3_media_storage(settings)

        self.assertEqual(settings["MEDIA_URL"], "https://media.example.com/")
        self.assertEqual(settings["AWS_S3_CUSTOM_DOMAIN"], "media.example.com")
        self.assertEqual(settings["AWS_S3_REGION_NAME"], "eu-west-1")
        self.assertTrue(settings["AWS_QUERYSTRING_AUTH"])

    def test_second_call_does_not_duplicate_storages_app(self):
        settings = base_settings()
        env = {
            "AWS_STORAGE_BUCKET_NAME": "wagtail-media-lesson5",
            "AWS_S3_REGION_NAME": "eu-central-1",
            "AWS_S3_CUSTOM_DOMAIN": "",
            "AWS_QUERYSTRING_AUTH": "False",
        }
        with mock.patch.dict(os.environ, env):
            apply_s3_media_storage(settings)
            apply_s3_media_storage(settings)

        self.assertEqual(settings["INSTALLED_APPS"].count("storages"), 1)
