from django.test import TestCase


class PublicUrlTests(TestCase):
    def test_favicon_redirects_to_static_svg(self):
        response = self.client.get("/favicon.ico", follow=False)

        self.assertRedirects(
            response,
            "/static/favicon.svg",
            status_code=301,
            fetch_redirect_response=False,
        )

    def test_unknown_path_uses_wagtail_404(self):
        response = self.client.get("/this-page-does-not-exist/")

        self.assertEqual(response.status_code, 404)
        self.assertContains(response, "Page not found", status_code=404)
