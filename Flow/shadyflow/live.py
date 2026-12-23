"""Offline bridge for the native DJ NB page.

The caller supplies a confirmed live Deck identity from macOS accessibility or
screen observation. This module has no Serato transport/search/history access,
does not choose a reference from history and never writes Serato's library.
"""
from __future__ import annotations
import argparse
import hashlib
import json
import os
import sys
import unicodedata
from dataclasses import replace
from .core import Store, positive_bpm, recommend, unpack_embedding

MODES = {"combined":"智能综合", "smooth":"平稳", "up":"升能", "down":"降能"}

def normalize(value):
    return " ".join(unicodedata.normalize("NFKC", str(value or "")).strip().casefold().split())

def _available(t):
    return os.path.isfile(t.path)

def _valid_embedding(track):
    return bool(track.embedding_model and unpack_embedding(track.audio_embedding))

def response_for(store, title="", artist="", mode="combined", bpm=None, status_only=False):
    tracks = store.load()
    total = len(tracks)
    audio = sum(_valid_embedding(t) for t in tracks.values())
    base = {"ok":True, "count":total, "audio_count":audio, "reference":None, "matches":[]}
    if status_only:
        return {**base, "state":"ready" if total else "empty"}
    # Exact title and artist only. A missing performer, ambiguous duplicate, or
    # inaccessible audio cannot be treated as a confirmed library identity.
    nt, na = normalize(title), normalize(artist)
    if not nt or not na:
        return {**base, "state":"identity_unverified"}
    matching = [t for t in tracks.values() if normalize(t.title)==nt and normalize(t.artist)==na and _available(t)]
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
    try:
        st=os.stat(current.path)
        if current.mtime!=st.st_mtime_ns or current.size!=st.st_size:
            return {**base,"state":"stale_reference"}
    except OSError:
        return {**base,"state":"not_indexed"}
    candidates=[]
    for t in tracks.values():
        if t.path==current.path:
            continue
        # A different cut/version is not silently substituted for the current
        # song and may still be recommended explicitly as a candidate.
        try:
            st=os.stat(t.path)
            if t.mtime!=st.st_mtime_ns or t.size!=st.st_size:
                continue
        except OSError:
            continue
        candidates.append(t)
    matches=recommend(current,candidates,limit=16,mode=MODES.get(mode,"智能综合"),use_ai=True)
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
    args=p.parse_args(argv)
    try:
        result=response_for(Store(),args.title,args.artist,args.mode,args.bpm,args.status)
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
