"""Offline bridge for the native DJ NB page.

The caller supplies a confirmed current loaded Deck identity from a current Serato session, accessibility or screen observation. This module has no Serato transport/search access; after
the reference is confirmed, a recent history snapshot can slightly personalize
musically compatible candidates. History never identifies the active deck.
Everything stays local and Serato's library is opened read-only.
"""
from __future__ import annotations
import argparse
import hashlib
import json
import math
import os
import re
import sqlite3
import sys
import time
import unicodedata
from dataclasses import replace
from .core import Store, positive_bpm, decode_embedding, path_key
from .live_rank import rank_live, verified_live_matches, recording_identity
from .genre import folder_tags
from .genre import style_payload
from .history_categories import category_context, birthtime_still_matches
from .played_history import read_played_session
from .serato import columns, connect, default_db, first, q, resolve_path
from .library_import import Importer, safe_stat, inside, candidates as portable_candidates, volume_roots
from pathlib import Path

MAX_RECOMMENDATIONS=72
CATEGORY_VERIFY_BUDGET=216
MODES = {"combined":"智能综合", "smooth":"平稳", "up":"升能", "down":"降能", "cross":"跨风格"}
# Read only a small recent sample and cap SQL work even for an unindexed or
# damaged library. Read failures never prevent the content-based ranking.
HISTORY_ROWS = 384
_HISTORY_SECONDS = 0.30
_PATH_ALIASES = ("path","file_path","portable_id","location","track_path","asset_path","filename")

def history_counts(db, candidate_paths):
    """Recent *explicitly played* counts keyed by exact resolved local paths.

    No title-only joins, no assumption that a history row means current
    playback, and no DB write. A missing flag/sort/path schema simply disables
    this optional signal. Repeated candidate paths are resolved once.
    """
    candidates=set(candidate_paths)
    if not candidates:
        return {}
    con=None
    deadline=time.monotonic()+_HISTORY_SECONDS
    try:
        con=connect(db)
        # A query with an expensive sort or non-indexed ID lookup can otherwise
        # block while the DJ is playing. A busy DB is also optional.
        con.set_progress_handler(lambda: int(time.monotonic()>deadline), 1000)
        cols=columns(con,"history_entry")
        played=first(cols,"played","is_played","counted_as_played","was_played")
        sort=first(cols,"id","entry_id","start_time","started_at","start_timestamp","start")
        path_col=first(cols,*_PATH_ALIASES)
        asset_col=first(cols,"asset_id","track_id")
        if not played or not sort or not (path_col or asset_col):
            return {}
        path_expr="substr("+q(path_col)+",1,4097)" if path_col else "NULL"
        asset_expr=q(asset_col) if asset_col else "NULL"
        # On the observed Serato 4 schema "played" can already be set
        # while a deck is only loaded. Never count an open current-session row
        # or an immediate load/eject as past listening preference.
        ended=first(cols,"end_time","ended_at")
        started=first(cols,"start_time","started_at")
        predicate=q(played)+"=1"
        if ended:
            predicate+=" AND "+q(ended)+">0"
            if started: predicate+=" AND "+q(ended)+"-"+q(started)+">=30"
        rows=con.execute("SELECT "+path_expr+","+asset_expr+
            " FROM history_entry WHERE "+predicate+" ORDER BY "+q(sort)+
            " DESC LIMIT ?",(HISTORY_ROWS,)).fetchall()
        # Resolve missing direct paths by a single bounded ID query, not an
        # unbounded asset scan or one query per history row.
        ids=set(row[1] for row in rows if not row[0] and
            (type(row[1]) is int or isinstance(row[1],str) and len(row[1])<=128))
        by_id={}
        if ids:
            ac=columns(con,"asset")
            aid=first(ac,"id","asset_id")
            apath=first(ac,*_PATH_ALIASES)
            if aid and apath:
                placeholders=",".join("?" for _ in ids)
                lookup=con.execute("SELECT "+q(aid)+",substr("+q(apath)+",1,4097) FROM asset WHERE "+
                    q(aid)+" IN ("+placeholders+") LIMIT ?",(*ids,HISTORY_ROWS+1)).fetchall()
                # Refuse ambiguous IDs rather than picking arbitrary paths.
                if len(lookup)<=HISTORY_ROWS:
                    for row in lookup:
                        by_id[row[0]]=None if row[0] in by_id else row[1]
        result={}
        cache={}
        for row in rows:
            if time.monotonic()>deadline:
                break
            raw=row[0] or by_id.get(row[1])
            if not isinstance(raw,str) or not 0<len(raw)<=4096:
                continue
            if raw not in cache:
                cache[raw]=resolve_path(raw)
            path=cache[raw]
            if path in candidates:
                result[path]=min(3,result.get(path,0)+1)
        return result
    except (OSError, ValueError, TypeError, sqlite3.Error):
        return {}
    finally:
        if con is not None:
            con.close()


def normalize(value):
    return " ".join(unicodedata.normalize("NFKC", str(value or "")).strip().casefold().split())

def _visible_prefix(value):
    """Recognize only an explicit terminal ellipsis on the observed text."""
    if not isinstance(value,str):
        return None
    value=value.rstrip()
    if value.endswith("…"):
        return normalize(value[:-1])
    if value.endswith("..."):
        return normalize(value[:-3])
    return None

def _available(t):
    return os.path.isfile(t.path)

def _valid_embedding(track):
    return bool(track.mtime and track.embedding_model and decode_embedding(track.audio_embedding))

def response_for(store, title="", artist="", mode="combined", bpm=None, status_only=False, use_history=True, history_db=None, allow_ellipsized_ocr=False, reference_portable_id=None, snapshot_provider=None, current_session_id=None, include_played=False, prepare_categories=False, browse_categories=False, crate="", recent_recommendation_ids=()):
    imp=Importer(store)
    if snapshot_provider is not None:
        snap=snapshot_provider.load()
        tracks,roots,audio=snap.tracks,snap.roots,snap.audio_count
    else:
        tracks = store.load()
        paths=imp.active_paths()
        roots=imp.roots() if paths is not None else None
        if paths is not None:
            tracks={p:t for p,t in tracks.items() if p in paths and any(inside(Path(p),r) for r in roots)}
        audio = sum(_valid_embedding(t) for t in tracks.values())
    # Cache only during this request; never reuse physical availability across
    # queries. All four result tabs share the same bounded candidate checks.
    checked_paths={}
    def verified(t):
        if t.path not in checked_paths:
            try:checked_paths[t.path]=safe_stat(t.path,roots if roots is not None else [Path("/")])
            except (OSError,ValueError,TypeError):checked_paths[t.path]=None
        return checked_paths[t.path]
    total = len(tracks)
    base = {"ok":True, "count":total, "audio_count":audio, "reference":None, "matches":[],
            "habits":[],"new_tracks":[],"dormant":[],"session_played_count":None,"history_state":"not_requested"}
    # Display-only recorded events are independent of AI matching and
    # folder permission. Audio references still require positive safe_stat.
    source_db=history_db if history_db is not None else default_db()
    recorded=read_played_session(source_db,current_session_id)
    base.update(recorded.payload(tracks,roots,verified,reference_portable_id=reference_portable_id))
    if status_only:
        if prepare_categories and snapshot_provider is not None:
            warm=getattr(snapshot_provider,"prepare_metadata",None)
            if warm is not None:warm()
        # Optional browse requires real authorized tracks. It is independent
        # of the active Deck, so never label these results as AI matches.
        if (browse_categories or prepare_categories and snapshot_provider is not None) and roots is not None and total:
            context=category_context(history_db if history_db is not None else default_db(),
                None,tracks,roots,current_session_id=current_session_id,
                include=("new","dormant") if browse_categories else (),
                file_births=imp.recent_file_births() if browse_categories else {},
                avoid_repeats=not include_played,memory=getattr(snapshot_provider,"category_memory",None),
                index_identity=getattr(snapshot_provider,"signature",None))
            base["history_state"]=context.get("state","not_requested")
            if context.get("current_session_verified") is True:
                base["session_played_count"]=len(context.get("current_session_played",set()))
            if browse_categories:
                for kind,field in (("new","new_tracks"),("dormant","dormant")):
                    if kind=="new":
                        items=sorted(context.get(kind,{}).items(),key=lambda kv:(-kv[1]["added_at"],kv[0]))
                    else:
                        items=sorted(context.get(kind,{}).items(),key=lambda kv:(
                            -(60*min(365,kv[1]["days_since_played"])/365+
                              25*math.log1p(min(kv[1]["play_count"],100))/math.log1p(100)),kv[0]))
                    for path,meta in items[:CATEGORY_VERIFY_BUDGET]:
                        if len(base[field])>=MAX_RECOMMENDATIONS:break
                        t=tracks.get(path)
                        if t is None:continue
                        st=verified(t)
                        if not st or (t.mtime and (t.mtime!=st.st_mtime_ns or t.size!=st.st_size)):continue
                        row={"id":hashlib.sha256(t.path.encode("utf-8")).hexdigest()[:24],
                             "title":t.title,"artist":t.artist,"bpm":t.bpm if positive_bpm(t.bpm) else None,
                             "key":t.key,**style_payload(t),"artwork_file":t.path if roots else None,"score":0,"audio_similarity":None}
                        if kind=="new":
                            if meta["source"]=="file_birthtime" and not birthtime_still_matches(meta,st):continue
                            row.update(added_at=meta["added_at"],added_source=meta["source"],
                                reason=("近15天加入Serato" if meta["source"]=="serato_added" else "近15天文件创建")+" · 曲库浏览（未匹配当前唱盘）")
                        else:
                            row.update(play_count=meta["play_count"],last_played_at=meta["last_played_at"],
                                reason=f"距上次记录 {meta['days_since_played']} 天 · Serato 播放计数 {meta['play_count']} · 曲库浏览")
                        base[field].append(row)
        return {**base, "state":"ready" if total else "empty"}
    # Exact title and artist only by default. Explicitly verified OCR may
    # supply a *visible* terminal ellipsis for one field, never fuzzy matches.
    # Require the other field to be exact, a substantial prefix, and a unique
    # indexed identity (including offline duplicates). History is not consulted.
    nt, na = normalize(title), normalize(artist)
    if not nt or (not na and reference_portable_id is None):
        return {**base, "state":"identity_unverified"}
    title_prefix,artist_prefix=(_visible_prefix(title),_visible_prefix(artist)) if allow_ellipsized_ocr else (None,None)
    if reference_portable_id is not None:
        # Only exact anchored local/volume path; no basename guessing or
        # fallback to another title match on a conflicting deck identity.
        opts=portable_candidates(reference_portable_id,default_db(),volume_roots(),Path.home())
        if len(opts)!=1:return {**base,"state":"not_indexed"}
        track=tracks.get(path_key(opts[0]))
        if not track or normalize(track.title)!=nt or (na and normalize(track.artist)!=na):
            return {**base,"state":"identity_unverified"}
        matching=[track]
    elif title_prefix is not None or artist_prefix is not None:
        if title_prefix is not None and artist_prefix is not None:
            return {**base, "state":"identity_unverified"}
        clipped=title_prefix if title_prefix is not None else artist_prefix
        if sum(c.isalnum() for c in clipped)<8:
            return {**base, "state":"identity_unverified"}
        matching=[]
        for t in tracks.values():
            candidate_title,candidate_artist=normalize(t.title),normalize(t.artist)
            if title_prefix is not None:
                match=candidate_artist==na and candidate_title.startswith(clipped)
            else:
                match=candidate_title==nt and candidate_artist.startswith(clipped)
            if match:
                matching.append(t)
        if len(matching)>1:
            return {**base, "state":"ambiguous"}
        if not matching:
            return {**base, "state":"not_indexed"}
        # A marked truncation must represent a longer field; an exact
        # visible string without the marker is not enough evidence.
        full=normalize(matching[0].title if title_prefix is not None else matching[0].artist)
        if len(full)<=len(clipped):
            return {**base, "state":"identity_unverified"}
    else:
        matching = [t for t in tracks.values() if normalize(t.title)==nt and normalize(t.artist)==na ]
        if not matching:
            return {**base, "state":"not_indexed"}
        if len(matching)!=1:
            return {**base, "state":"ambiguous"}
    original=matching[0]
    current=replace(original)
    if positive_bpm(bpm):
        current.bpm=positive_bpm(bpm)
        current.bpm_source="live"
    # Cached vectors valid for exact model identity only. No inference during
    # performance: AST extraction is explicitly prepared before the show.
    st=verified(current)
    if not st: return {**base,"state":"not_indexed"}
    if current.mtime and (current.mtime!=st.st_mtime_ns or current.size!=st.st_size):
        return {**base,"state":"stale_reference"}
    # Metadata-only rows have no verified fingerprint or embedding; their
    # Serato BPM/key/genre remain usable immediately.
    if not current.mtime:
        current.audio_embedding=current.embedding_model=""
    # Exact reference confirmation also excludes prior instances of that
    # exact track when selecting the most recent previous event.
    base.update(recorded.payload(tracks,roots,verified,current_path=current.path,
                                 reference_portable_id=reference_portable_id))
    context={}
    if use_history and roots is not None:
        context=category_context(source_db,current.path,tracks,roots,
            reference_portable_id=reference_portable_id,current_session_id=current_session_id,
            file_births=imp.recent_file_births(),avoid_repeats=not include_played,
            memory=getattr(snapshot_provider,"category_memory",None),
            index_identity=getattr(snapshot_provider,"signature",None))
    played=set(context.get("current_session_played",set()))
    # The fast initial pass skips the all-history join but still excludes
    # positively recorded, qualified current-session plays (when available).
    if not use_history and recorded.state=="ready":
        played.update(e.path for e in recorded.events if e.path and e.ended_at-e.started_at>=30)
    base["history_state"]=context.get("state","not_requested")
    if context.get("current_session_verified") is True:
        base["session_played_count"]=len(played)
    excluded=played if not include_played else set()
    # Fast and eventual passes agree on exact qualified played paths even
    # while the full historical-category cache is still warming.
    if not include_played and recorded.state=="ready":
        excluded.update(e.path for e in recorded.events if e.path in tracks and e.ended_at-e.started_at>=30)
    blocked_tracks=[tracks[p] for p in excluded if p in tracks]
    blocked_by_title={}
    for t in blocked_tracks:
        name,artists=recording_identity(t)
        if name:blocked_by_title.setdefault(name,set()).update(artists or {""})
    def repeated(track):
        name,artists=recording_identity(track)
        return bool(blocked_by_title.get(name,set()).intersection(artists or {""}))
    candidates=[t for t in tracks.values() if t.path!=current.path and t.path not in excluded]
    # Recent style evidence comes ONLY from the verified session and exact
    # qualified closed play metadata. This remains cheap in the fast pass.
    recent=recorded.recent_tracks(tracks,current.path)
    base["set_context_count"]=len(recent)
    base["crate_style_hint"]=next(iter(folder_tags(crate[:128])),None) if isinstance(crate,str) else None
    # Directional historical habits are a small bonus; use general history
    # only as a fallback for unsupported/older databases.
    habits=context.get("habits",{})
    if use_history:
        history={p:min(3,meta["count"]) for p,meta in habits.items()}
        # A cold-history deadline must not trigger a second SQL scan in
        # the same request. Content ranking continues without historical bias.
        if not history and context.get("state") not in ("ready","deadline"):
            history=history_counts(source_db,(t.path for t in candidates))
    else:history={}
    def verified_candidate(t):
        st=verified(t)
        return bool(st and (not t.mtime or (t.mtime==st.st_mtime_ns and t.size==st.st_size)))
    ranked=rank_live(current,candidates,mode=MODES.get(mode,"智能综合"),history_counts=history,expanded=True,
                     transition_counts={p:meta["count"] for p,meta in habits.items()} if use_history else None,
                     recent=recent,crate=crate,avoid_recordings=blocked_tracks)
    # IDs are local opaque path digests sent by the same app. Resolve only
    # IDs in the authorized index and group explicit alternate editions.
    recent_ids={value for value in tuple(recent_recommendation_ids)[:144]
                if isinstance(value,str) and re.fullmatch(r"[0-9a-f]{24}",value)}
    recent_tracks=[t for t in tracks.values()
                   if hashlib.sha256(t.path.encode("utf-8")).hexdigest()[:24] in recent_ids] if recent_ids else []
    matches=verified_live_matches(ranked,verified_candidate,limit=MAX_RECOMMENDATIONS,
                                  expanded=True,recent_recommendations=recent_tracks)
    by_match={m.track.path:m for m,identity in ranked}
    def brief(t):
        return {"id":hashlib.sha256(t.path.encode("utf-8")).hexdigest()[:24],
                "title":t.title, "artist":t.artist, "bpm":t.bpm if positive_bpm(t.bpm) else None,
                "key":t.key,**style_payload(t),"artwork_file":t.path if roots else None}
    def fit_score(path):
        m=by_match.get(path)
        return m.score if m else 0
    def row_for(path,meta,kind):
        t=tracks.get(path); m=by_match.get(path)
        if t is None:return None
        reason=m.reason if m else "不在当前 AI 匹配范围，接歌前试听 / Outside current musical fit; audition"
        row={**brief(t),"score":m.score if m else 0,"audio_similarity":m.ai_similarity if m else None}
        if kind=="habits":
            count=meta["count"]; stamp=meta["last_transition_at"]
            row.update(history_count=count,last_transition_at=stamp,
                       reason=f"历史相邻接歌 {count} 次 · "+reason)
        elif kind=="new":
            source=meta["source"]; stamp=meta["added_at"]
            row.update(added_at=stamp,added_source=source,
                       reason=("近15天加入Serato" if source=="serato_added" else "近15天文件创建")+" · "+reason)
        else:
            count=meta["play_count"]; stamp=meta["last_played_at"]
            row.update(play_count=count,last_played_at=stamp,
                       reason=f"距上次记录 {meta['days_since_played']} 天 · Serato 播放计数 {count} · "+reason)
        return row
    def collect(kind,items):
        out=[];attempts=0
        for path,meta in items:
            if path in excluded or path==current.path or path not in tracks or repeated(tracks[path]):continue
            if len(out)>=MAX_RECOMMENDATIONS or attempts>=CATEGORY_VERIFY_BUDGET:break
            attempts+=1
            track=tracks[path]
            if not verified_candidate(track):continue
            if kind=="new" and meta["source"]=="file_birthtime" and not birthtime_still_matches(meta,verified(track)):
                continue
            row=row_for(path,meta,kind)
            if row is not None:out.append(row)
        return out
    def dormant_priority(item):
        path,meta=item
        # Favor tracks that were actually played, but cap outlier counts and
        # make elapsed time the primary signal. Music fit only assists.
        return (60*min(365,meta["days_since_played"])/365+
                25*math.log1p(min(meta["play_count"],100))/math.log1p(100)+
                15*fit_score(path)/100)
    base["reference"]=brief(current)
    base["matches"]=[{**brief(m.track),"score":m.score,"reason":m.reason,
                      "audio_similarity":m.ai_similarity,
                      **({"history_count":habits[m.track.path]["count"],"last_transition_at":habits[m.track.path]["last_transition_at"]} if m.track.path in habits else {})} for m in matches]
    base["habits"]=collect("habits",sorted(habits.items(),key=lambda kv:(-kv[1]["count"],-kv[1]["last_transition_at"],-fit_score(kv[0]),kv[0])))
    base["new_tracks"]=collect("new",sorted(context.get("new",{}).items(),key=lambda kv:(-kv[1]["added_at"],-fit_score(kv[0]),kv[0])))
    base["dormant"]=collect("dormant",sorted(context.get("dormant",{}).items(),key=lambda kv:(-dormant_priority(kv),kv[0])))
    return {**base,"state":"ready" if matches else "no_candidates"}

def parse_args(argv=None):
    p=argparse.ArgumentParser(description="Read-only local library recommendation worker")
    p.add_argument("--status",action="store_true")
    p.add_argument("--title",default="")
    p.add_argument("--artist",default="")
    p.add_argument("--mode",choices=MODES,default="combined")
    p.add_argument("--bpm",type=float,default=None)
    p.add_argument("--crate",default="",help="Verified selected crate name, only exact scene labels contribute")
    p.add_argument("--no-history",action="store_true",help="Use musical content without optional history preference")
    p.add_argument("--allow-ellipsized-ocr",action="store_true",help="Allow unique explicitly truncated verified OCR identity")
    p.add_argument("--reference-portable-id",default=None,help="Exact local path from confirmed Serato deck asset")
    p.add_argument("--current-session-id",type=int,default=None,help="Exact verified open Serato session ID")
    p.add_argument("--include-played",action="store_true",help="Include prior recorded tracks in this session")
    p.add_argument("--prepare-categories",action="store_true",help="Warm metadata summary only; requires status mode")
    p.add_argument("--browse-categories",action="store_true",help="Browse new and dormant without a reference track")
    p.add_argument("--recent-recommendations",default="",help="Up to 144 opaque local recommendation IDs from previous references")
    return p.parse_args(argv)

def main(argv=None):
    args=parse_args(argv)
    # The local worker is lower priority than the DJ's audio application.
    # No process priority change in imported helpers, tests or other tools.
    try: os.nice(5)
    except (AttributeError,OSError): pass
    result=run(args)
    payload=json.dumps(result,ensure_ascii=False,allow_nan=False) + "\n"
    if sys.stdout is None:
        # PyInstaller --windowed may leave sys.stdout unset even with a pipe.
        with os.fdopen(os.dup(1),"w",encoding="utf-8") as output:
            output.write(payload); output.flush()
    else:
        sys.stdout.write(payload); sys.stdout.flush()
    return 0 if result["ok"] else 1


def run(args,store=None,snapshot_provider=None):
    try:
        result=response_for(store or Store(),args.title,args.artist,args.mode,args.bpm,args.status,use_history=not args.no_history,allow_ellipsized_ocr=args.allow_ellipsized_ocr,reference_portable_id=args.reference_portable_id,snapshot_provider=snapshot_provider,
                            current_session_id=args.current_session_id,include_played=args.include_played,prepare_categories=args.prepare_categories,browse_categories=args.browse_categories,crate=args.crate,
                            recent_recommendation_ids=args.recent_recommendations.split(",")[:144])
    except Exception:
        # Only a generic error exits this process; paths or private track names
        # are never included in diagnostic output.
        result={"ok":False,"state":"cache_error","count":0,"audio_count":0,"reference":None,"matches":[]}
    return result
