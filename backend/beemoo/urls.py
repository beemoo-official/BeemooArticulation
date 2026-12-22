from django.conf import settings
from django.conf.urls.static import static
from django.contrib import admin
from django.urls import include, path
from drf_spectacular.views import SpectacularAPIView, SpectacularSwaggerView

from accounts.views import AppleNotificationView, ApplePurchaseView, AppleSubscriptionAccountView

urlpatterns = [
    path("api/v1/", include("catalog.urls")),
    path("api/v1/", include("children.urls")),
    path("api/v1/auth/", include("accounts.urls")),
    path("api/v1/purchases/apple/", ApplePurchaseView.as_view(), name="purchase-apple"),
    path("api/v1/purchases/apple/notifications/", AppleNotificationView.as_view(), name="purchase-apple-notifications"),
    path("api/v1/purchases/apple/account/", AppleSubscriptionAccountView.as_view(), name="purchase-apple-account"),
]

# The API's map (schema and docs page) is for development only: on AWS it would hand anyone a
# list of every endpoint.
if settings.DEBUG:
    urlpatterns += [
        path("api/v1/schema/", SpectacularAPIView.as_view(), name="schema"),
        path("api/v1/docs/", SpectacularSwaggerView.as_view(url_name="schema"), name="swagger-ui"),
    ]

# Django's admin: on locally; on AWS only if DJANGO_ADMIN_ENABLED=1 (off by default).
if settings.ADMIN_ENABLED:
    urlpatterns.insert(0, path("admin/", admin.site.urls))

if settings.DEBUG:
    urlpatterns += static(settings.MEDIA_URL, document_root=settings.MEDIA_ROOT)
