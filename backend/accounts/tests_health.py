"""The load balancer's health check."""
from django.test import TestCase, override_settings


class HealthCheckTests(TestCase):
    def test_ok_when_the_database_answers(self):
        r = self.client.get("/healthz")
        self.assertEqual(r.status_code, 200)
        self.assertEqual(r.json(), {"status": "ok"})

    @override_settings(ALLOWED_HOSTS=["api.beemoo.com"])
    def test_works_with_the_servers_private_address_as_host(self):
        # AWS's load balancer checks each server by its private IP, which isn't an allowed host.
        self.assertEqual(self.client.get("/healthz", HTTP_HOST="10.0.1.23:8000").status_code, 200)
        self.assertEqual(self.client.get("/api/v1/auth/me/", HTTP_HOST="10.0.1.23:8000").status_code, 400)
