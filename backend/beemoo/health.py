"""GET /healthz — for AWS's load balancer: 200 when the server can reach its database, else 503."""
from django.db import connection
from django.http import JsonResponse


class HealthCheckMiddleware:
    def __init__(self, get_response):
        self.get_response = get_response

    def __call__(self, request):
        if request.path == "/healthz":
            try:
                with connection.cursor() as cursor:
                    cursor.execute("SELECT 1")
            except Exception:
                return JsonResponse({"status": "database unreachable"}, status=503)
            return JsonResponse({"status": "ok"})
        return self.get_response(request)
