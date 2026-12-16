from django.db import IntegrityError, transaction
from django.db.models import Count, Q
from django.shortcuts import get_object_or_404
from rest_framework import permissions, serializers, status
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.permissions import CanStoreChildData

from .models import Child, SoundProgress
from .serializers import (
    ChildSerializer,
    ProgressSerializer,
    SoundProgressSerializer,
    TrialSerializer,
)

MAX_TRIALS_PER_UPLOAD = 5000


def own_child(request, child_id):
    """The signed-in parent's child, or 404 (also for someone else's child, so ids reveal nothing)."""
    return get_object_or_404(Child, pk=child_id, user=request.user)


def children_with_progress(user):
    return Child.objects.filter(user=user).prefetch_related("sound_progress").order_by("created", "id")


class ChildListView(APIView):
    """GET /api/v1/children/ — the parent's children. POST — add one (safe to send twice with the same clientId)."""

    permission_classes = [permissions.IsAuthenticated, CanStoreChildData]

    def get(self, request):
        return Response(ChildSerializer(children_with_progress(request.user), many=True).data)

    def post(self, request):
        s = ChildSerializer(data=request.data)
        s.is_valid(raise_exception=True)
        client_id = s.validated_data.get("client_id")
        if client_id:
            existing = Child.objects.filter(client_id=client_id).first()
            if existing is not None:
                if existing.user_id != request.user.id:
                    return Response({"clientId": ["This id is already in use."]}, status=status.HTTP_400_BAD_REQUEST)
                return Response(ChildSerializer(existing).data, status=status.HTTP_200_OK)
        child = s.save(user=request.user)
        return Response(ChildSerializer(child).data, status=status.HTTP_201_CREATED)


class ChildDetailView(APIView):
    """GET / PATCH /api/v1/children/<id>/ — one of the parent's children (name, focus areas)."""

    permission_classes = [permissions.IsAuthenticated, CanStoreChildData]

    def get(self, request, child_id):
        return Response(ChildSerializer(own_child(request, child_id)).data)

    def delete(self, request, child_id):
        """Deletes the child and everything saved for them (progress, practice attempts)."""
        own_child(request, child_id).delete()
        return Response(status=status.HTTP_204_NO_CONTENT)

    def patch(self, request, child_id):
        child = own_child(request, child_id)
        s = ChildSerializer(child, data=request.data, partial=True)
        s.is_valid(raise_exception=True)
        if "client_id" in s.validated_data and s.validated_data["client_id"] != child.client_id:
            return Response({"clientId": ["clientId can't be changed."]}, status=status.HTTP_400_BAD_REQUEST)
        s.save()
        return Response(ChildSerializer(child).data)


class TrialBatchView(APIView):
    """POST /api/v1/children/<id>/trials/ — batch trial upload (the parent's own child only)."""

    permission_classes = [permissions.IsAuthenticated, CanStoreChildData]

    def post(self, request, child_id):
        child = own_child(request, child_id)
        if not isinstance(request.data, list) or len(request.data) > MAX_TRIALS_PER_UPLOAD:
            return Response({"detail": f"Send a list of up to {MAX_TRIALS_PER_UPLOAD} trials."},
                            status=status.HTTP_400_BAD_REQUEST)
        serializer = TrialSerializer(data=request.data, many=True, context={"child": child})
        serializer.is_valid(raise_exception=True)
        serializer.save()
        return Response({"synced": len(serializer.data)}, status=status.HTTP_201_CREATED)


class ProgressView(APIView):
    """GET /api/v1/children/<id>/progress/?sound=s — trial totals per activity and level."""

    permission_classes = [permissions.IsAuthenticated]

    def get(self, request, child_id):
        child = own_child(request, child_id)
        trials = child.trials.all()

        sound = request.query_params.get("sound")
        if sound:
            trials = trials.filter(activity_id__startswith=f"{sound}-sound-")

        results = (
            trials.values("activity_id", "level")
            .annotate(
                totalTrials=Count("id"),
                correctFirst=Count("id", filter=Q(first_attempt_outcome="correct")),
            )
            .order_by("activity_id", "level")
        )

        data = []
        for r in results:
            total = r["totalTrials"]
            correct = r["correctFirst"]
            data.append({
                "activityId": r["activity_id"],
                "level": r["level"],
                "totalTrials": total,
                "correctFirst": correct,
                "accuracy": correct / total if total > 0 else 0.0,
            })

        return Response(ProgressSerializer(data, many=True).data)


class ImportSerializer(serializers.Serializer):
    child = ChildSerializer()
    progress = SoundProgressSerializer(many=True, required=False, default=list)
    trials = serializers.ListField(child=serializers.DictField(), required=False, default=list,
                                   max_length=MAX_TRIALS_PER_UPLOAD)

    def validate_child(self, value):
        if not value.get("client_id"):
            raise serializers.ValidationError({"clientId": ["Required for an import."]})
        return value


def merge_progress(row: SoundProgress, incoming: dict) -> None:
    """Combines what the device sends with what the server has, so sending twice changes nothing:
    the higher unlocked level wins, and for each level the run with more trials wins (ties: the device)."""
    row.highest_unlocked_level = max(row.highest_unlocked_level, incoming["highest_unlocked_level"])
    acc = dict(row.level_accuracy)
    counts = dict(row.level_trial_counts)
    new_acc = incoming.get("level_accuracy", {})
    new_counts = incoming.get("level_trial_counts", {})
    for level in set(new_acc) | set(new_counts):
        if new_counts.get(level, 0) >= counts.get(level, 0):
            if level in new_acc:
                acc[level] = new_acc[level]
            if level in new_counts:
                counts[level] = new_counts[level]
    row.level_accuracy = acc
    row.level_trial_counts = counts


class ImportView(APIView):
    """POST /api/v1/children/import/ — moves a guest child's profile, sound progress and trials
    into the signed-in parent's account. Safe to send again after a failure: nothing doubles.

    Body: {"child": {"clientId", "name", "focusAreas"}, "progress": [...], "trials": [...]}
    Trials that don't pass checks are skipped and counted, so one bad record can't block the rest.
    """

    permission_classes = [permissions.IsAuthenticated, CanStoreChildData]

    def post(self, request):
        s = ImportSerializer(data=request.data)
        s.is_valid(raise_exception=True)
        try:
            return self._import(request, s.validated_data)
        except IntegrityError:
            # Two uploads of the same new child at the same moment: the first one created it,
            # so this one now finds it and merges into it.
            return self._import(request, s.validated_data)

    def _import(self, request, d):
        cd = d["child"]

        with transaction.atomic():
            child = Child.objects.select_for_update().filter(client_id=cd["client_id"]).first()
            if child is not None and child.user_id != request.user.id:
                return Response({"child": {"clientId": ["This id is already in use."]}},
                                status=status.HTTP_400_BAD_REQUEST)
            created = child is None
            if created:
                child = Child.objects.create(
                    user=request.user, client_id=cd["client_id"],
                    name=cd.get("name", ""), focus_areas=cd.get("focus_areas", []),
                )
            # An existing child keeps the name and focus areas already on the server;
            # changes go through PATCH /children/<id>/.

            for p in d["progress"]:
                row, made = SoundProgress.objects.select_for_update().get_or_create(child=child, sound=p["sound"])
                before = (row.highest_unlocked_level, row.level_accuracy, row.level_trial_counts)
                merge_progress(row, p)
                if made or before != (row.highest_unlocked_level, row.level_accuracy, row.level_trial_counts):
                    row.save()  # only when something changed, so "updated" means a real change

            saved = skipped = 0
            for raw in d["trials"]:
                t = TrialSerializer(data=raw, context={"child": child})
                if t.is_valid():
                    t.save()
                    saved += 1
                else:
                    skipped += 1

        child = children_with_progress(request.user).get(pk=child.pk)
        return Response(
            {"child": ChildSerializer(child).data, "trialsSaved": saved, "trialsSkipped": skipped},
            status=status.HTTP_201_CREATED if created else status.HTTP_200_OK,
        )


class DeleteChildDataSerializer(serializers.Serializer):
    clientId = serializers.UUIDField()


class DeleteChildDataView(APIView):
    """POST /api/v1/children/delete/ {"clientId": ...} — "Delete my child's data" from the app.

    The app knows its child by the id it gave the profile (clientId). Deletes that child of the
    signed-in parent and everything saved for them: level progress and every practice attempt.
    Answers 204 whether or not the server had the child (the phone may never have uploaded it),
    so it's safe to send twice. Never touches another parent's child.
    """

    permission_classes = [permissions.IsAuthenticated]

    def post(self, request):
        s = DeleteChildDataSerializer(data=request.data)
        s.is_valid(raise_exception=True)
        deleted, _ = Child.objects.filter(user=request.user, client_id=s.validated_data["clientId"]).delete()
        return Response(status=status.HTTP_204_NO_CONTENT)
