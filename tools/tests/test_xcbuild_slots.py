#!/usr/bin/env python3
"""Tests for Strozz tools/xcbuild.sh shared host build slots and cache flags."""

from __future__ import annotations

import json
import os
from pathlib import Path
import select
import stat
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
XCBUILD = ROOT / "tools/xcbuild.sh"


class StrozzXcbuildSlotTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="strozz-xcbuild-slot-test-")
        self.addCleanup(self._tmp.cleanup)
        self.base = Path(self._tmp.name)
        self.bin_dir = self.base / "bin"
        self.bin_dir.mkdir()
        self.slots_dir = self.base / "slots"
        self.slots_dir.mkdir()

        self.fake_xcodebuild = self.bin_dir / "xcodebuild"
        self.fake_xcodebuild.write_text(
            "#!/usr/bin/env python3\n"
            "import json, os, sys\n"
            "print(json.dumps(sys.argv[1:]), flush=True)\n"
            "if os.environ.get('HOLD') == '1':\n"
            "    sys.stdin.readline()\n",
            encoding="utf-8",
        )
        self.fake_xcodebuild.chmod(stat.S_IRWXU)

    def _env(self, **extra: str) -> dict[str, str]:
        env = os.environ.copy()
        env["PATH"] = f"{self.bin_dir}:{env.get('PATH', '')}"
        env["PLOZZ_BUILD_SLOTS_DIR"] = str(self.slots_dir)
        env["PLOZZ_MAX_CONCURRENT_BUILDS"] = "2"
        env.pop("CI", None)
        env.pop("GITHUB_ACTIONS", None)
        env.pop("PLOZZ_XCODE_JOBS", None)
        env.pop("STROZZ_DISABLE_SHARED_CACHE", None)
        env.pop("PLOZZ_DISABLE_SHARED_CACHE", None)
        env.update(extra)
        return env

    def test_solo_and_concurrent_builds_share_slots_scale_jobs_and_enable_caches(self) -> None:
        first = subprocess.Popen(
            ["/bin/bash", str(XCBUILD), "-project", "Strozz.xcodeproj", "-scheme", "Strozz", "build"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=self._env(HOLD="1"),
        )
        try:
            assert first.stdout is not None
            self.assertTrue(select.select([first.stdout], [], [], 10)[0])
            first_flags = json.loads(first.stdout.readline())
            self.assertEqual(first_flags[first_flags.index("-jobs") + 1], "10")
            self.assertIn("COMPILATION_CACHE_ENABLE_CACHING=YES", first_flags)
            self.assertIn("COMPILER_INDEX_STORE_ENABLE=NO", first_flags)

            second = subprocess.run(
                ["/bin/bash", str(XCBUILD), "-project", "Strozz.xcodeproj", "-scheme", "StrozzMobile", "build"],
                capture_output=True,
                text=True,
                env=self._env(),
                timeout=15,
                check=False,
            )
            self.assertEqual(second.returncode, 0, second.stderr)
            second_flags = json.loads(second.stdout.strip().splitlines()[-1])
            self.assertEqual(second_flags[second_flags.index("-jobs") + 1], "6")
        finally:
            first.communicate(input="\n", timeout=5)
        self.assertEqual(first.returncode, 0)

    def test_query_mode_skips_slot_and_cache_flags(self) -> None:
        res = subprocess.run(
            ["/bin/bash", str(XCBUILD), "-project", "Strozz.xcodeproj", "-scheme", "Strozz", "-showBuildSettings"],
            capture_output=True,
            text=True,
            env=self._env(),
            timeout=15,
            check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        flags = json.loads(res.stdout.strip().splitlines()[-1])
        self.assertNotIn("-jobs", flags)
        self.assertNotIn("COMPILATION_CACHE_ENABLE_CACHING=YES", flags)


if __name__ == "__main__":
    unittest.main()
