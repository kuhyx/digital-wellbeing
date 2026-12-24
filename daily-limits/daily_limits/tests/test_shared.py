# Copyright (c) 2026 Krzysztof Rudnicki
"""What another PC earned counts here: the tutor runs on one PC only."""

from __future__ import annotations

from datetime import UTC, date, datetime
import json
from typing import Any

import earned_time
import pytest

from daily_limits import _answers, _paths, _shared

DAY = date(2026, 12, 24)
NOON = datetime(2026, 12, 24, 12, tzinfo=UTC)


def _write(*devices: dict[str, Any], key: bytes | None = None) -> None:
    body: dict[str, Any] = {"devices": {str(n): d for n, d in enumerate(devices)}}
    signer = _paths.KEY_FILE.read_bytes().strip() if key is None else key
    body["hmac"] = earned_time.entry_signature(body, signer)
    _paths.GATE_FACTS_FILE.write_text(json.dumps(body), encoding="utf-8")


def _device(day: str = "2026-12-24", **gates: Any) -> dict[str, Any]:
    return {"kind": "gate_facts", "day": day, "gates": gates}


def test_tutor_minutes_of_the_other_pc_count() -> None:
    _write(_device(tutor={"answer": 24}), _device(tutor={"answer": 5}))
    assert _shared.units(DAY) == {"tutor": 24}
    assert _answers.answers_for(DAY, NOON)["tutor"] == 24


def test_a_once_a_day_gate_is_done() -> None:
    _write(_device(leetcode={"answer": 1}))
    assert _answers.answers_for(DAY, NOON)["leetcode"] is True


@pytest.mark.parametrize("own", [30, 24])
def test_a_shared_result_never_takes_away(
    monkeypatch: pytest.MonkeyPatch, own: int
) -> None:
    monkeypatch.setattr(_answers, "answer", lambda *_: own)
    _write(_device(tutor={"answer": 24}))
    assert _answers.answers_for(DAY, NOON)["tutor"] == own


def test_yesterdays_results_do_not_count_today() -> None:
    _write(_device("2026-12-23", tutor={"answer": 24}))
    assert _shared.units(DAY) == {}


def test_no_file_is_silent(caplog: pytest.LogCaptureFixture) -> None:
    assert _shared.units(DAY) == {}
    assert not caplog.records


def test_a_wrong_signature_counts_for_nothing(
    caplog: pytest.LogCaptureFixture,
) -> None:
    _write(_device(tutor={"answer": 60}), key=b"another key")
    assert _shared.units(DAY) == {}
    assert "signature" in caplog.text


def test_an_unreadable_file_counts_for_nothing(
    caplog: pytest.LogCaptureFixture,
) -> None:
    _paths.GATE_FACTS_FILE.write_text("{", encoding="utf-8")
    assert _shared.units(DAY) == {}
    assert "Cannot read" in caplog.text


def test_first_credit_is_the_earliest_on_any_pc() -> None:
    _write(
        _device(cs2={"answer": 0, "first_credit": "2026-12-14"}, review={"answer": 0}),
        _device(cs2={"answer": 0, "first_credit": "2026-12-10"}),
        _device(cs2={"answer": 0, "first_credit": "2026-12-30"}, tutor="bad"),
    )
    assert _shared.first_credits(DAY) == {"cs2": date(2026, 12, 10)}
