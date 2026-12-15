from django.contrib import admin
from .models import Child, SoundProgress, Trial


@admin.register(Child)
class ChildAdmin(admin.ModelAdmin):
    list_display = ["name", "user", "focus_areas", "created"]
    search_fields = ["name", "user__email"]


@admin.register(SoundProgress)
class SoundProgressAdmin(admin.ModelAdmin):
    list_display = ["child", "sound", "highest_unlocked_level", "updated"]


@admin.register(Trial)
class TrialAdmin(admin.ModelAdmin):
    list_display = [
        "child", "activity_id", "stimulus_id", "target_word",
        "first_attempt_outcome", "retry_prompted", "timestamp",
    ]
    list_filter = ["activity_id", "first_attempt_outcome", "target_position"]
    date_hierarchy = "timestamp"
