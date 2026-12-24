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
import os
import sqlite3
import sys
import time
import unicodedata
from dataclasses import replace
from .core import Store, positive_bpm, decode_embedding, path_key
from .live_rank import rank_live, verified_live_matches
from .serato import columns, connect, default_db, first, q, resolve_path
from .library_import import Importer, safe_stat, inside, candidates as portable_candidates, volume_roots
from pathlib import Path

MODES = {"combined":"智能综合", "smooth":"平稳", "up":"升能", "down":"降能"}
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

def response_for(store, title="", artist="", mode="combined", bpm=None, status_only=False, use_history=True, history_db=None, allow_ellipsized_ocr=False, reference_portable_id=None):
    tracks = store.load()
    imp=Importer(store)
    paths=imp.active_paths()
    roots=imp.roots() if paths is not None else None
    if paths is not None:
        tracks={p:t for p,t in tracks.items() if p in paths and any(inside(Path(p),r) for r in roots)}
    def verified(t):
        try:return safe_stat(t.path,roots if roots is not None else [Path("/")])
        except (OSError,ValueError,TypeError):return None
    total = len(tracks)
    audio = sum(_valid_embedding(t) for t in tracks.values())
    base = {"ok":True, "count":total, "audio_count":audio, "reference":None, "matches":[]}
    if status_only:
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
    candidates=[t for t in tracks.values() if t.path!=current.path]
    history=history_counts(history_db if history_db is not None else default_db(),
                           (t.path for t in candidates)) if use_history else {}
    # Rank the full indexed library in memory. Verify real local fingerprints
    # for a bounded, diverse shortlist, trying alternatives when files are
    # missing. Metadata-only rows can never present a stale cached AI score.
    def verified_candidate(t):
        st=verified(t)
        return bool(st and (not t.mtime or (t.mtime==st.st_mtime_ns and t.size==st.st_size)))
    ranked=rank_live(current,candidates,mode=MODES.get(mode,"智能综合"),history_counts=history)
    matches=verified_live_matches(ranked,verified_candidate,limit=24)
    def brief(t):
        return {"id":hashlib.sha256(t.path.encode("utf-8")).hexdigest()[:24],
                "title":t.title, "artist":t.artist, "bpm":t.bpm if positive_bpm(t.bpm) else None,
                "key":t.key,"genre":t.genre}
    base["reference"]=brief(current)
    base["matches"]=[{**brief(m.track),"score":m.score,"reason":m.reason,
                      "audio_similarity":m.ai_similarity} for m in matches]
    return {**base,"state":"ready" if matches else "no_candidates"}

def main(argv=None):
    p=argparse.ArgumentParser(description="Read-only local library recommendation worker")
    p.add_argument("--status",action="store_true")
    p.add_argument("--title",default="")
    p.add_argument("--artist",default="")
    p.add_argument("--mode",choices=MODES,default="combined")
    p.add_argument("--bpm",type=float,default=None)
    p.add_argument("--no-history",action="store_true",help="Use musical content without optional history preference")
    p.add_argument("--allow-ellipsized-ocr",action="store_true",help="Allow unique explicitly truncated verified OCR identity")
    p.add_argument("--reference-portable-id",default=None,help="Exact local path from confirmed Serato deck asset")
    args=p.parse_args(argv)
    # The local worker is lower priority than the DJ's audio application.
    # No process priority change in imported helpers, tests or other tools.
    try: os.nice(5)
    except (AttributeError,OSError): pass
    try:
        result=response_for(Store(),args.title,args.artist,args.mode,args.bpm,args.status,use_history=not args.no_history,allow_ellipsized_ocr=args.allow_ellipsized_ocr,reference_portable_id=args.reference_portable_id)
    except Exception:
        # Only a generic error exits this process; paths or private track names
        # are never included in diagnostic output.
        result={"ok":False,"state":"cache_error","count":0,"audio_count":0,"reference":None,"matches":[]}
    payload=json.dumps(result,ensure_ascii=False,allow_nan=False) + "\n"
    if sys.stdout is None:
        # PyInstaller --windowed may leave sys.stdout unset even with a pipe.
        with os.fdopen(os.dup(1),"w",encoding="utf-8") as output:
            output.write(payload); output.flush()
    else:
        sys.stdout.write(payload); sys.stdout.flush()
    return 0 if result["ok"] else 1
