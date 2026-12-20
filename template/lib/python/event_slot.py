"""Xtrigger: admit an event (a cycle) only when fewer than `limit` are in flight.

Cylc's runahead limit counts cycles from the oldest active one, so one slow or
stuck event holds every event behind it once the window fills: the SW4 queue
starves while a single old event finishes. This replaces that window with a
count. The flows set the runahead limit to the whole campaign and gate each
cycle's `start` task on this xtrigger, declared sequential, so cycle N + 1 is
not even spawned until cycle N is admitted: only one cycle ever waits here.

Each admission is recorded as a file, share/event_slots/<point>, written here
before the trigger reports success, so an event counts from the moment it is
admitted (not from when the scheduler gets round to running its `start`). An
admitted event is in flight while

- it has tasks in the pool (the scheduler drops a cycle's tasks once it
  completes), unless it is stuck: a failed or submit-failed task, and nothing
  preparing, submitted or running. A stuck event waits for a person
  (`cylc trigger`, or `cylc remove`) without holding a slot; once retriggered
  it counts again, so for a while more than `limit` may be in flight.
- or it has no tasks in the pool yet: nothing in its history but `start` (just
  admitted, or between `start` and its children being written).

Read from the workflow's public database (log/db), read-only. The scheduler
writes it every main loop, so its view lags by at most a loop; the admission
files cover the one gap that matters, an admitted event not yet in the pool.
"""

import sqlite3
from pathlib import Path

ACTIVE = {"preparing", "submitted", "running"}
FAILED = {"failed", "submit-failed"}


def in_flight(run_dir: Path, point: int) -> list[int]:
    """Return the admitted events before `point` that hold a slot."""
    slots = run_dir / "share" / "event_slots"
    admitted = sorted(int(p.name) for p in slots.glob("*") if p.name.isdigit())
    admitted = [cycle for cycle in admitted if cycle < point]
    if not admitted:
        return []
    uri = f"file:{run_dir / 'log' / 'db'}?mode=ro"
    with sqlite3.connect(uri, uri=True, timeout=30) as connection:
        pool: dict[int, set[str]] = {}
        for cycle, status in connection.execute("SELECT cycle, status FROM task_pool"):
            pool.setdefault(int(cycle), set()).add(status)
        history: dict[int, set[str]] = {}
        for cycle, name in connection.execute("SELECT cycle, name FROM task_states"):
            history.setdefault(int(cycle), set()).add(name)
    flying = []
    for cycle in admitted:
        if cycle in pool:
            statuses = pool[cycle]
            if not (statuses & FAILED and not statuses & ACTIVE):
                flying.append(cycle)
        elif history.get(cycle, set()) <= {"start"}:
            flying.append(cycle)
    return flying


def event_slot(point: str, limit: int, run_dir: str) -> tuple[bool, dict]:
    """Satisfied when fewer than `limit` earlier events are in flight.

    Parameters
    ----------
    point : str
        The cycle point asking (%(point)s).
    limit : int
        The most events in flight at once.
    run_dir : str
        The workflow run directory (%(workflow_run_dir)s).

    Returns
    -------
    tuple[bool, dict]
        Whether the event may start, and (when it may) the events it joined,
        broadcast to the cycle as `EVENTS_IN_FLIGHT_AT_START`.
    """
    root = Path(run_dir)
    if not (root / "log" / "db").exists():
        return False, {}
    flying = in_flight(root, int(point))
    if len(flying) >= int(limit):
        return False, {}
    slots = root / "share" / "event_slots"
    slots.mkdir(parents=True, exist_ok=True)
    (slots / str(int(point))).touch()
    return True, {"EVENTS_IN_FLIGHT_AT_START": " ".join(map(str, flying)) or "none"}
