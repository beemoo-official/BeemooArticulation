from django.urls import path

from . import views

urlpatterns = [
    path("signin/", views.SignInView.as_view(), name="auth-signin"),
    path("signout/", views.SignOutView.as_view(), name="auth-signout"),
    path("me/", views.MeView.as_view(), name="auth-me"),
    path("email/signup/", views.EmailSignUpView.as_view(), name="auth-email-signup"),
    path("email/signup/confirm/", views.SignUpConfirmView.as_view(), name="auth-email-signup-confirm"),
    path("email/start/", views.EmailCodeStartView.as_view(), name="auth-email-start"),
    path("email/verify/", views.EmailCodeVerifyView.as_view(), name="auth-email-verify"),
    path("password/reset/", views.PasswordResetStartView.as_view(), name="auth-password-reset"),
    path("password/reset/confirm/", views.PasswordResetConfirmView.as_view(), name="auth-password-reset-confirm"),
    path("apple/", views.AppleSignInView.as_view(), name="auth-apple"),
    path("google/", views.GoogleSignInView.as_view(), name="auth-google"),
    path("delete-account/", views.DeleteAccountView.as_view(), name="auth-delete-account"),
]
