"""The collector can produce local usage without live quota requests."""
from datetime import datetime
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from test_cross_platform_smoke import _claude_records, _codex_lines

ROOT = Path(__file__).resolve().parents[1]


class StartupCollectorTests(unittest.TestCase):
    def test_local_first_pass_keeps_usage_and_never_calls_quota_providers(self):
        with tempfile.TemporaryDirectory(prefix="tokei-startup-") as tmp:
            home = Path(tmp)
            # Keep fixture offsets on the same day even when the test runs just after midnight.
            now = datetime.now().astimezone().replace(hour=12, minute=0, second=0, microsecond=0)
            claude = home / ".claude/projects/demo/session.jsonl"
            codex = home / ".codex/sessions" / now.strftime("%Y/%m/%d") / "rollout-demo.jsonl"
            claude.parent.mkdir(parents=True)
            codex.parent.mkdir(parents=True)
            claude.write_text("\n".join(json.dumps(r) for r in _claude_records(now)), encoding="utf-8")
            codex.write_text("\n".join(_codex_lines(now)) + "\n", encoding="utf-8")
            env = {k: v for k, v in os.environ.items()
                   if not k.startswith(("TOKEI_", "CODEX_", "CLAUDE_", "GROK_"))}
            env.update(HOME=tmp, USERPROFILE=tmp, APPDATA=str(home / "roaming"), LOCALAPPDATA=str(home / "local"))
            script = r'''
import importlib.util, sys, json, io, contextlib
from unittest.mock import patch
from contextlib import ExitStack
spec = importlib.util.spec_from_file_location('startup_usage', sys.argv[1])
u = importlib.util.module_from_spec(spec); sys.modules[spec.name] = u; spec.loader.exec_module(u)
names = ['fetch_codex_live_limits', 'fetch_codex_reset_cards', 'scan_claude_plan',
         'scan_antigravity_quota', 'scan_opencode_go_quota']
with ExitStack() as stack:
    forbidden = [stack.enter_context(patch.object(u, name, side_effect=AssertionError(name))) for name in names]
    sys.argv = ['usage.30s.py', '--json', '--local-only', '--no-sync-snapshot']
    out = io.StringIO()
    with contextlib.redirect_stdout(out): u.main_json()
    data = json.loads(out.getvalue())
    assert data['claude']['ranges']['today']['in'] == 2000, data.get('_errors')
    assert data['codex']['ranges']['today']['cached'] == 7000, data.get('_errors')
    assert data['codex']['ranges']['today']['out'] == 900, data.get('_errors')
    assert data['claude']['q5'] is None
    for denied in forbidden: denied.assert_not_called()
print('local usage retained; live quota entry points untouched')
'''
            result = subprocess.run([sys.executable, "-c", script, str(ROOT / "usage.30s.py")],
                                    env=env, capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
