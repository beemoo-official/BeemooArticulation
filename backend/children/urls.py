from django.urls import path
from . import views

urlpatterns = [
    path("children/", views.ChildListView.as_view(), name="child-list"),
    path("children/import/", views.ImportView.as_view(), name="child-import"),
    path("children/delete/", views.DeleteChildDataView.as_view(), name="child-delete-data"),
    path("children/<int:child_id>/", views.ChildDetailView.as_view(), name="child-detail"),
    path("children/<int:child_id>/trials/", views.TrialBatchView.as_view(), name="trial-batch"),
    path("children/<int:child_id>/progress/", views.ProgressView.as_view(), name="progress"),
]
