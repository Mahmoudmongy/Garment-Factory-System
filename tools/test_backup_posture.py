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
    "lock_enabled": True,
    "newest_lock": True,
    "daily_age_hours": 20.0,
    "storage_age_days": 2.0,
}


def evaluate(**overrides):
    state = dict(HEALTHY)
    state.update(overrides)
    return backup_posture.evaluate(state)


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
        self.assertTrue(any("Object Lock is not configured" in p for p in evaluate(lock_enabled=False)))

    def test_lock_configured_but_not_applied_is_a_problem(self):
        problems = evaluate(newest_lock=False)
        self.assertTrue(any("no file lock" in p for p in problems))

    def test_every_problem_is_reported_not_just_the_first(self):
        problems = evaluate(bucket_type="allPublic", daily_age_hours=None, lock_enabled=False)
        self.assertEqual(len(problems), 3)


if __name__ == "__main__":
    unittest.main(verbosity=2)
