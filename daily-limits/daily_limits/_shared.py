# Copyright (c) 2026 Krzysztof Rudnicki
"""What the gates on the other PCs earned, from screen-locker's signed copy.

The tutor and CS2 practice may run on another PC, whose ledger is not here.
screen-locker syncs each PC's *results* and moves the shutdown time by them
(its ``_gate_facts``); without them the bar offered minutes that were already
paid (2026-12-24: "+1h" for a tutor day that had paid 24). A result can only
add, and a file that fails its signature counts for nothing.
"""

from __future__ import annotations

from datetime import date
import json
import logging
from typing import Any, Final

import earned_time

from daily_limits import _paths

_logger: Final = logging.getLogger(__name__)


def _devices() -> list[dict[str, Any]]:
    """Each other PC's document; empty when there is none to trust."""
    path = _paths.GATE_FACTS_FILE
    try:
        body = json.loads(path.read_text(encoding="utf-8"))
        key = _paths.KEY_FILE.read_bytes().strip()
    except FileNotFoundError:
        return []
    except (OSError, ValueError) as exc:
        _logger.warning("Cannot read the other PCs' gate results %s (%s)", path, exc)
        return []
    if not key or not isinstance(body, dict) or not earned_time.verified(body, key):
        _logger.warning("Gate results %s fail their signature; ignored", path)
        return []
    devices = body.get("devices")
    found = devices.values() if isinstance(devices, dict) else ()
    return [
        d for d in found if isinstance(d, dict) and isinstance(d.get("gates"), dict)
    ]


def units(day: date) -> dict[str, int]:
    """The most units another PC counted for ``day``, by gate name.

    The most, not the sum: two PCs that read one synced ledger both report it.
    """
    best: dict[str, int] = {}
    for device in _devices():
        if device.get("day") != day.isoformat():
            continue
        for name, fact in device["gates"].items():
            count = fact.get("answer") if isinstance(fact, dict) else None
            if isinstance(count, int) and count > best.get(name, 0):
                best[name] = count
    return best


def first_credits(day: date) -> dict[str, date]:
    """The first day up to ``day`` that each gate paid out on another PC."""
    first: dict[str, date] = {}
    for device in _devices():
        for name, fact in device["gates"].items():
            try:
                paid = date.fromisoformat(fact["first_credit"])
            except KeyError, TypeError, ValueError:
                continue
            if paid <= day:
                first[name] = min(paid, first.get(name, paid))
    return first
