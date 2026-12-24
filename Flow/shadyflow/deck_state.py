"""Read-only Serato DJ Pro 4.0.0 current-session loaded deck snapshot.

Observed on an actual authorized Mac: an open history_session has end_time=-1;
loading/replacing/ejecting a track creates history_entry rows even before playback.
Older rows may remain open after replacement; the newest event per deck in a current verified
application launch's newest open session describe loaded state. The table name
is historical; its *current open state* is distinct from prior play history.
Never use the played flag, a closed row, or any past session as active playback.
No database writes, no model import, no full library scan.
"""
from __future__ import annotations
import argparse
import json
import math
import os
from pathlib import Path
import sqlite3
import sys
import time

_SESSION_COLUMNS = {"id", "start_time", "end_time"}
_ENTRY_COLUMNS = {"id", "session_id", "asset_id", "deck", "start_time", "end_time",
                  "name", "artist", "portable_id", "bpm", "key"}
_MAX_QUERY_SECONDS = 0.45
_CLOCK_TOLERANCE = 2.0


def default_db():
    return Path.home() / "Library/Application Support/Serato/Library/master.sqlite"


def unavailable(state):
    return {"ok": False, "state": state, "session_id": None, "session_start": None,
            "last_loaded": None, "decks": []}


def _number(value):
    if isinstance(value, bool):
        return None
    try:
        n = float(value)
    except (TypeError, ValueError, OverflowError):
        return None
    return n if math.isfinite(n) else None


def _integer(value):
    # Real schema declares INTEGER; preserve exact 64-bit row identifiers.
    return value if type(value) is int and 0 <= value <= 2**63-1 else None


def _text(value, limit=500):
    # Do not silently truncate an exact observed title or portable ID.
    if not isinstance(value, str) or len(value) > limit or "\x00" in value:
        return ""
    return value.strip()


def snapshot(path, launch_time, *, now=None):
    """One consistent, bounded read transaction on the live WAL database.

    Caller must independently authenticate the running PID and launch timestamp
    before and after this read. Refuse stale/closed/ambiguous session snapshots.
    No private paths or historical names are emitted.
    """
    now = time.time() if now is None else _number(now)
    launch = _number(launch_time)
    if launch is None or now is None or launch <= 0 or launch > now + _CLOCK_TOLERANCE:
        return unavailable("launch_unverified")
    con = None
    try:
        p = Path(path).expanduser().resolve(strict=True)
        if not p.is_file():
            return unavailable("database_unavailable")
        # Do not use immutable=1: that would ignore the live WAL.
        con = sqlite3.connect(p.as_uri() + "?mode=ro", uri=True, timeout=0.15)
        con.row_factory = sqlite3.Row
        deadline = time.monotonic() + _MAX_QUERY_SECONDS
        con.set_progress_handler(lambda: int(time.monotonic() > deadline), 500)
        con.execute("PRAGMA query_only=ON")
        con.execute("BEGIN")
        for table, needed in (("history_session", _SESSION_COLUMNS),
                              ("history_entry", _ENTRY_COLUMNS)):
            columns = {str(r[1]).lower() for r in con.execute(f"PRAGMA table_info({table})")}
            if not needed.issubset(columns):
                return unavailable("schema_unverified")
        # Latest ID is the Serato session sequence. A newer *closed* session
        # invalidates older open or orphaned sessions rather than reviving them.
        session = con.execute(
            "SELECT id,start_time,end_time FROM history_session ORDER BY id DESC LIMIT 1"
        ).fetchone()
        if session is None:
            return unavailable("no_current_session")
        sid = _integer(session["id"])
        start = _number(session["start_time"])
        end = _number(session["end_time"])
        if sid is None or start is None or end is None:
            return unavailable("session_unverified")
        if end != -1:
            return unavailable("session_closed")
        if start < launch - _CLOCK_TOLERANCE or start > now + _CLOCK_TOLERANCE:
            return unavailable("session_stale")
        # Refuse competing *current launch* open sessions. An orphaned open
        # row from an earlier process is never selected.
        current = con.execute(
            "SELECT id FROM history_session WHERE end_time=-1 AND start_time>=? LIMIT 2",
            (launch - _CLOCK_TOLERANCE,),
        ).fetchall()
        if len(current) != 1 or _integer(current[0]["id"]) != sid:
            return unavailable("session_ambiguous")
        # The latest event per deck wins even if its predecessor was left
        # open. A closed latest event means empty, not an invitation to
        # resurrect an older orphan. This matches the Swift live reader.
        unsupported = con.execute(
            "SELECT 1 FROM history_entry WHERE session_id=? AND end_time=-1 "
            "AND (deck IS NULL OR CAST(deck AS TEXT) NOT IN ('1','2')) LIMIT 1",
            (sid,),
        ).fetchone()
        if unsupported is not None:
            return unavailable("deck_unverified")
        opened = {}
        order = []
        for deck in (1, 2):
            row = con.execute(
                "SELECT id,deck,start_time,end_time,name,artist,portable_id,bpm,key "
                "FROM history_entry WHERE session_id=? AND CAST(deck AS TEXT)=? "
                "ORDER BY id DESC LIMIT 1", (sid, str(deck)),
            ).fetchone()
            if row is None:
                continue
            rid = _integer(row["id"])
            loaded = _number(row["start_time"])
            end_time = _number(row["end_time"])
            if (rid is None or loaded is None or end_time is None
                    or loaded < start - _CLOCK_TOLERANCE or loaded > now + _CLOCK_TOLERANCE
                    or (end_time != -1 and not loaded - _CLOCK_TOLERANCE <= end_time <= now + _CLOCK_TOLERANCE)):
                return unavailable("load_unverified")
            if end_time != -1:
                continue
            title = _text(row["name"])
            artist = _text(row["artist"])
            raw_portable = row["portable_id"]
            portable = raw_portable if isinstance(raw_portable, str) and 0 < len(raw_portable) <= 4096 and "\x00" not in raw_portable else ""
            bpm = _number(row["bpm"])
            opened[deck] = {
                "number": deck, "loaded": True, "event_id": rid, "loaded_at": loaded,
                "title": title, "artist": artist, "portable_id": portable,
                "bpm": bpm if bpm is not None and 30 <= bpm <= 300 else None,
                "key": _text(row["key"], 64),
            }
            order.append((loaded, rid, deck))
        # Explicit absence of an open row in this verified session is empty,
        # as confirmed by ejection on 4.0.0. 'loaded' is never 'playing'.
        decks = [opened.get(n, {"number": n, "loaded": False, "event_id": None,
                                "loaded_at": None, "title": "", "artist": "",
                                "portable_id": "", "bpm": None, "key": ""})
                 for n in (1, 2)]
        return {"ok": True, "state": "current_loaded_state", "session_id": sid,
                "session_start": start, "last_loaded": max(order)[2] if order else None,
                "decks": decks}
    except FileNotFoundError:
        return unavailable("database_unavailable")
    except (sqlite3.Error, OSError, TypeError, ValueError, OverflowError):
        # Never leak private song or file paths in diagnostic output.
        return unavailable("database_unavailable")
    finally:
        if con is not None:
            con.close()


def main(argv=None):
    p = argparse.ArgumentParser(description="Read-only current Serato loaded deck metadata")
    p.add_argument("--launch-time", type=float, required=True)
    args = p.parse_args(argv)
    report = snapshot(default_db(), args.launch_time)
    payload = json.dumps(report, ensure_ascii=False, allow_nan=False) + "\n"
    if sys.stdout is None:
        with os.fdopen(os.dup(1), "w", encoding="utf-8") as stream:
            stream.write(payload)
            stream.flush()
    else:
        sys.stdout.write(payload)
        sys.stdout.flush()
    return 0 if report["ok"] else 1
