"""The knobs of the heat guard: full fans, and a graphics card that may hang.

The card's driver can wait minutes for the card's own processor (27 Dec 2026:
five minutes at a time, while Xorg asked it for the monitors). Nothing can break
off such a wait. So every call to the card has a thread of its own and a
deadline: the guard goes on with the other parts, and the call ends by itself.
"""

from __future__ import annotations

import threading
from collections.abc import Callable
from pathlib import Path
from typing import Any

from quiet_hours import AWAY_STATE, MIN_KHZ, QuietHours, log, next_khz

FULL_DUTY, GPU_FAST_DUTY = 255, 200
CARD_S = 2.0  # a healthy card answers in milliseconds
_calls: list[threading.Thread] = []  # the one that hangs, if any


def on_card(work: Callable[[], Any]) -> Any:
    """Do ``work`` on the graphics card; TimeoutError while the card hangs.

    Late work still ends, in its thread. Until then nothing new is started.
    """
    _calls[:] = [call for call in _calls if call.is_alive()]
    if _calls:
        msg = "the graphics card still hangs"
        raise TimeoutError(msg)
    answer: list[Any] = []
    failed: list[Exception] = []

    def call() -> None:
        try:
            answer.append(work())
        except Exception as err:  # noqa: BLE001 - raised again below
            failed.append(err)

    thread = threading.Thread(target=call, daemon=True)
    thread.start()
    thread.join(CARD_S)
    if thread.is_alive():
        _calls.append(thread)
        msg = "the graphics card hangs"
        raise TimeoutError(msg)
    if failed:
        raise failed[0]
    return answer[0]


class FullFans(QuietHours):
    """The same knobs as in quiet hours, turned the other way."""

    # How far the worst part is past its ease mark. None: the lowest clock.
    past: float | None = None
    # The giving back waits for the card. Taken again before its end, the values
    # to give back would be the guard's own.
    leaving: bool = False

    def enter(self) -> None:
        """Take the fans and the clock, noting what they were."""
        if not self.leaving:
            super().enter()

    def step(self) -> None:
        """One tick: hold the fans, and slow the CPU down when a part is warm."""
        if self.leaving:
            return
        known = self.past is not None
        self.khz = next_khz(self.khz, self.past, 0, 0) if known else MIN_KHZ
        self.apply()

    def hold_gpu(self) -> None:
        """Keep the card's fans fast; a card that hangs gets it when it answers."""
        try:
            on_card(super().hold_gpu)
        except TimeoutError:
            return  # the missing readings are told

    def release(self) -> None:
        """Give everything back. ``state`` is there until the card has its part."""
        give_back = super().release

        def work() -> None:
            self.leaving = True
            try:
                give_back()
                log("the fans and the clock are as before")
            finally:
                self.leaving = False

        try:
            on_card(work)
        except TimeoutError:
            return  # it ends in its thread, or the next round tries again


def full_fans(sys_root: Path = Path("/sys"), run: Path = Path("/run")) -> FullFans:
    """The real machine's knobs."""
    return FullFans(
        sys_root=sys_root,
        state=run / AWAY_STATE.name,
        start_duty=FULL_DUTY,
        duty=FULL_DUTY,  # a restart after a crash goes on without ``enter``
        gpu_duty=GPU_FAST_DUTY,
    )
