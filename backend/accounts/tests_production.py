"""Production-only behaviour: what's hidden on AWS, and the shared cache for rate limits."""
import importlib

from django.test import SimpleTestCase, TestCase, override_settings
from django.urls import clear_url_caches

import beemoo.urls


def _reload_urls():
    clear_url_caches()
    importlib.reload(beemoo.urls)


class HiddenOnAwsTests(SimpleTestCase):
    def tearDown(self):
        _reload_urls()   # back to the test settings' URLs

    @override_settings(DEBUG=False, ADMIN_ENABLED=False)
    def test_api_map_and_admin_are_gone_in_production(self):
        _reload_urls()
        self.assertEqual(self.client.get("/api/v1/docs/").status_code, 404)
        self.assertEqual(self.client.get("/api/v1/schema/").status_code, 404)
        self.assertEqual(self.client.get("/admin/").status_code, 404)
        self.assertEqual(self.client.get("/api/v1/auth/me/").status_code, 401)   # the API itself is there

    @override_settings(DEBUG=True, ADMIN_ENABLED=True)
    def test_still_there_for_local_development(self):
        _reload_urls()
        self.assertEqual(self.client.get("/api/v1/docs/").status_code, 200)
        self.assertEqual(self.client.get("/admin/").status_code, 302)   # to the admin login


@override_settings(CACHES={"default": {"BACKEND": "django.core.cache.backends.db.DatabaseCache",
                                       "LOCATION": "django_cache"}})
class SharedRateLimitTests(TestCase):
    """With the database cache (as on AWS), separate worker processes share one count: here a
    second, fresh cache connection stands in for another worker."""

    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        from django.core.management import call_command
        call_command("createcachetable", verbosity=0)

    def test_tries_are_counted_across_workers(self):
        from django.core.cache import caches
        from django.core.cache.backends.db import DatabaseCache
        caches["default"].set("throttle_auth_1.2.3.4", [1, 2, 3])
        other_worker = DatabaseCache("django_cache", {})
        self.assertEqual(other_worker.get("throttle_auth_1.2.3.4"), [1, 2, 3])

    def test_sign_in_limit_holds_with_the_database_cache(self):
        from django.core.cache import cache
        cache.clear()
        codes = [self.client.post("/api/v1/auth/signin/", {"email": "x@example.com", "password": "nope"},
                                  format="json", REMOTE_ADDR="9.9.9.9").status_code for _ in range(12)]
        self.assertIn(429, codes)
        self.assertEqual(codes[:10].count(429), 0)


class EmailMustReallySendTests(SimpleTestCase):
    """On AWS the server must not start with an email backend that doesn't send (sign-in codes
    would go to the server log instead of the parent)."""

    def run_check(self):
        from accounts.checks import email_really_sends
        return [e.id for e in email_really_sends(None)]

    @override_settings(DEBUG=False, MAILERS={"default": {"BACKEND": "django.core.mail.backends.console.EmailBackend"}})
    def test_console_email_stops_production(self):
        self.assertEqual(self.run_check(), ["beemoo.E001"])

    @override_settings(DEBUG=False, MAILERS={"default": {"BACKEND": "django.core.mail.backends.smtp.EmailBackend",
                                                         "OPTIONS": {"password": "not-set"}}})
    def test_sendgrid_without_its_key_stops_production(self):
        self.assertEqual(self.run_check(), ["beemoo.E002"])

    @override_settings(DEBUG=False, MAILERS={"default": {"BACKEND": "django.core.mail.backends.smtp.EmailBackend",
                                                         "OPTIONS": {"password": "SG.example"}}})
    def test_sendgrid_with_a_key_is_fine(self):
        self.assertEqual(self.run_check(), [])

    @override_settings(DEBUG=True, MAILERS={"default": {"BACKEND": "django.core.mail.backends.console.EmailBackend"}})
    def test_local_development_keeps_the_console(self):
        self.assertEqual(self.run_check(), [])

    def test_settings_build_the_sendgrid_mailer(self):
        import os
        import importlib
        import beemoo.settings as s
        env = {"EMAIL_BACKEND": "django.core.mail.backends.smtp.EmailBackend", "EMAIL_HOST_PASSWORD": "SG.example"}
        old = {k: os.environ.get(k) for k in env}
        os.environ.update(env)
        try:
            importlib.reload(s)
            opts = s.MAILERS["default"]["OPTIONS"]
            self.assertEqual((opts["host"], opts["port"], opts["username"], opts["password"], opts["use_tls"]),
                             ("smtp.sendgrid.net", 587, "apikey", "SG.example", True))
        finally:
            for k, v in old.items():
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v
            importlib.reload(s)
