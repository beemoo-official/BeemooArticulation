from django.contrib import admin

from .models import AppleSubscription, AuthToken, EmailSignInCode, ParentProfile, SubscriptionLink


@admin.register(ParentProfile)
class ParentProfileAdmin(admin.ModelAdmin):
    list_display = ["user", "country", "marketing_emails", "marketing_basis", "marketing_updated_at"]
    list_filter = ["marketing_emails", "marketing_basis", "country"]
    search_fields = ["user__email"]


@admin.register(AuthToken)
class AuthTokenAdmin(admin.ModelAdmin):
    list_display = ["user", "device_name", "created", "last_used"]
    search_fields = ["user__email"]
    readonly_fields = ["key_hash"]


@admin.register(EmailSignInCode)
class EmailSignInCodeAdmin(admin.ModelAdmin):
    list_display = ["email", "created", "expires_at", "used_at", "wrong_guesses"]
    search_fields = ["email"]
    readonly_fields = ["code_hash", "salt", "link_hash"]


class SubscriptionLinkInline(admin.TabularInline):
    model = SubscriptionLink
    extra = 0
    raw_id_fields = ["user"]
    readonly_fields = ["created"]


@admin.register(AppleSubscription)
class AppleSubscriptionAdmin(admin.ModelAdmin):
    list_display = ["product_id", "original_transaction_id", "environment", "expires_at", "revoked_at", "updated"]
    list_filter = ["environment", "product_id"]
    search_fields = ["original_transaction_id", "accounts__email"]
    inlines = [SubscriptionLinkInline]
