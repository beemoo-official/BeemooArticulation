from django.urls import path

from . import views

urlpatterns = [
    path("signup/", views.SignUpView.as_view(), name="auth-signup"),
    path("signin/", views.SignInView.as_view(), name="auth-signin"),
    path("signout/", views.SignOutView.as_view(), name="auth-signout"),
    path("me/", views.MeView.as_view(), name="auth-me"),
    path("email/start/", views.EmailCodeStartView.as_view(), name="auth-email-start"),
    path("email/verify/", views.EmailCodeVerifyView.as_view(), name="auth-email-verify"),
    path("email/link/", views.EmailLinkVerifyView.as_view(), name="auth-email-link"),
    path("apple/", views.AppleSignInView.as_view(), name="auth-apple"),
    path("google/", views.GoogleSignInView.as_view(), name="auth-google"),
    path("delete-account/", views.DeleteAccountView.as_view(), name="auth-delete-account"),
    path("apple-account/", views.AppleAccountSignInView.as_view(), name="auth-apple-account"),
    path("apple-account/link/", views.LinkAppleAccountView.as_view(), name="auth-apple-account-link"),
]
