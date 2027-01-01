"""Exercise the manual-release deadline without starting a filter or socket."""
import unittest
from unittest.mock import Mock, patch

import filter_loopback as fixture


class ManualReleaseTests(unittest.TestCase):
    def elapsed(self, confirmation_delay, release_delay):
        clock = 0

        def confirm(step):
            nonlocal clock
            clock += confirmation_delay if "fresh Pause" in step else release_delay

        with patch.object(fixture, "confirm", confirm), patch.object(fixture.time, "monotonic", lambda: clock):
            fixture.manual_release(Mock(), Mock())

    def test_delayed_confirmation_cannot_certify_auto_expiry(self):
        with self.assertRaisesRegex(RuntimeError, "expiry"):
            self.elapsed(12, 18)

    def test_prompt_manual_release(self):
        self.elapsed(2, 5)


if __name__ == "__main__":
    unittest.main()
