# Run by tests.yml: python3 -m unittest discover -s .github/scripts

import importlib.util
import pathlib
import unittest

spec = importlib.util.spec_from_file_location("next_version", pathlib.Path(__file__).with_name("next-version.py"))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def changelog(added=(), changed=(), fixed=()):
    parts = ["# Changelog", "", "## [Unreleased]", ""]
    for heading, lines in (("Added", added), ("Changed", changed), ("Fixed", fixed)):
        if lines:
            parts += [f"### {heading}", "", *(f"- {line}" for line in lines), ""]
    return "\n".join(parts + ["## [1.0.0] - 2026-12-20", "", "### Added", "", "- Old news.", "", "[Unreleased]: https://example.com"])


class NextVersionTests(unittest.TestCase):
    def version(self, last, before, now):
        return module.next_version(last, before, now)[0]

    def test_the_first_one_follows_owlluna(self):
        now = changelog(added=["A"], fixed=["B"])
        for last in ("", "build-36", "v1.0.0-build.11"):
            self.assertEqual(module.next_version(last, now, now), ("1.1.0", {"Added": ["A"], "Fixed": ["B"]}))

    def test_a_feature_a_fix_and_a_break(self):
        before = changelog(added=["A"], fixed=["B"])
        self.assertEqual(self.version("v1.1.4", before, changelog(added=["New", "A"], fixed=["B"])), "1.2.0")
        self.assertEqual(self.version("v1.1.4", before, changelog(added=["A"], fixed=["B", "C"])), "1.1.5")
        self.assertEqual(self.version("v1.1.4", before, changelog(added=["A"], changed=["C"], fixed=["B"])), "1.1.5")
        self.assertEqual(self.version("v1.1.4", before, changelog(added=["A"], changed=["**Breaking:** C"], fixed=["B"])), "2.0.0")
        self.assertEqual(self.version("v1.1.4", before, before), "1.1.5")

    def test_numbers_are_counted_and_not_spelled(self):
        now = changelog(fixed=["B"])
        self.assertEqual(self.version("v1.9.9", now, now), "1.9.10")
        self.assertEqual(self.version("v1.9.10", "", changelog(added=["A"])), "1.10.0")

    def test_what_moved_is_not_new(self):
        self.assertEqual(module.next_version("v1.1.0", changelog(changed=["A"]), changelog(added=["A"])), ("1.1.1", {}))
        self.assertEqual(module.next_version("v1.1.0", changelog(added=["A"]), changelog()), ("1.1.1", {}))

    def test_released_sections_are_left_out(self):
        self.assertEqual(module.unreleased(changelog(added=["A"])), {"Added": ["A"]})

    def test_the_notes(self):
        self.assertEqual(module.notes({"Added": ["A", "B"], "Fixed": ["C"]}), "### Added\n\n- A\n- B\n\n### Fixed\n\n- C")
        self.assertEqual(module.notes({}), "")


if __name__ == "__main__":
    unittest.main()
