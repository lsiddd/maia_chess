"""Regression coverage for the moving nightly's publication time."""
from subprocess import CalledProcessError
import unittest
from unittest.mock import call, patch

from refresh_nightly_date import refresh


REPO = "example/chess"
BUILD = "2026-12-20T06:21:37Z"
BY_TAG = f"repos/{REPO}/releases/tags/nightly"
BY_ID = f"repos/{REPO}/releases/42"
OLD = {
    "id": 42,
    "tag_name": "nightly",
    "prerelease": True,
    "draft": False,
    "body": f"- Built: {BUILD}\n- Version: 1.3.0-nightly.107 (build 107)",
    "published_at": "2026-10-11T12:57:00Z",
}
NEW = dict(OLD, published_at="2026-12-20T06:24:00Z")
PUBLISH = call(BY_ID, "-F", "draft=false", "-F", "prerelease=true",
               "-f", "make_latest=false")


@patch("refresh_nightly_date.github")
class NightlyDateTests(unittest.TestCase):
    def test_refreshes_existing_release_by_id_after_upload(self, api):
        api.side_effect = [OLD, dict(OLD, draft=True), NEW]
        refresh(REPO, BUILD)
        self.assertEqual(api.call_args_list, [
            call(BY_TAG), call(BY_ID, "-F", "draft=true"), PUBLISH,
        ])

    def test_first_publication_and_retry_leave_a_current_date_alone(self, api):
        api.return_value = NEW
        refresh(REPO, BUILD)
        api.assert_called_once_with(BY_TAG)

    def test_refuses_wrong_tag_stable_immutable_or_different_build(self, api):
        for change in ({"tag_name": "v1.3.0"}, {"prerelease": False},
                       {"immutable": True}, {"body": "- Built: 2026-12-21T00:00:00Z"}):
            with self.subTest(change=change):
                api.reset_mock()
                api.return_value = dict(OLD, **change)
                with self.assertRaises(ValueError):
                    refresh(REPO, BUILD)
                api.assert_called_once_with(BY_TAG)

    def test_invalid_build_time_stops_before_api_access(self, api):
        with self.assertRaises(ValueError):
            refresh(REPO, "")
        api.assert_not_called()

    @patch("refresh_nightly_date.time.sleep")
    def test_transient_failure_retries_publication(self, sleep, api):
        api.side_effect = [OLD, {}, CalledProcessError(1, "gh"), NEW]
        refresh(REPO, BUILD)
        self.assertEqual(api.call_args_list[-2:], [PUBLISH, PUBLISH])
        sleep.assert_called_once_with(1)

    def test_lost_draft_response_still_attempts_republication(self, api):
        api.side_effect = [OLD, CalledProcessError(1, "gh"), NEW]
        with self.assertRaises(CalledProcessError):
            refresh(REPO, BUILD)
        self.assertEqual(api.call_args, PUBLISH)

    def test_stale_publication_date_fails_the_job(self, api):
        api.side_effect = [OLD, {}, OLD]
        with self.assertRaisesRegex(RuntimeError, "publication date"):
            refresh(REPO, BUILD)


if __name__ == "__main__":
    unittest.main()
