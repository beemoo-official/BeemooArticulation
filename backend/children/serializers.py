from rest_framework import serializers
from .models import Child, SoundProgress, Trial

MAX_FOCUS_AREAS = 10


def clean_focus_areas(value):
    if not isinstance(value, list) or len(value) > MAX_FOCUS_AREAS:
        raise serializers.ValidationError("Send a list of up to 10 category keys.")
    keys = []
    for item in value:
        if not isinstance(item, str) or not item or len(item) > 50:
            raise serializers.ValidationError("Each category key must be a short piece of text.")
        if item not in keys:
            keys.append(item)
    return keys


class SoundProgressSerializer(serializers.ModelSerializer):
    highestUnlockedLevel = serializers.IntegerField(source="highest_unlocked_level", min_value=1, max_value=99)
    levelAccuracy = serializers.DictField(source="level_accuracy", child=serializers.FloatField(min_value=0, max_value=1),
                                          required=False, default=dict)
    levelTrialCounts = serializers.DictField(source="level_trial_counts", child=serializers.IntegerField(min_value=0),
                                             required=False, default=dict)

    class Meta:
        model = SoundProgress
        fields = ["sound", "highestUnlockedLevel", "levelAccuracy", "levelTrialCounts", "updated"]
        read_only_fields = ["updated"]
        # The (child, sound) uniqueness is handled by the import's merge, not by the serializer.
        validators = []

    def validate_levelAccuracy(self, value):
        return self._level_keys(value)

    def validate_levelTrialCounts(self, value):
        return self._level_keys(value)

    @staticmethod
    def _level_keys(value):
        for key in value:
            if not str(key).isdigit() or not 1 <= int(key) <= 99:
                raise serializers.ValidationError("Level keys must be level numbers.")
        return {str(int(k)): v for k, v in value.items()}


class ChildSerializer(serializers.ModelSerializer):
    clientId = serializers.UUIDField(source="client_id", required=False, allow_null=True)
    focusAreas = serializers.JSONField(source="focus_areas", required=False)
    progress = SoundProgressSerializer(source="sound_progress", many=True, read_only=True)

    class Meta:
        model = Child
        fields = ["id", "clientId", "name", "focusAreas", "progress", "created", "updated"]
        read_only_fields = ["id", "created", "updated"]
        validators = []  # client_id uniqueness is checked per parent in the views

    def validate_name(self, value):
        # Same cleanup as the app: collapse spaces, at most 20 characters.
        return " ".join(value.split())[:20]

    def validate_focusAreas(self, value):
        return clean_focus_areas(value)


class TrialSerializer(serializers.ModelSerializer):
    clientTrialId = serializers.UUIDField(source="client_trial_id")
    activityId = serializers.SlugField(source="activity_id")
    screenId = serializers.IntegerField(source="screen_id")
    stimulusId = serializers.SlugField(source="stimulus_id", required=False, allow_blank=True)
    targetWord = serializers.CharField(source="target_word")
    targetPosition = serializers.CharField(source="target_position", required=False, allow_blank=True)
    stimulusType = serializers.CharField(source="stimulus_type")
    firstAttemptOutcome = serializers.CharField(source="first_attempt_outcome")
    retryPrompted = serializers.BooleanField(source="retry_prompted", default=False)
    retryOutcome = serializers.CharField(source="retry_outcome", required=False, allow_blank=True)

    class Meta:
        model = Trial
        fields = [
            "clientTrialId", "activityId", "level", "screenId",
            "stimulusId", "targetWord", "targetPosition", "stimulusType",
            "firstAttemptOutcome", "retryPrompted", "retryOutcome",
            "attempts", "timestamp",
        ]

    def create(self, validated_data):
        """Saves a trial; the same trial sent again (a retry) updates it instead of duplicating."""
        child = self.context["child"]
        existing = Trial.objects.filter(client_trial_id=validated_data["client_trial_id"]).first()
        if existing is not None:
            if existing.child_id != child.id:
                # Belongs to another child: never move or overwrite it.
                return existing
            for k, v in validated_data.items():
                setattr(existing, k, v)
            existing.save()
            return existing
        validated_data["child"] = child
        return Trial.objects.create(**validated_data)


class ProgressSerializer(serializers.Serializer):
    activityId = serializers.CharField()
    level = serializers.IntegerField(allow_null=True)
    totalTrials = serializers.IntegerField()
    correctFirst = serializers.IntegerField()
    accuracy = serializers.FloatField()
