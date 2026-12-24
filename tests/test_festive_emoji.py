import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "Tokei/Sources/Tokei"


def source_block(source: str, marker: str) -> str:
    start = source.index(marker)
    opening = source.index("{", start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end]


@unittest.skipUnless(sys.platform == "darwin", "Native Swift app tests require macOS")
class FestiveEmojiTests(unittest.TestCase):
    def test_festive_emoji_lunar_and_gregorian_dates(self):
        panel = (SRC / "PanelView.swift").read_text(encoding="utf-8")
        template = (ROOT / "tests/swift/FestiveEmojiCheck.swift.in").read_text(encoding="utf-8")
        source = template.replace(
            "/* PRODUCTION_FESTIVE_EMOJI */",
            source_block(panel, "static func festiveEmoji("),
        )
        env = os.environ.copy()
        compatible_sdk = Path("/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk")
        if "SDKROOT" not in env and compatible_sdk.is_dir():
            env["SDKROOT"] = str(compatible_sdk)
        with tempfile.TemporaryDirectory(prefix="tokei-festive-emoji-") as tmp:
            swift = Path(tmp) / "check.swift"
            binary = Path(tmp) / "check"
            swift.write_text(source, encoding="utf-8")
            compiled = subprocess.run(
                ["swiftc", "-parse-as-library", str(swift), "-o", str(binary)],
                capture_output=True, text=True, env=env, timeout=60,
            )
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            result = subprocess.run(
                [str(binary)], capture_output=True, text=True, env=env, timeout=30,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("festive emoji checks passed", result.stdout)


if __name__ == "__main__":
    unittest.main()
