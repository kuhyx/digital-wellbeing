# Copyright (c) 2026 Krzysztof Rudnicki
"""Today's limits as the JSON contract the i3blocks block and the GUI read.

Every number comes from ``earned_time`` (the registry and its ``resolve``);
nothing here hard-codes a minute, so a registry bump changes the output with
no code change. The contract's keys are fixed -- an i3blocks script reads them.
"""

from __future__ import annotations

from datetime import UTC, datetime
from typing import TYPE_CHECKING, Any, Final, Literal, NotRequired, TypedDict

import earned_time
import sickdays

from daily_limits import (
    _answers,
    _compat,
    _focus,
    _leisure_now,
    _paths,
    _shadow,
    _sources,
)

if TYPE_CHECKING:
    from datetime import date

    from earned_time import Earner, Resolution, Term

    from daily_limits._shadow import LeisureShadow

Status = Literal["done", "todo", "unknown"]
_MINUTES_PER_HOUR: Final = 60


class Shutdown(TypedDict):
    """``shutdown`` block: HH:MM strings; ``applied`` is null when unreadable."""

    applied: str | None
    resolved: str
    floor: str
    ceiling: str


class Gaming(TypedDict):
    """``gaming`` block, for the enforcer's gaming day (06:00 to 06:00).

    ``day`` is the calendar date before 06:00; ``used_minutes`` is null when
    it cannot be read.
    """

    day: str
    budget_minutes: int
    used_minutes: int | None
    ceiling_minutes: int


class EarnerRow(TypedDict):
    """One ``earners`` entry, in registry order."""

    name: str
    label: str
    status: Status
    shutdown_minutes: int
    gaming_minutes: int


class TodoRow(TypedDict):
    """One ``todo`` entry: where shutdown lands once this one is done too.

    ``status`` tells a plain "not yet" from "could not check".
    """

    name: str
    label: str
    status: Literal["todo", "unknown"]
    shutdown_after: str


class Report(TypedDict):
    """The whole contract."""

    date: str
    generated_at: int
    sick: bool
    leisure_active: bool
    # False from 2026-11-16 (gaming day): no gaming budget exists, so no
    # reader may show the ``gaming`` / ``leisure_shadow`` numbers. Absent in
    # older payloads: readers treat that as True.
    gaming_enforced: bool
    shutdown: Shutdown
    gaming: Gaming
    earners: list[EarnerRow]
    todo: list[TodoRow]
    leisure_shadow: LeisureShadow
    # focus_project.status(today); absent when that package cannot be used.
    focus: NotRequired[dict[str, Any]]


def hhmm(minutes: int) -> str:
    """Minutes after midnight as ``HH:MM``."""
    hours, rest = divmod(minutes, _MINUTES_PER_HOUR)
    return f"{hours:02d}:{rest:02d}"


def _status(item: Earner, answer: int | None) -> Status:
    if answer is None:
        return "unknown"
    return "todo" if _compat.units_left(item, answer) else "done"


def _shown(term: Term) -> bool:
    """A top-up (``Earner.topup``) shows only once credited, never as a to-do.

    Not credited and "could not check" both hide it: a bonus nobody owed is
    not a missed task.
    """
    return not term.earner.topup or _status(term.earner, term.answer) == "done"


def _todo(resolution: Resolution) -> list[TodoRow]:
    """Not-done earners in registry order, each with the cumulative shutdown.

    Since 2027-01-01 (earned_time 0.29.0) a sick day walks like any other.
    Before it the walk starts from the resolved
    shutdown (20:00 plus what is done) and each step adds the earner's gaming
    pay still left: credits stack on 20:00 at gaming pay, or at shutdown pay
    once the gaming budget is gone (earned_time 0.22.0).
    """
    rows: list[TodoRow] = []
    stacks_gaming = resolution.sick and resolution.gaming_enforced
    shutdown = resolution.shutdown_minutes
    for term in resolution.terms:
        item: Earner = term.earner
        if item.topup or (
            term.answer is not None and not _compat.units_left(item, term.answer)
        ):
            continue
        left = (
            _compat.gaming_left(item, term.answer)
            if stacks_gaming
            else _compat.shutdown_left(item, term.answer, resolution.day)
        )
        shutdown = min(_compat.shutdown_ceiling(resolution.day), shutdown + left)
        rows.append(
            {
                "name": item.name,
                "label": item.label,
                "status": "unknown" if term.answer is None else "todo",
                "shutdown_after": hhmm(shutdown),
            }
        )
    return rows


def _resolve(day: date, moment: datetime) -> Resolution:
    """Resolve ``day`` as seen at ``moment``, its penalties delayed by maturity.

    Only today and the current gaming day are ever resolved here. Whether
    ``day`` is sick is asked of the pool for that same ``day`` (never today's
    answer for the gaming day), and an unreadable pool reads as not sick.
    """
    answers = _answers.answers_for(day, moment)
    first_paid = _answers.first_credits(day)
    sick = sickdays.is_sick_day(day)
    if first_paid is None:
        return earned_time.resolve(answers, day=day, sick=sick)
    return earned_time.resolve(answers, day=day, first_credits=first_paid, sick=sick)


def build(now: datetime | None = None) -> Report:
    """Resolve today (and the gaming day) into the contract; reads only."""
    moment = (now or datetime.now(tz=UTC)).astimezone()
    day = moment.date()
    resolution = _resolve(day, moment)
    # Before 06:00 the enforcer still bills yesterday: resolve that day's budget
    # so it and ``used_minutes`` describe the same gaming day.
    game_day = _answers.gaming_day(moment)
    gaming = resolution if game_day == day else _resolve(game_day, moment)
    applied = _sources.applied_shutdown(_paths.SCHEDULE_FILE, day)
    report: Report = {
        "date": day.isoformat(),
        "generated_at": int(moment.timestamp()),
        "sick": resolution.sick,
        # Phase 2 (contract C6): the gaming budget is the leisure budget from
        # the switch day on. Labels say "Leisure"; the keys stay ``gaming*``.
        "leisure_active": earned_time.leisure_active(
            game_day, path=_paths.LEISURE_FROM_FILE
        ),
        "gaming_enforced": gaming.gaming_enforced,
        "shutdown": {
            "applied": None if applied is None else hhmm(applied),
            "resolved": hhmm(resolution.shutdown_minutes),
            "floor": hhmm(resolution.base.shutdown_minutes),
            "ceiling": hhmm(_compat.shutdown_ceiling(day)),
        },
        "gaming": {
            "day": game_day.isoformat(),
            "budget_minutes": gaming.gaming_minutes,
            "used_minutes": _sources.gaming_used_minutes(
                _paths.PLAYTIME_STATE, game_day
            ),
            "ceiling_minutes": earned_time.gaming_ceiling_minutes_for(game_day),
        },
        "earners": [
            {
                "name": term.earner.name,
                "label": term.earner.label,
                "status": _status(term.earner, term.answer),
                # What is still earnable today: full value minus what the
                # credited units already paid (the tutor pays 60 units,
                # minus those credited).
                "shutdown_minutes": _compat.shutdown_left(
                    term.earner, term.answer, day
                ),
                "gaming_minutes": _compat.gaming_left(term.earner, term.answer),
            }
            for term in resolution.terms
            if _shown(term)
        ],
        "todo": _todo(resolution),
        # The shadow week (contract C5): the enforcer's would-be numbers for
        # the same gaming day, labelled from leisure-watch's live reasons.
        "leisure_shadow": _shadow.build(
            _paths.PLAYTIME_STATE,
            game_day,
            # Nothing shows the labels without a budget: leave leisure-watch be.
            _shadow.labels(
                _leisure_now.read(now=moment.timestamp())
                if gaming.gaming_enforced
                else None
            ),
        ),
    }
    focus = _focus.fetch(day)
    if focus is not None:
        report["focus"] = focus
    return report
