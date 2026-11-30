from home.models import HomePage

from wagtail.test.utils import WagtailPageTestCase


class SearchTests(WagtailPageTestCase):
    def setUp(self):
        self.home = HomePage.objects.get(slug="home")

    def _add_page(self, title):
        page = HomePage(title=title)
        self.home.add_child(instance=page)
        return page

    def test_empty_query_renders_form_without_no_results(self):
        response = self.client.get("/search/")

        self.assertEqual(response.status_code, 200)
        self.assertTemplateUsed(response, "search/search.html")
        self.assertNotContains(response, "No results found")
        self.assertEqual(len(response.context["search_results"]), 0)
        self.assertIsNone(response.context["search_query"])

    def test_search_finds_published_page_and_skips_draft(self):
        self._add_page("Xylophoneqa visible")
        hidden = self._add_page("Xylophoneqa hidden")
        hidden.unpublish()

        response = self.client.get("/search/", {"query": "Xylophoneqa"})

        self.assertEqual(response.status_code, 200)
        titles = [page.title for page in response.context["search_results"]]
        self.assertIn("Xylophoneqa visible", titles)
        self.assertNotIn("Xylophoneqa hidden", titles)

    def test_non_integer_page_falls_back_to_first_page(self):
        self._add_page("Xylophoneqa visible")

        response = self.client.get("/search/", {"query": "Xylophoneqa", "page": "abc"})

        self.assertEqual(response.context["search_results"].number, 1)

    def test_pagination_and_out_of_range_page(self):
        for number in range(1, 12):
            self._add_page(f"Xylophoneqa {number:02d}")

        first = self.client.get("/search/", {"query": "Xylophoneqa"})
        self.assertEqual(len(first.context["search_results"]), 10)
        self.assertTrue(first.context["search_results"].has_next())
        self.assertContains(first, "Next")
        self.assertNotContains(first, "Previous")

        second = self.client.get("/search/", {"query": "Xylophoneqa", "page": "2"})
        self.assertEqual(len(second.context["search_results"]), 1)
        self.assertFalse(second.context["search_results"].has_next())
        self.assertContains(second, "Previous")
        self.assertNotContains(second, "Next")

        beyond = self.client.get("/search/", {"query": "Xylophoneqa", "page": "999"})
        self.assertEqual(beyond.context["search_results"].number, 2)
