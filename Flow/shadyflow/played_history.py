"""Display-only exact current-session recorded plays, not transport evidence.

Serato can mark a loaded track played before audible output. We present only
completed played=1 events in the positively verified, still-open session.
Short events are included here; the >=30 s anti-repeat/history-ranking rule
remains independently unchanged. No audio is read, copied or modified.
"""
from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
import hashlib
import math
import sqlite3
import time

from .core import positive_bpm, path_key, UNKNOWN
from .genre import style_payload
from .library_import import candidates as portable_candidates, inside
from .serato import connect, columns, first, q

MAX_PLAYED_TRACKS=72
MAX_PREVIOUS_SEARCH=216
MAX_SESSION_ENTRIES=8192
MAX_QUERY_SECONDS=.65
EARLIEST_TIME=946684800


def _session_id(value):
    if isinstance(value,str) and value.isascii() and value.isdigit() and len(value)<=19:
        value=int(value)
    return value if type(value) is int and 0<value<=2**63-1 else None


def _text(value,limit=512):
    return value.strip() if isinstance(value,str) and len(value)<=limit and "\x00" not in value else ""


def _path(raw,db,home):
    # The same exact, lexical central-library paths used by import. Never
    # search another folder, derive from a title, or follow a link here.
    if not isinstance(raw,str) or not raw:return None
    options=portable_candidates(raw,Path(db),[],Path(home))
    keys={path_key(p) for p in options}
    return next(iter(keys)) if len(keys)==1 else None


@dataclass(frozen=True)
class RecordedEvent:
    event_id: str
    path: str|None
    title: str
    artist: str
    bpm: float|None
    key: str
    genre: str
    started_at: int
    ended_at: int
    deck: str=""


@dataclass(frozen=True)
class PlayedSession:
    state: str
    count: int|None=None
    events: tuple=()
    db: Path|None=None
    home: Path|None=None
    observed_at: int|None=None

    def recent_tracks(self,tracks,current_path,*,limit=5,max_gap=15*60):
        """Recent qualified *closed* plays for set context only.

        Use exact indexed paths; skip contradictory, unplayed, very short,
        open, stale, ambiguous simultaneous rows and same-recording reloads.
        Keep the separately displayed history/count intact.
        """
        if self.state!="ready":return ()
        from dataclasses import replace
        from .live_rank import recording_identity,same_recording
        # Load/start order approximates adjacent selections more accurately
        # than close/end time when two decks overlap.
        ordered=sorted(self.events,key=lambda e:(e.started_at,e.ended_at),reverse=True)
        qualifying=[]
        for event in ordered:
            if event.ended_at-event.started_at<30 or event.path not in tracks:continue
            track=tracks[event.path]
            if current_path==event.path:continue
            qualifying.append((event,track))
        if not qualifying:return ()
        last=qualifying[0][0].started_at
        if self.observed_at and self.observed_at-qualifying[0][0].ended_at>max_gap:return ()
        recent=[];seen=[]
        from itertools import groupby
        for begin,group in groupby(qualifying,key=lambda pair:pair[0].started_at):
            if last-begin>max_gap:break
            batch=list(group)
            # Identical path duplicates are harmless; competing simultaneous
            # candidates cannot establish an ordered stage history.
            if len({e.path for e,t in batch})!=1:continue
            event,track=batch[0]
            identity=recording_identity(track)
            if any(same_recording(identity,p) for p in seen):continue
            seen.append(identity)
            # History BPM/key are explicitly recorded metadata, not evidence
            # of live pitch; where valid, use the historical tag in context.
            recent.append(replace(track,bpm=event.bpm if event.bpm else track.bpm))
            if len(recent)>=limit:break
        return tuple(recent)

    def payload(self,tracks,roots,verify=None,*,current_path=None,reference_portable_id=None):
        result={"played_history_state":self.state,"played_tracks":[],
                "previous_track":None,"session_recorded_count":self.count}
        if self.state!="ready":return result
        roots=tuple(Path(r) for r in roots or ())
        # Reference is an exact indexed local identity OR a verified portable
        # ID from the real Deck. Never exclude/choose by fuzzy song titles.
        current=path_key(current_path) if current_path else None
        if not current and reference_portable_id:
            current=_path(reference_portable_id,self.db,self.home)
        reference_unknown=bool(reference_portable_id and not current)
        rendered={}
        def row(event):
            if event.event_id in rendered:return rendered[event.event_id]
            t=tracks.get(event.path) if event.path is not None else None
            if t is not None and t.path!=event.path:t=None
            title=event.title or (_text(t.title) if t is not None else "") or "曲名未记录"
            artist=event.artist or (_text(t.artist) if t is not None else "")
            bpm=event.bpm if event.bpm is not None else ((positive_bpm(t.bpm) or None) if t is not None else None)
            key=event.key or (_text(t.key) if t is not None else "")
            if event.genre:
                style={"genre":event.genre,"genre_source":"Serato 历史记录标签","genre_confidence":"high"}
            elif t is not None:
                style=style_payload(t)
            else:
                style={"genre":UNKNOWN,"genre_source":"历史未记录曲风","genre_confidence":"unknown"}
            item={"id":event.event_id,"title":title,"artist":artist,"bpm":bpm,"key":key,
                  **style,"score":0,"audio_similarity":None,
                  "reason":"Serato 本场已结束播放标记（非已证实可听输出）",
                  "started_at":event.started_at,"last_played_at":event.ended_at}
            # Expose an artwork file only for a positively authorized exact
            # indexed path and a fresh safe_stat. Historical missing tracks
            # remain visible with their recorded metadata, never an arbitrary
            # filesystem reference.
            if (t is not None and roots and verify is not None and
                any(inside(Path(t.path),r) for r in roots)):
                try:st=verify(t)
                except (OSError,ValueError,TypeError):st=None
                if st and (not t.mtime or (t.mtime==st.st_mtime_ns and t.size==st.st_size)):
                    item["artwork_file"]=t.path
            rendered[event.event_id]=item
            return item
        result["played_tracks"]=[row(e) for e in self.events[:MAX_PLAYED_TRACKS]]
        if not reference_unknown:
            previous=next((e for e in self.events if current is None or
                           (e.path is not None and e.path!=current)),None)
            if previous is not None:result["previous_track"]=row(previous)
        return result


def read_played_session(db,current_session_id,*,now=None,home=None):
    """Bounded current-session query accepting only the verified session ID.

    The caller must authenticate the actual Serato launch/current session
    before supplying ID. Recheck that this is still the newest open DB
    session, not a stale closed/orphan row after a restart. Exact metadata
    from history may remain visible even without audio-folder permission.
    """
    sid=_session_id(current_session_id)
    if sid is None:return PlayedSession("not_requested" if current_session_id is None else "session_unverified")
    now=time.time() if now is None else now
    if type(now) not in (int,float) or not math.isfinite(now):return PlayedSession("invalid_request")
    home=Path.home() if home is None else Path(home)
    con=None;deadline=time.monotonic()+MAX_QUERY_SECONDS
    try:
        con=connect(db)
        con.set_progress_handler(lambda:int(time.monotonic()>deadline),500)
        con.execute("BEGIN")
        sc=columns(con,"history_session");hc=columns(con,"history_entry")
        if not {"id","start_time","end_time"}.issubset(sc) or not {
            "id","session_id","asset_id","portable_id","played","start_time","end_time"
        }.issubset(hc):return PlayedSession("schema_unverified")
        session=con.execute("SELECT id,start_time,end_time FROM history_session ORDER BY id DESC LIMIT 1").fetchone()
        if (session is None or session[0]!=sid or session[2]!=-1 or
            type(session[1]) not in (int,float) or not EARLIEST_TIME<=session[1]<=now):
            return PlayedSession("session_unverified")
        session_start=session[1]
        predicate=("h.session_id=? AND h.played=1 AND h.start_time>=? "
                   "AND h.end_time>=h.start_time AND h.end_time<=? "
                   "AND typeof(h.start_time) IN ('integer','real') "
                   "AND typeof(h.end_time) IN ('integer','real')")
        params=(sid,session_start,now)
        count=con.execute("SELECT count(*) FROM (SELECT h.id FROM history_entry h WHERE "+
            predicate+" LIMIT ?)",params+(MAX_SESSION_ENTRIES+1,)).fetchone()[0]
        if count>MAX_SESSION_ENTRIES:return PlayedSession("session_limit")
        # History's observed title column is name. Select bounded explicit
        # fields; older schemas without metadata can use an exact indexed path.
        def field(name,limit=513):
            return "substr(h."+q(name)+",1,"+str(limit)+")" if name else "NULL"
        title=first(hc,"name","title","track_title")
        artist=first(hc,"artist","track_artist");bpm=first(hc,"bpm","tempo")
        key=first(hc,"key","initial_key");genre=first(hc,"genre")
        ac=columns(con,"asset")
        # Only exact asset_id can recover missing portable_id metadata; a
        # present history portable_id is never substituted on conflict.
        join=bool({"id","portable_id"}.issubset(ac))
        fallback="substr(a.portable_id,1,4097)" if join else "NULL"
        expressions=["h.id","substr(h.portable_id,1,4097)",fallback,field(title),field(artist),
            ("h."+q(bpm)) if bpm else "NULL",field(key),field(genre),"h.start_time","h.end_time",field(first(hc,"deck"),8)]
        sql="SELECT "+",".join(expressions)+" FROM history_entry h"
        if join:sql+=" LEFT JOIN asset a ON a.id=h.asset_id"
        sql+=" WHERE "+predicate+" ORDER BY h.end_time DESC,h.start_time DESC,h.id DESC LIMIT ?"
        records=[]
        for row in con.execute(sql,params+(MAX_PREVIOUS_SEARCH,)):
            if time.monotonic()>deadline:raise TimeoutError
            eid,raw,fallback_raw,name,performer,tempo,key_value,style,begin,end,deck=row
            if type(eid) is not int or eid<1:continue
            if raw not in (None,""):
                path=_path(raw,db,home)
                # A contradictory indexed asset ID isn't reliable evidence.
                linked=_path(fallback_raw,db,home)
                if linked and linked!=path:path=None
            else:
                path=_path(fallback_raw,db,home)
            identity=hashlib.sha256(f"recorded:{sid}:{eid}".encode()).hexdigest()[:24]
            records.append(RecordedEvent(identity,path,_text(name),_text(performer),
                positive_bpm(tempo) or None,_text(key_value),_text(style),int(begin),int(end),str(deck or "")[:8]))
        return PlayedSession("ready",count,tuple(records),Path(db),home,int(now))
    except TimeoutError:
        return PlayedSession("deadline")
    except sqlite3.OperationalError:
        return PlayedSession("deadline" if time.monotonic()>deadline else "database_unavailable")
    except (OSError,ValueError,TypeError,sqlite3.Error):
        return PlayedSession("database_unavailable")
    finally:
        if con is not None:con.close()
