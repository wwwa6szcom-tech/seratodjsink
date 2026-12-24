"""Local, bounded read-only category evidence for DJ NB's live recommendations.

Serato's history records deck loads marked played, not audible output. A
qualified entry is a closed record with played=1 and >=30 s dwell. Historical
neighbors are directional adjacent qualified loads on different decks in the
same completed session, never a claim of a heard mix. No music bytes are read.
The caller must perform safe local-file verification before displaying matches.
"""
from __future__ import annotations

from collections import defaultdict
from bisect import bisect_left
from itertools import groupby
from pathlib import Path
import math
import sqlite3
import time
import unicodedata

from .core import path_key
from .library_import import candidates as portable_candidates, inside, safe_stat, path_signature
from .serato import connect, columns

NEW_DAYS = 15
DORMANT_DAYS = 30
HABIT_LOOKBACK_DAYS = 3650
DWELL_SECONDS = 30
MAX_ADJACENT_GAP = 120
MAX_LOAD_INTERVAL = 15 * 60
MAX_ASSETS = 100_000
MAX_HISTORY_ROWS = 250_000
# Warm queries should remain short; a first generation may need longer to
# open a cold SQLite page cache and read ~137k historical rows. Reserve a
# bounded presentation phase even when the history stage times out.
MAX_QUERY_SECONDS = 2.5
MAX_COLD_QUERY_SECONDS = 5.5
PRESENTATION_RESERVE_SECONDS = .45
DAY = 86_400
# Epoch seconds explicitly observed in Serato 4.0.0. Dates before 2000,
# millisecond-looking values and future timestamps are not silently converted.
EARLIEST_TIME = 946684800


def _epoch(value, now):
    if type(value) not in (int, float) or not math.isfinite(value):
        return None
    return int(value) if EARLIEST_TIME <= value <= now else None


def _count(value):
    return value if type(value) is int and value >= 0 else None


def _result(state="ready"):
    return dict(state=state, habits={}, new={}, dormant={}, current_session_played=set(),
                current_session_verified=False, unknowns=dict(added_date=0, last_play=0, play_count=0, count_zero=0,
                              conflicting_count=0), new_days=NEW_DAYS,
                dormant_days=DORMANT_DAYS, habit_lookback_days=HABIT_LOOKBACK_DAYS,
                evidence="qualified_adjacent_deck_loads_not_audible_mix")


def _contained_paths(tracks, roots):
    # This is lexical authorization, not a filesystem walk. Avoid building
    # each Path three times and constructing every ancestor for every track.
    root_parts=tuple(Path(r).parts for r in roots or ())
    if not root_parts:return set()
    allowed=set()
    for raw in tracks:
        if not isinstance(raw,str) or "\x00" in raw:continue
        p=Path(raw); parts=p.parts
        if not p.is_absolute() or ".." in parts:continue
        if any(parts[:len(root)]==root for root in root_parts):
            allowed.add(path_key(p))
    return allowed


class _Resolver:
    def __init__(self, db, allowed, home):
        self.db=Path(db);self.allowed=allowed;self.home=Path(home)
        self.cache={}
    def __call__(self, raw):
        # Absolute and central boot-volume-relative IDs only, using exactly
        # the importer's portable path semantics. No file stats or basename.
        if not isinstance(raw,str) or not 0<len(raw)<=4096 or "\x00" in raw:return None
        if raw in self.cache:return self.cache[raw]
        # Fast exact comparison for the overwhelmingly common local portable
        # IDs; the existing strict importer resolves uncommon URI aliases.
        quick=unicodedata.normalize("NFC",raw)
        if quick.startswith(("Users/","Volumes/")):quick="/"+quick
        if quick in self.allowed:
            self.cache[raw]=quick;return quick
        # A canonical absolute/central volume path not present in the exact
        # authorized set cannot become authorized through the slower importer.
        # Preserve its normal URI/Windows/separator normalization on uncommon
        # noncanonical spellings. This avoids thousands of negative Path
        # resolutions for known inaccessible/off-index assets in a large DB.
        if (quick.startswith("/") and not quick.startswith("//") and "//" not in quick
            and "\\" not in quick and "/./" not in quick and not quick.endswith("/.")
            and "/../" not in quick and not quick.endswith("/..")):
            self.cache[raw]=None;return None
        paths=portable_candidates(raw,self.db,[],self.home)
        keys={path_key(p) for p in paths}
        result=next(iter(keys)) if len(keys)==1 else None
        if result not in self.allowed:result=None
        self.cache[raw]=result
        return result


def capture_birthtimes(tracks, roots, now=None, days=NEW_DAYS, yield_every=128):
    """Explicit OFFSTAGE scan of already authorized indexed paths only.

    Return recent macOS birthtime evidence plus verified fingerprint.
    Linux ctime is not creation time; never use it. No recursion or audio read.
    Do not call from a live recommendation query.
    """
    now=time.time() if now is None else float(now)
    cutoff=now-days*DAY
    saved={}
    for i,path in enumerate(sorted(_contained_paths(tracks,roots)),1):
        try:st=safe_stat(path,roots)
        except (OSError,ValueError,TypeError):st=None
        if st:
            birth=_epoch(getattr(st,"st_birthtime",None),now)
            if birth is not None and birth>=cutoff:
                saved[path]=dict(birthtime=birth,mtime_ns=st.st_mtime_ns,size=st.st_size)
        if yield_every and i%yield_every==0:time.sleep(.015)
    return saved


def birthtime_still_matches(meta, st):
    """The display-side verifier rechecks existence and exact birth evidence."""
    return bool(st and meta and int(getattr(st,"st_birthtime",0))==meta.get("birthtime") and
                ("birthtime_mtime_ns" not in meta or st.st_mtime_ns==meta["birthtime_mtime_ns"]) and
                ("birthtime_size" not in meta or st.st_size==meta["birthtime_size"]))


class CategoryMemory:
    """Demand-only in-memory cache owned by the resident recommendation worker.

    Completed-history adjacency/last-play and asset dates/counts are rebuilt
    only when exact authorized index identity, asset inventory dates, database
    identity or completed-session generation changes. Each warm query reads
    only the small session table/asset aggregate and indexed current-session
    records. No background tasks, persistent media copies or DB modification.

    Pass index_identity from the caller's exact metadata-index generation.
    An exact path-list signature is checked each query; unchanged path lists
    reuse the authorized lexical set even if a fresh dict object is passed.
    A changed index generation always refreshes asset metadata.
    """
    def __init__(self):
        self._key=None
        self._summary=None
        self._metadata_key=None
        self._metadata=None
        self._authorized_key=None
        self._allowed=None
        self._signature=None
        self.build_count=0 # testable diagnostics; contains no private paths
        self.metadata_build_count=0

    def _authorized(self,tracks,roots,index_identity):
        roots_key=tuple(sorted(map(str,roots or ())))
        source_signature=path_signature(p for p in tracks if isinstance(p,str))
        key=(source_signature,roots_key,index_identity)
        if self._authorized_key!=key:
            self._allowed=_contained_paths(tracks,roots)
            self._signature=path_signature(self._allowed)
            self._authorized_key=key
        return self._allowed,self._signature,roots_key

    def _active_sessions(self,con,now,current_session_id):
        active=set()
        if isinstance(current_session_id,str) and current_session_id.isascii() and current_session_id.isdigit() and len(current_session_id)<=18:
            current_session_id=int(current_session_id)
        verified=None
        if type(current_session_id) is int and current_session_id>0:
            # Only a caller-provided exact existing session can be attributed
            # to tonight. Other open sessions merely invalidate past evidence.
            if con.execute("SELECT id FROM history_session WHERE id=?",(current_session_id,)).fetchone():
                verified=current_session_id;active.add(verified)
        # Sessions themselves are small (observed ~1k). Open history rows
        # are checked only in a bounded recent session, with a session_id
        # predicate, never an unindexed scan of the whole entry table.
        for sid,end,start in con.execute("SELECT id,end_time,start_time FROM history_session ORDER BY id DESC LIMIT 8"):
            if type(sid) is not int:continue
            if end is None or end<=0:
                active.add(sid)
            elif type(start) in (int,float) and start>=now-12*3600:
                if con.execute("SELECT 1 FROM history_entry WHERE session_id=? AND (end_time IS NULL OR end_time<=0) LIMIT 1",(sid,)).fetchone():
                    active.add(sid)
        return active,verified

    @staticmethod
    def _asset_generation(con,ac):
        # Date/inventory changes invalidate new-track evidence. Do not key
        # on live dj_play_count increments: historical counts are a closed
        # session snapshot, refreshed at the next completed-session change.
        dates="max(time_added),sum(time_added)" if "time_added" in ac else "NULL,NULL"
        missing="sum(CASE WHEN is_missing=1 THEN 1 ELSE 0 END)" if "is_missing" in ac else "NULL"
        return tuple(con.execute("SELECT count(*),max(id),"+dates+","+missing+" FROM asset").fetchone())

    @staticmethod
    def _session_generation(con,active):
        sql="SELECT count(*),max(id),max(end_time) FROM history_session WHERE end_time>0"
        params=tuple(sorted(active))
        if params:sql+=" AND id NOT IN ("+",".join("?" for _ in params)+")"
        return tuple(con.execute(sql,params).fetchone())

    @staticmethod
    def _resolve_history(summary,aid,raw):
        linked=summary["by_id"].get(aid)
        if raw not in (None,""):
            actual=summary["resolver"](raw)
            if linked is not None:return actual if actual==linked else None
            return actual if aid in (None,0) and actual in summary["by_path"] else None
        return linked

    def _build_metadata(self,con,db,allowed,home,now,ac,check_budget):
        resolver=_Resolver(db,allowed,home)
        expressions=["id","substr(portable_id,1,4097)",
                     "time_added" if "time_added" in ac else "NULL",
                     "dj_play_count" if "dj_play_count" in ac else "NULL"]
        pred=[]
        if "type" in ac:pred.append("type='audio'")
        if "is_missing" in ac:pred.append("coalesce(is_missing,0)=0")
        where=" WHERE "+" AND ".join(pred) if pred else ""
        by_id={};by_path={}
        for i,row in enumerate(con.execute("SELECT "+",".join(expressions)+" FROM asset"+where+" LIMIT ?",(MAX_ASSETS+1,))):
            if i>=MAX_ASSETS:raise ValueError("asset_limit")
            if i%256==0:check_budget()
            aid,raw,added,count=row;path=resolver(raw)
            if path is None:continue
            if type(aid) is int:by_id[aid]=path
            # Validate at query time as well; a future timestamp in today's
            # corrupt data cannot turn into a recommendation without refresh.
            added=_epoch(added,now);count=_count(count)
            entry=by_path.setdefault(path,dict(added_at=None,play_count=None))
            if added is not None:entry["added_at"]=max(entry["added_at"] or added,added)
            if count is not None:entry["play_count"]=max(entry["play_count"] if entry["play_count"] is not None else count,count)
        check_budget()
        return dict(by_id=by_id,by_path=by_path,resolver=resolver)

    @staticmethod
    def _empty_history(metadata,state):
        return dict(**metadata,last_play={},history_count=defaultdict(int),
                    links=defaultdict(lambda:defaultdict(list)),state=state)

    def _build_history(self,con,metadata,now,hc,sc,active,check_budget):
        # Work in separate containers. An interrupted historical scan can
        # never publish partial last-play or directional counts.
        summary=self._empty_history(metadata,"ready")
        required={"id","session_id","asset_id","portable_id","deck","played","start_time","end_time"}
        if not required.issubset(hc) or not {"id","start_time","end_time"}.issubset(sc):
            summary["state"]="history_unsupported";return summary
        total=con.execute("SELECT count(*) FROM (SELECT id FROM history_entry LIMIT ?)",(MAX_HISTORY_ROWS+1,)).fetchone()[0]
        if total>MAX_HISTORY_ROWS:
            summary["state"]="history_limit";return summary
        sql="""
            SELECT h.session_id,h.start_time,h.end_time,h.id,h.asset_id,
                   substr(h.portable_id,1,4097),h.deck,s.start_time,s.end_time
            FROM history_entry h JOIN history_session s ON s.id=h.session_id
            WHERE h.played=1 AND h.start_time>=? AND h.end_time<=?
              AND h.end_time-h.start_time>=? AND s.end_time>0
            """
        params=[EARLIEST_TIME,now,DWELL_SECONDS]
        if active:
            sql+=" AND h.session_id NOT IN ("+",".join("?" for _ in active)+")"
            params.extend(sorted(active))
        sql+=" ORDER BY h.session_id,h.start_time,h.id"
        entries=con.execute(sql,params)
        last_play=summary["last_play"];history_count=summary["history_count"]
        links=summary["links"]; prev=None;processed=0
        for (_session,_start),group in groupby(entries,key=lambda row:(row[0],row[1])):
            # Serato can add duplicated same-second history rows, including
            # same-file/cross-deck reloads. A single exact path is one
            # qualified selection; multiple competing paths remain ambiguous
            # and interrupt directional evidence.
            resolved={}
            invalid=False
            for row in group:
                processed+=1
                if processed%256==0:check_budget()
                sid,begin,end,eid,aid,raw,deck,session_start,session_end=row
                if (_epoch(session_start,now) is None or _epoch(session_end,now) is None
                    or begin<session_start or session_end<end):
                    invalid=True;continue
                path=self._resolve_history(summary,aid,raw)
                if not path:invalid=True;continue
                existing=resolved.get(path)
                if existing:
                    # Cross-deck simultaneous same path: do not choose the
                    # physical deck arbitrarily, but count the recording once.
                    deck=existing[3] if existing[3]==str(deck) else ""
                    end=max(existing[2],int(end))
                resolved[path]=(sid,int(begin),int(end),str(deck),path)
            for path,evt in resolved.items():
                sid,begin,end,deck,path=evt
                last_play[path]=max(last_play.get(path,0),end)
                repeated=bool(prev is not None and prev[0]==sid and prev[4]==path
                              and begin<=prev[2]+30)
                # Adjacent overlapping/reloaded exact same path does not
                # learn another repetition. A later deliberate repeat after
                # a different qualified selection or real gap still counts.
                if not repeated:history_count[path]+=1
            if invalid or len(resolved)!=1:
                prev=None;continue
            evt=next(iter(resolved.values()))
            sid,begin,end,deck,path=evt
            if prev is not None and prev[0]==sid and prev[4]==path and begin<=prev[2]+30:
                # Carry the latest deck for a known reload; never create a
                # self-transition. Preserve the earliest dwell start.
                prev=(sid,prev[1],max(prev[2],end),deck,path)
                continue
            # Store all directional links once. Lookback is then calculated
            # for the requested reference with binary search, not rescanning SQL.
            if (prev is not None and prev[0]==sid and prev[4] and path and path!=prev[4]
                and deck in ("1","2","3","4") and prev[3] in ("1","2","3","4") and prev[3]!=deck
                and prev[1]<begin<=prev[1]+MAX_LOAD_INTERVAL
                and begin<=prev[2]+MAX_ADJACENT_GAP):
                links[prev[4]][path].append(begin)
            prev=evt
        for targets in links.values():
            for timestamps in targets.values():timestamps.sort()
        check_budget()
        return summary

    def _current_played(self,con,summary,active,now,check_budget):
        if not active or summary["state"]=="history_unsupported":return {}
        params=tuple(sorted(active))+(EARLIEST_TIME,now,DWELL_SECONDS)
        sql=("SELECT session_id,asset_id,substr(portable_id,1,4097),end_time FROM history_entry "
             "WHERE session_id IN ("+",".join("?" for _ in active)+") AND played=1 "
             "AND start_time>=? AND end_time<=? AND end_time-start_time>=? LIMIT 8193")
        result={}
        for i,(sid,aid,raw,end) in enumerate(con.execute(sql,params)):
            if i>=8192:raise ValueError("current_session_limit")
            if i%128==0:check_budget()
            path=self._resolve_history(summary,aid,raw)
            if path:
                per_session=result.setdefault(sid,{})
                per_session[path]=max(per_session.get(path,0),int(end))
        return result

    def context(self,db,current_track_path,tracks_dict,roots,
                reference_portable_id=None, *, current_session_id=None,
                birthtimes=None,file_births=None,now=None,home=None,new_days=NEW_DAYS,
                dormant_days=DORMANT_DAYS,habit_lookback_days=HABIT_LOOKBACK_DAYS,
                deadline_seconds=None,include=("habits","new","dormant"),
                index_identity=None,avoid_repeats=True):
        out=_result()
        now=time.time() if now is None else float(now)
        out.update(new_days=new_days,dormant_days=dormant_days,habit_lookback_days=habit_lookback_days)
        cutoff=now-new_days*DAY;dormant_cutoff=now-dormant_days*DAY
        habit_cutoff=now-habit_lookback_days*DAY
        if not math.isfinite(now) or not 1<=new_days<=365 or not 1<=dormant_days<=3650 or not 1<=habit_lookback_days<=3650:
            return _result("invalid_request")
        include=set(include)
        started=time.monotonic()
        # Explicit caller/test budgets remain hard limits. Only the default
        # extends when this process actually has to build a cold generation.
        if deadline_seconds is not None:
            if type(deadline_seconds) not in (int,float) or not math.isfinite(deadline_seconds) or deadline_seconds<0:
                return _result("invalid_request")
            limit=float(deadline_seconds)
        else:
            limit=MAX_COLD_QUERY_SECONDS if self._summary is None else MAX_QUERY_SECONDS
        final_deadline=started+limit
        deadline=final_deadline
        def check_budget():
            if time.monotonic()>deadline:raise TimeoutError("category deadline")
        con=None
        try:
            allowed,signature,roots_key=self._authorized(tracks_dict,roots,index_identity)
            if not allowed:return _result("no_authorized_tracks")
            check_budget()
            current=path_key(current_track_path) if current_track_path else None
            home=Path.home() if home is None else Path(home)
            con=connect(db)
            con.execute("PRAGMA temp_store=MEMORY")
            con.set_progress_handler(lambda:int(time.monotonic()>deadline),1000)
            ac=columns(con,"asset");hc=columns(con,"history_entry");sc=columns(con,"history_session")
            if not {"id","portable_id"}.issubset(ac):return _result("unsupported_asset_schema")
            supported=({"id","session_id","asset_id","portable_id","deck","played","start_time","end_time"}.issubset(hc)
                       and {"id","start_time","end_time"}.issubset(sc))
            active,verified_current=self._active_sessions(con,now,current_session_id) if supported else (set(),None)
            session_gen=self._session_generation(con,active) if supported else ()
            asset_gen=self._asset_generation(con,ac)
            disk=Path(db).stat()
            key=(str(Path(db)),disk.st_dev,disk.st_ino,str(home),signature,roots_key,index_identity,
                 asset_gen,tuple(sorted(active)),session_gen,supported)
            if self._key!=key or self._summary is None:
                if deadline_seconds is None:
                    limit=MAX_COLD_QUERY_SECONDS
                    final_deadline=started+limit
                # A small presentation reserve permits returning new-track
                # metadata and current session counts even if history expires.
                deadline=final_deadline-min(PRESENTATION_RESERVE_SECONDS,limit*.15)
                if self._metadata_key!=key or self._metadata is None:
                    metadata=self._build_metadata(con,db,allowed,home,now,ac,check_budget)
                    self._metadata=metadata;self._metadata_key=key;self.metadata_build_count+=1
                else:
                    metadata=self._metadata
                out["cache_hit"]=False
                try:
                    summary=self._build_history(con,metadata,now,hc,sc,active,check_budget)
                except (TimeoutError,sqlite3.OperationalError) as exc:
                    if not isinstance(exc,TimeoutError) and time.monotonic()<=deadline:
                        raise
                    # Only complete asset dates survive; no partial history
                    # is presented as known or cached as a completed summary.
                    summary=self._empty_history(metadata,"deadline")
                else:
                    self._summary=summary;self._key=key;self.build_count+=1
                deadline=final_deadline
            else:
                summary=self._summary;out["cache_hit"]=True
            out["state"]=summary["state"]
            by_path=summary["by_path"]
            resolver=summary["resolver"]
            if reference_portable_id is not None and resolver(reference_portable_id)!=current:
                current=None
            try:
                active_plays=self._current_played(con,summary,active,now,check_budget)
            except (TimeoutError,sqlite3.OperationalError) as exc:
                if not isinstance(exc,TimeoutError) and time.monotonic()<=deadline:raise
                # A complete history without today's repeat verification is
                # not safe to report as ready under avoid_repeats.
                return _result("deadline")
            current_plays=active_plays.get(verified_current,{})
            uncertain_recent={p for plays in active_plays.values() for p in plays}
            out["current_session_verified"]=verified_current is not None
            out["current_session_played"]=set(current_plays)
            # Native status-only prewarming needs neither per-track output nor
            # counts of unknown fields; the summary itself is complete.
            if not include:return out
            if "habits" in include and current in summary["links"]:
                for path,timestamps in summary["links"][current].items():
                    n=len(timestamps)-bisect_left(timestamps,habit_cutoff)
                    if n>0 and (not avoid_repeats or path not in current_plays):
                        out["habits"][path]=dict(count=n,last_transition_at=timestamps[-1])
            last_play=summary["last_play"];history_count=summary["history_count"]
            for i,(path,meta) in enumerate(by_path.items()):
                if i%256==0:check_budget()
                count=meta["play_count"];added=meta["added_at"];last=last_play.get(path)
                if added is None:out["unknowns"]["added_date"]+=1
                if count is None:out["unknowns"]["play_count"]+=1
                elif count==0:out["unknowns"]["count_zero"]+=1
                if summary["state"]=="ready":
                    if count==0 and last is not None:out["unknowns"]["conflicting_count"]+=1
                    if count is None or last is None:out["unknowns"]["last_play"]+=1
                if path==current:continue
                if "new" in include and added is not None and added>=cutoff and (not avoid_repeats or path not in current_plays):
                    out["new"][path]=dict(added_at=added,source="serato_added")
                # Current-session playback changes last-play recency even when
                # repeat filtering is disabled; such a track is not dormant.
                if "dormant" in include and path not in uncertain_recent and count is not None and count>0 and last is not None and last<=dormant_cutoff:
                    out["dormant"][path]=dict(play_count=count,last_played_at=last,
                        qualified_history_count=history_count[path],days_since_played=int((now-last)/DAY))
            if "new" in include and isinstance(file_births,dict):
                for path,value in file_births.items():
                    birth=_epoch(value,now)
                    if (path in by_path and path!=current and birth is not None and birth>=cutoff
                        and path not in out["new"] and (not avoid_repeats or path not in current_plays)):
                        out["new"][path]=dict(added_at=birth,source="file_birthtime",birthtime=birth)
            if "new" in include and isinstance(birthtimes,dict):
                for path,meta in birthtimes.items():
                    if (path not in by_path or path==current or not isinstance(meta,dict)
                        or (avoid_repeats and path in current_plays)):continue
                    birth=_epoch(meta.get("birthtime"),now)
                    if birth is None or birth<cutoff or path in out["new"]:continue
                    if type(meta.get("mtime_ns")) is not int or type(meta.get("size")) is not int:continue
                    out["new"][path]=dict(added_at=birth,source="file_birthtime",birthtime=birth,
                        birthtime_mtime_ns=meta["mtime_ns"],birthtime_size=meta["size"])
            return out
        except TimeoutError:
            return _result("deadline")
        except sqlite3.OperationalError:
            return _result("deadline" if time.monotonic()>deadline else "database_unavailable")
        except ValueError as e:
            return _result(str(e) if str(e) in ("asset_limit","current_session_limit") else "database_unavailable")
        except (OSError,TypeError,sqlite3.Error):
            return _result("database_unavailable")
        finally:
            if con is not None:con.close()

    category_context=context


def category_context(db,current_track_path,tracks_dict,roots,
                     reference_portable_id=None,*,memory=None,**kwargs):
    """Compatibility wrapper; pass a resident CategoryMemory for warm queries."""
    return (memory if memory is not None else CategoryMemory()).context(
        db,current_track_path,tracks_dict,roots,reference_portable_id,**kwargs)
