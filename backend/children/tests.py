"""Tests for child profiles, progress import and locking child data to its parent (plan step 10)."""
import uuid

from django.core.cache import cache
from django.test import TestCase
from rest_framework.test import APIClient

from accounts.models import AuthToken
from children.models import Child, SoundProgress, Trial
from django.contrib.auth import get_user_model

User = get_user_model()


def parent(email):
    user = User.objects.create_user(username=email, email=email, password="Sunny-Snake-42")
    _, key = AuthToken.issue(user, "test")
    c = APIClient()
    c.credentials(HTTP_AUTHORIZATION=f"Token {key}")
    return user, c


def trial(n, outcome="correct", **extra):
    t = {"clientTrialId": str(uuid.UUID(int=n)), "activityId": "s-sound-level-1", "level": 1, "screenId": n,
         "targetWord": "sun", "stimulusType": "word", "firstAttemptOutcome": outcome, "attempts": 1,
         "timestamp": "2026-12-14T20:00:00Z"}
    t.update(extra)
    return t


def import_body(client_id, trials=(), progress=None, name="Leo", focus=("clear-speech",)):
    return {
        "child": {"clientId": str(client_id), "name": name, "focusAreas": list(focus)},
        "progress": progress if progress is not None else [
            {"sound": "s", "highestUnlockedLevel": 3,
             "levelAccuracy": {"1": 0.9, "2": 0.75}, "levelTrialCounts": {"1": 20, "2": 16}}],
        "trials": list(trials),
    }


class ChildTestCase(TestCase):
    def setUp(self):
        cache.clear()
        self.mom, self.c = parent("mom@example.com")
        self.other, self.c2 = parent("other@example.com")
        self.anon = APIClient()


class ChildProfileTests(ChildTestCase):
    def test_create_and_list_own_children(self):
        r = self.c.post("/api/v1/children/", {"name": "  Leo  ", "focusAreas": ["clear-speech", "social-communication"]},
                        format="json")
        self.assertEqual(r.status_code, 201, r.content)
        self.assertEqual(r.data["name"], "Leo")
        listed = self.c.get("/api/v1/children/").data
        self.assertEqual([c["name"] for c in listed], ["Leo"])
        self.assertEqual(listed[0]["focusAreas"], ["clear-speech", "social-communication"])

    def test_name_is_optional_and_capped(self):
        self.assertEqual(self.c.post("/api/v1/children/", {}, format="json").data["name"], "")
        long = self.c.post("/api/v1/children/", {"name": "Maximilian Alexander Jones"}, format="json").data
        self.assertEqual(long["name"], "Maximilian Alexander")

    def test_same_client_id_twice_returns_the_same_child(self):
        cid = str(uuid.uuid4())
        a = self.c.post("/api/v1/children/", {"clientId": cid, "name": "Leo"}, format="json")
        b = self.c.post("/api/v1/children/", {"clientId": cid, "name": "Leo"}, format="json")
        self.assertEqual((a.status_code, b.status_code), (201, 200))
        self.assertEqual(a.data["id"], b.data["id"])
        self.assertEqual(Child.objects.count(), 1)

    def test_bad_focus_areas_refused(self):
        self.assertEqual(self.c.post("/api/v1/children/", {"focusAreas": "clear-speech"}, format="json").status_code, 400)
        self.assertEqual(self.c.post("/api/v1/children/", {"focusAreas": [1, 2]}, format="json").status_code, 400)

    def test_update_name_and_focus_areas(self):
        cid = self.c.post("/api/v1/children/", {"name": "Leo"}, format="json").data["id"]
        r = self.c.patch(f"/api/v1/children/{cid}/", {"name": "Mia", "focusAreas": ["words-and-concepts"]}, format="json")
        self.assertEqual(r.status_code, 200, r.content)
        self.assertEqual((r.data["name"], r.data["focusAreas"]), ("Mia", ["words-and-concepts"]))


class LockedToParentTests(ChildTestCase):
    def setUp(self):
        super().setUp()
        self.leo = Child.objects.create(user=self.mom, name="Leo")

    def test_no_token_no_child_data(self):
        for url in ["/api/v1/children/", f"/api/v1/children/{self.leo.id}/",
                    f"/api/v1/children/{self.leo.id}/progress/"]:
            self.assertEqual(self.anon.get(url).status_code, 401, url)
        self.assertEqual(self.anon.post(f"/api/v1/children/{self.leo.id}/trials/", [trial(1)], format="json").status_code, 401)
        self.assertEqual(self.anon.post("/api/v1/children/import/", import_body(uuid.uuid4()), format="json").status_code, 401)

    def test_another_parent_cannot_see_list_change_or_upload(self):
        self.assertEqual(self.c2.get("/api/v1/children/").data, [])
        self.assertEqual(self.c2.get(f"/api/v1/children/{self.leo.id}/").status_code, 404)
        self.assertEqual(self.c2.patch(f"/api/v1/children/{self.leo.id}/", {"name": "X"}, format="json").status_code, 404)
        self.assertEqual(self.c2.get(f"/api/v1/children/{self.leo.id}/progress/").status_code, 404)
        self.assertEqual(self.c2.post(f"/api/v1/children/{self.leo.id}/trials/", [trial(1)], format="json").status_code, 404)
        self.leo.refresh_from_db()
        self.assertEqual(self.leo.name, "Leo")
        self.assertEqual(Trial.objects.count(), 0)

    def test_unknown_child_is_404_not_500(self):
        self.assertEqual(self.c.post("/api/v1/children/99999/trials/", [trial(1)], format="json").status_code, 404)

    def test_owner_can_upload_trials_and_read_progress(self):
        r = self.c.post(f"/api/v1/children/{self.leo.id}/trials/", [trial(1), trial(2, "incorrect")], format="json")
        self.assertEqual(r.status_code, 201, r.content)
        p = self.c.get(f"/api/v1/children/{self.leo.id}/progress/?sound=s").data
        self.assertEqual((p[0]["totalTrials"], p[0]["correctFirst"]), (2, 1))

    def test_trial_ids_of_another_parents_child_cannot_be_taken_over(self):
        theirs = Child.objects.create(user=self.other, name="Ava")
        self.c2.post(f"/api/v1/children/{theirs.id}/trials/", [trial(7, "correct")], format="json")
        self.c.post(f"/api/v1/children/{self.leo.id}/trials/", [trial(7, "incorrect")], format="json")
        t = Trial.objects.get(client_trial_id=uuid.UUID(int=7))
        self.assertEqual((t.child_id, t.first_attempt_outcome), (theirs.id, "correct"))

    def test_client_id_of_another_parents_child_refused(self):
        cid = uuid.uuid4()
        Child.objects.create(user=self.other, name="Ava", client_id=cid)
        self.assertEqual(self.c.post("/api/v1/children/", {"clientId": str(cid)}, format="json").status_code, 400)
        self.assertEqual(self.c.post("/api/v1/children/import/", import_body(cid), format="json").status_code, 400)


class ImportTests(ChildTestCase):
    def test_import_creates_child_progress_and_trials(self):
        cid = uuid.uuid4()
        r = self.c.post("/api/v1/children/import/", import_body(cid, [trial(1), trial(2)]), format="json")
        self.assertEqual(r.status_code, 201, r.content)
        self.assertEqual((r.data["trialsSaved"], r.data["trialsSkipped"]), (2, 0))
        child = r.data["child"]
        self.assertEqual((child["name"], child["focusAreas"]), ("Leo", ["clear-speech"]))
        self.assertEqual(child["progress"][0]["highestUnlockedLevel"], 3)
        self.assertEqual(child["progress"][0]["levelAccuracy"], {"1": 0.9, "2": 0.75})

    def test_import_twice_doubles_nothing(self):
        body = import_body(uuid.uuid4(), [trial(1), trial(2), trial(3)])
        first = self.c.post("/api/v1/children/import/", body, format="json")
        second = self.c.post("/api/v1/children/import/", body, format="json")
        self.assertEqual((first.status_code, second.status_code), (201, 200))
        self.assertEqual(first.data["child"]["progress"], second.data["child"]["progress"])
        self.assertEqual((Child.objects.count(), SoundProgress.objects.count(), Trial.objects.count()), (1, 1, 3))

    def test_progress_merge_keeps_the_further_along_record(self):
        cid = uuid.uuid4()
        self.c.post("/api/v1/children/import/", import_body(cid), format="json")
        older = import_body(cid, progress=[{"sound": "s", "highestUnlockedLevel": 2,
                                           "levelAccuracy": {"1": 0.5, "3": 0.8}, "levelTrialCounts": {"1": 10, "3": 18}}])
        p = self.c.post("/api/v1/children/import/", older, format="json").data["child"]["progress"][0]
        self.assertEqual(p["highestUnlockedLevel"], 3)            # higher level kept
        self.assertEqual(p["levelAccuracy"]["1"], 0.9)             # 20 trials beat 10
        self.assertEqual(p["levelAccuracy"]["3"], 0.8)             # new level added

    def test_bad_trials_are_skipped_not_fatal(self):
        bad = {"clientTrialId": "not-a-uuid"}
        r = self.c.post("/api/v1/children/import/", import_body(uuid.uuid4(), [trial(1), bad]), format="json")
        self.assertEqual(r.status_code, 201, r.content)
        self.assertEqual((r.data["trialsSaved"], r.data["trialsSkipped"]), (1, 1))

    def test_import_needs_a_client_id_and_valid_progress(self):
        body = import_body(uuid.uuid4())
        del body["child"]["clientId"]
        self.assertEqual(self.c.post("/api/v1/children/import/", body, format="json").status_code, 400)
        body = import_body(uuid.uuid4(), progress=[{"sound": "s", "highestUnlockedLevel": 2,
                                                    "levelAccuracy": {"one": 2.0}}])
        self.assertEqual(self.c.post("/api/v1/children/import/", body, format="json").status_code, 400)
        self.assertEqual(Child.objects.count(), 0)

    def test_existing_child_keeps_server_name_on_reimport(self):
        cid = uuid.uuid4()
        child_id = self.c.post("/api/v1/children/import/", import_body(cid), format="json").data["child"]["id"]
        self.c.patch(f"/api/v1/children/{child_id}/", {"name": "Mia"}, format="json")
        r = self.c.post("/api/v1/children/import/", import_body(cid, name="Leo"), format="json")
        self.assertEqual(r.data["child"]["name"], "Mia")


class DeleteChildDataTests(ChildTestCase):
    """"Delete my child's data": the child, their progress and every practice attempt go."""

    def setUp(self):
        super().setUp()
        self.leo = uuid.uuid4()
        self.c.post("/api/v1/children/import/", import_body(self.leo, trials=[trial(1), trial(2)]), format="json")

    def delete(self, client, client_id):
        return client.post("/api/v1/children/delete/", {"clientId": str(client_id)}, format="json")

    def test_deletes_the_child_progress_and_attempts(self):
        self.assertEqual(Trial.objects.count(), 2)
        r = self.delete(self.c, self.leo)
        self.assertEqual(r.status_code, 204)
        self.assertFalse(Child.objects.exists())
        self.assertFalse(SoundProgress.objects.exists())
        self.assertFalse(Trial.objects.exists())
        self.assertEqual(self.c.get("/api/v1/children/").data, [])

    def test_other_children_of_the_parent_stay(self):
        mia = uuid.uuid4()
        self.c.post("/api/v1/children/import/", import_body(mia, name="Mia", trials=[trial(3)]), format="json")
        self.delete(self.c, self.leo)
        self.assertEqual(list(Child.objects.values_list("name", flat=True)), ["Mia"])
        self.assertEqual(Trial.objects.count(), 1)

    def test_cannot_delete_someone_elses_child(self):
        r = self.delete(self.c2, self.leo)
        self.assertEqual(r.status_code, 204)  # same answer, reveals nothing
        self.assertEqual(Child.objects.count(), 1)
        self.assertEqual(Trial.objects.count(), 2)

    def test_twice_or_never_uploaded_is_fine(self):
        self.assertEqual(self.delete(self.c, self.leo).status_code, 204)
        self.assertEqual(self.delete(self.c, self.leo).status_code, 204)
        self.assertEqual(self.delete(self.c, uuid.uuid4()).status_code, 204)

    def test_needs_sign_in_and_a_valid_id(self):
        self.assertEqual(self.delete(self.anon, self.leo).status_code, 401)
        r = self.c.post("/api/v1/children/delete/", {"clientId": "not-a-uuid"}, format="json")
        self.assertEqual(r.status_code, 400)
        self.assertEqual(Child.objects.count(), 1)

    def test_delete_by_server_id(self):
        child = Child.objects.get()
        self.assertEqual(self.c2.delete(f"/api/v1/children/{child.pk}/").status_code, 404)
        self.assertEqual(self.c.delete(f"/api/v1/children/{child.pk}/").status_code, 204)
        self.assertFalse(Trial.objects.exists())
