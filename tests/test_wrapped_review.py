import json
import subprocess
import sys
from pathlib import Path
from unittest.mock import patch

import pytest

from test_codex_limits import USAGE


ROOT = Path(__file__).resolve().parents[1]


def wrapped_fixture():
    dates = [f"2026-01-0{i}" for i in range(1, 8)]
    start = dates[0]
    hours = [0] * 24
    hours[0], hours[5] = 10, 20
    cache = {
        "claude": {
            "/private/claude.jsonl": {
                "proj": "/private/alpha",
                "day_hours": {start: hours},
                "days": {
                    day: {"in": 30 + rank * 10, "cost": 1.25,
                          "models": {"unlisted-model.2": {"in": 30 + rank * 10},
                                     "zero-tokens": {"in": 0}}}
                    for rank, day in enumerate(dates)
                },
            }
        },
        "pi": {
            "/private/pi.jsonl": {
                "proj": "/private/beta",
                "days": {
                    start: {"in": 25, "models": {"some-provider/unlisted-model-2": {"in": 25}}},
                },
            }
        },
        "zcode": {"idle": {"days": {start: {"in": 0, "cost": 0.0051}}}},
    }
    ledger = {"tools": {
        "claude": {start: {"in": 40, "cost": 8, "hours": hours}},
        "opencode": {dates[1]: {"in": 5, "cost": 2, "hours": [0, 5] + [0] * 22,
                               "projects": ["retained"], "models": {"archived-model": {"in": 5}}}},
        "grok": {start: {"in": 999999, "models": {"ignored-model": {"in": 999999}}}},
    }}
    with patch.object(USAGE, "_load_ledger", return_value=ledger):
        return USAGE.build_wrapped(refresh=False, _cache=cache)


def test_collector_review_uses_retained_days_and_canonical_model_ids():
    wrapped = wrapped_fixture()
    review = wrapped["review"]
    assert review["day_tokens"] == dict(zip(
        (f"2026-01-0{i}" for i in range(1, 8)), [65, 45, 50, 60, 70, 80, 90]))
    assert wrapped["total_tokens"] == sum(review["day_tokens"].values()) == 460
    assert wrapped["total_cost"] == pytest.approx(17.5051)
    assert sum(wrapped["weekday"]) == wrapped["total_tokens"]
    assert len(wrapped["peak_days"]) == 5
    assert wrapped["busiest"] == {"date": "2026-01-07", "tokens": 90}
    assert review["hour_masks"] == {"2026-01-01": 1 | (1 << 5), "2026-01-02": 1 << 1}
    assert sum(wrapped["hours"]) == 35  # Cache and overlapping ledger hours counted once.
    assert review["tool_ids"] == ["claude", "opencode", "pi"]
    assert len(review["model_ids"]) == 2
    assert review["project_days"]["2026-01-01"] == {"alpha": 30, "beta": 25}
    assert review["project_days"]["2026-01-02"] == {"alpha": 40, "retained": 0}
    assert "/private/" not in json.dumps(review)
    assert "unlisted-model" not in json.dumps(review)


@pytest.mark.skipif(sys.platform != "darwin", reason="Native Swift app tests require macOS")
def test_swift_review_merges_the_collector_contract_and_evaluates_badges(tmp_path):
    payload = tmp_path / "wrapped.json"
    payload.write_text(json.dumps(wrapped_fixture()), encoding="utf-8")
    program = tmp_path / "wrapped-check"
    subprocess.run(
        ["swiftc", "-parse-as-library", str(ROOT / "Tokei/Sources/Tokei/WrappedData.swift"),
         str(ROOT / "tests/swift/WrappedReviewCheck.swift"), "-o", str(program)],
        check=True,
    )
    result = subprocess.run([str(program), str(payload)], check=True, capture_output=True, text=True)
    assert "wrapped review checks passed" in result.stdout
