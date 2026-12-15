import uuid
from django.conf import settings
from django.db import models


class Child(models.Model):
    user = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="children"
    )
    # The id the app gave this child's profile on the device; lets an upload be sent twice
    # without creating a second child.
    client_id = models.UUIDField(unique=True, null=True, blank=True)
    # First name only, and optional (the app shows "Buddy" without one).
    name = models.CharField(max_length=64, blank=True)
    # Catalog umbrella keys the parent picked during setup, in the order picked.
    focus_areas = models.JSONField(default=list, blank=True)
    created = models.DateTimeField(auto_now_add=True)
    updated = models.DateTimeField(auto_now=True)

    def __str__(self):
        return self.name or f"Child {self.pk}"


class SoundProgress(models.Model):
    """Where a child is in one sound's guided levels (mirrors the app's SProgressStore)."""

    child = models.ForeignKey(Child, related_name="sound_progress", on_delete=models.CASCADE)
    sound = models.SlugField(max_length=8)  # "s", later "r", "l", ...
    highest_unlocked_level = models.PositiveSmallIntegerField(default=1)
    # Level number (as text, JSON keys are text) -> first-attempt accuracy 0.0–1.0
    level_accuracy = models.JSONField(default=dict, blank=True)
    # Level number (as text) -> trials in that level's last finished run
    level_trial_counts = models.JSONField(default=dict, blank=True)
    updated = models.DateTimeField(auto_now=True)

    class Meta:
        constraints = [models.UniqueConstraint(fields=["child", "sound"], name="one_progress_per_sound")]

    def __str__(self):
        return f"{self.child} – {self.sound} (level {self.highest_unlocked_level})"


class Trial(models.Model):
    client_trial_id = models.UUIDField(unique=True, default=uuid.uuid4)
    child = models.ForeignKey(Child, related_name="trials", on_delete=models.CASCADE)
    activity_id = models.SlugField()
    level = models.PositiveSmallIntegerField(null=True, blank=True)
    screen_id = models.PositiveIntegerField()
    stimulus_id = models.SlugField(blank=True)
    target_word = models.CharField(max_length=64)
    target_position = models.CharField(max_length=16, blank=True)
    stimulus_type = models.CharField(max_length=16)
    first_attempt_outcome = models.CharField(max_length=16)
    retry_prompted = models.BooleanField(default=False)
    retry_outcome = models.CharField(max_length=16, blank=True)
    attempts = models.PositiveIntegerField(default=1)
    timestamp = models.DateTimeField()
    synced_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-timestamp"]

    def __str__(self):
        return f"{self.child.name} – {self.stimulus_id} ({self.first_attempt_outcome})"
