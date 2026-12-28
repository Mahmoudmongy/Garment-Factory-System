#!/usr/bin/env python3
"""The rules in tools/backup_posture.py, exercised without a network.

Each case is a fact pattern the owner could actually end up in: a bucket turned public, a nightly
job that quietly stopped a week ago, Object Lock configured but never applied.
"""

from __future__ import annotations

import unittest

import backup_posture


HEALTHY = {
    "bucket_type": "allPrivate",
    "lock_readable": True,
    "lock_enabled": True,
    "newest_lock": True,
    "daily_age_hours": 20.0,
    "storage_age_days": 2.0,
    "default_retention_days": 30,
    "lifecycle_prunes": True,
    "lifecycle_days": 90,
}


def evaluate(**overrides):
    state = dict(HEALTHY)
    state.update(overrides)
    return backup_posture.evaluate(state)


class NewestArchiveTest(unittest.TestCase):
    def test_the_manifest_sidecar_is_not_mistaken_for_a_dump(self):
        files = [
            {"fileName": "daily/gfs-1.dump.gpg", "uploadTimestamp": 100},
            {"fileName": "daily/gfs-1.dump.manifest.txt.gpg", "uploadTimestamp": 200},
        ]
        self.assertEqual(backup_posture.pick_newest(files, ".dump.gpg")["uploadTimestamp"], 100)

    def test_the_newest_of_several_dumps_wins(self):
        files = [
            {"fileName": "daily/gfs-1.dump.gpg", "uploadTimestamp": 100},
            {"fileName": "daily/gfs-2.dump.gpg", "uploadTimestamp": 300},
            {"fileName": "daily/gfs-3.dump.gpg", "uploadTimestamp": 200},
        ]
        self.assertEqual(backup_posture.pick_newest(files, ".dump.gpg")["fileName"], "daily/gfs-2.dump.gpg")

    def test_nothing_matching_is_none(self):
        self.assertIsNone(backup_posture.pick_newest([{"fileName": "daily/x.txt", "uploadTimestamp": 1}], ".dump.gpg"))


class PostureRulesTest(unittest.TestCase):
    def test_a_healthy_posture_has_no_problems(self):
        self.assertEqual(evaluate(), [])

    def test_a_public_bucket_is_a_problem(self):
        self.assertTrue(any("allPrivate" in p for p in evaluate(bucket_type="allPublic")))

    def test_a_missing_daily_archive_is_a_problem(self):
        self.assertTrue(any("nightly dump" in p for p in evaluate(daily_age_hours=None)))

    def test_a_stale_daily_archive_is_a_problem(self):
        self.assertTrue(any("hours old" in p for p in evaluate(daily_age_hours=72.0)))

    def test_a_missing_storage_archive_is_a_problem(self):
        self.assertTrue(any("not covered" in p for p in evaluate(storage_age_days=None)))

    def test_a_stale_storage_archive_is_a_problem(self):
        self.assertTrue(any("days old" in p for p in evaluate(storage_age_days=14.0)))

    def test_object_lock_off_is_a_problem(self):
        self.assertTrue(any("Object Lock is not configured" in p
                            for p in evaluate(lock_enabled=False, newest_lock=False)))

    def test_a_key_that_cannot_read_the_setting_is_not_reported_as_off(self):
        problems = evaluate(lock_readable=False, lock_enabled=False, newest_lock=False)
        self.assertTrue(any("cannot read" in p for p in problems))
        self.assertFalse(any("not configured" in p for p in problems))

    def test_a_locked_file_is_enough_even_when_the_setting_is_unreadable(self):
        self.assertEqual(evaluate(lock_readable=False, lock_enabled=False, newest_lock=True), [])

    def test_lock_on_without_default_retention_is_a_problem(self):
        problems = evaluate(default_retention_days=None, newest_lock=False)
        self.assertTrue(any("no default retention" in p for p in problems))

    def test_no_lifecycle_rule_is_a_problem(self):
        self.assertTrue(any("grows forever" in p for p in evaluate(lifecycle_prunes=False, lifecycle_days=None)))

    def test_a_hide_only_rule_frees_no_space(self):
        self.assertIsNone(backup_posture.lifecycle_window(
            [{"fileNamePrefix": "", "daysFromUploadingToHiding": 30, "daysFromHidingToDeleting": None}]))

    def test_a_hide_then_delete_rule_adds_up(self):
        self.assertEqual(backup_posture.lifecycle_window(
            [{"fileNamePrefix": "", "daysFromUploadingToHiding": 30, "daysFromHidingToDeleting": 60}]), 90)

    def test_the_shortest_deleting_rule_wins(self):
        self.assertEqual(backup_posture.lifecycle_window([
            {"fileNamePrefix": "daily/", "daysFromUploadingToHiding": 60, "daysFromHidingToDeleting": 0},
            {"fileNamePrefix": "", "daysFromUploadingToHiding": 10, "daysFromHidingToDeleting": 5},
        ]), 15)

    def test_no_rules_means_no_window(self):
        self.assertIsNone(backup_posture.lifecycle_window([]))
        self.assertIsNone(backup_posture.lifecycle_window(None))

    def test_a_lifecycle_shorter_than_the_lock_is_a_problem(self):
        problems = evaluate(lifecycle_days=7, default_retention_days=30)
        self.assertTrue(any("shorter than the lock window" in p for p in problems))

    def test_a_lifecycle_outside_the_sane_range_is_a_problem(self):
        self.assertTrue(any("outside the sane range" in p for p in evaluate(lifecycle_days=800)))

    def test_lock_configured_but_not_applied_is_a_problem(self):
        problems = evaluate(newest_lock=False)
        self.assertTrue(any("no file lock" in p for p in problems))

    def test_every_problem_is_reported_not_just_the_first(self):
        problems = evaluate(bucket_type="allPublic", daily_age_hours=None, lock_enabled=False, newest_lock=False)
        self.assertEqual(len(problems), 3)


if __name__ == "__main__":
    unittest.main(verbosity=2)
