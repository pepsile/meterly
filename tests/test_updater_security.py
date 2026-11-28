import os
import pwd
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


class UpdaterSecurityTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "Tokei updater is macOS-only")
    def test_swift_security_policy(self):
        swiftc = shutil.which("swiftc")
        self.assertIsNotNone(swiftc, "swiftc is required")

        root = Path(__file__).resolve().parents[1]
        policy = root / "Tokei" / "Sources" / "TokeiUpdateSecurity" / "UpdateSecurity.swift"
        harness = root / "tests" / "swift" / "UpdaterSecurityCheck.swift"

        with tempfile.TemporaryDirectory(prefix="tokei-updater-test-") as temp_dir:
            binary = Path(temp_dir) / "updater-security-check"
            compile_result = subprocess.run(
                [swiftc, str(policy), str(harness), "-o", str(binary)],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(
                compile_result.returncode,
                0,
                compile_result.stdout + compile_result.stderr,
            )

            # Real signing and disk image operations can take longer on hosted macOS runners.
            try:
                # Other test modules point HOME at a sandbox; the keychain search list the
                # harness edits lives under the real home, which is where codesign reads it.
                real_home = pwd.getpwuid(os.getuid()).pw_dir
                run_result = subprocess.run(
                    [str(binary)],
                    capture_output=True,
                    text=True,
                    timeout=120,
                    env={**os.environ, "HOME": real_home},
                )
            except subprocess.TimeoutExpired as error:
                output = error.stderr or b""
                if isinstance(output, bytes):
                    output = output.decode("utf-8", errors="replace")
                self.fail("Updater DMG integration exceeded 120 seconds:\n" + output)
            sys.stderr.write(run_result.stderr)
            self.assertEqual(
                run_result.returncode,
                0,
                run_result.stdout + run_result.stderr,
            )
            self.assertIn("Updater security checks passed", run_result.stdout)

    def test_settings_window_exposes_explicit_update_actions_for_every_state(self):
        settings = (
            Path(__file__).resolve().parents[1]
            / "Tokei" / "Sources" / "Tokei" / "SettingsView.swift"
        ).read_text(encoding="utf-8")
        version_row = settings.split('formRow("Meterly", caption:', 1)[1].split(".help(", 1)[0]
        self.assertIn("AppVersion.releaseTag", version_row)
        self.assertIn("Self.buildVersion", version_row)
        self.assertIn("updateControl", version_row)
        start = settings.index("var updateControl: some View")
        end = settings.index("private func saveSync", start)
        section = settings[start:end]
        self.assertIn('case .idle:', section)
        self.assertIn('title: L("检查更新")', section)
        self.assertIn('updater.checkForUpdate(userInitiated: true)', section)
        self.assertIn('case .checking:', section)
        self.assertIn('Text(L("正在检查"))', section)
        self.assertIn('case .upToDate:', section)
        self.assertIn('"已是最新版本"', section)
        self.assertIn('case .available(let tag, _, _):', section)
        self.assertIn('title: L("升级到 %@", tag)', section)
        self.assertIn('updater.performUpdate()', section)
        self.assertIn('case .downloading(let progress):', section)
        self.assertIn('Text(L("下载中 %@%%", Int(progress * 100)))', section)
        self.assertIn('case .installing:', section)
        self.assertIn('Text(L("正在安装"))', section)
        self.assertIn('case .failed(let message):', section)
        self.assertIn('title: L("重试")', section)
        self.assertIn('Text(message)', section)

        # Both local and release builds expose the manual check.
        self.assertNotIn("if Updater.isLocalBuild {", section)

        updater = (
            Path(__file__).resolve().parents[1]
            / "Tokei" / "Sources" / "Tokei" / "Updater.swift"
        ).read_text(encoding="utf-8")
        # A local build can only install a manually discovered update.
        self.assertIn("guard userInitiated || !Self.isLocalBuild else { return }", updater)
        self.assertIn("guard !Self.isLocalBuild || lastCheckUserInitiated else { return }", updater)

        main = (
            Path(__file__).resolve().parents[1]
            / "Tokei" / "Sources" / "Tokei" / "main.swift"
        ).read_text(encoding="utf-8")
        self.assertGreaterEqual(main.count("Updater.shared.checkForUpdate()"), 2)
        self.assertNotIn("checkForUpdate(userInitiated: true)", main)
        self.assertIn(
            "Timer.scheduledTimer(withTimeInterval: Updater.automaticCheckInterval",
            main,
        )


if __name__ == "__main__":
    unittest.main()
