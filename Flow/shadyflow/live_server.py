"""Demand-only local recommendation subprocess. No network or media decoding."""
from __future__ import annotations
import json, os, select, stat, sys, time
from dataclasses import dataclass
from pathlib import Path
from .core import Store
from .library_import import Importer, inside
from .history_categories import CategoryMemory

MAX_CACHE_BYTES=192*1024*1024
MAX_TRACKS=120_000
MAX_REQUEST=24*1024
IDLE_SECONDS=300

@dataclass
class Snapshot:
    tracks: dict
    roots: list | None
    audio_count: int

class SnapshotProvider:
    """One authorized library generation, retained only while all index files
    retain the same inode, size, mtime and ctime. Never cache music-file stats.
    """
    def __init__(self,store=None):
        self.store=store or Store()
        self.importer=Importer(self.store)
        self.files=(self.store.file,self.importer.config,self.importer.snapshot)
        self.signature=None
        self.snapshot=None
        self.category_memory=CategoryMemory()
        self._metadata_warm_iterator=None
        self._metadata_warm_count=0

    def fingerprint(self):
        result=[]
        for p in self.files:
            try: st=p.lstat()
            except FileNotFoundError:
                result.append(None);continue
            if not stat.S_ISREG(st.st_mode) or st.st_size>MAX_CACHE_BYTES:
                raise ValueError("Index too large or not a regular file")
            result.append((st.st_dev,st.st_ino,st.st_size,st.st_mtime_ns,st.st_ctime_ns))
        return tuple(result)

    def clear(self):
        self.signature=self.snapshot=None
        self.category_memory=CategoryMemory()
        self._metadata_warm_iterator=None
        self._metadata_warm_count=0

    def load(self):
        from .live import _valid_embedding
        before=self.fingerprint()
        if self.snapshot is not None and before==self.signature:
            return self.snapshot
        self.clear()
        tracks=self.store.load()
        if len(tracks)>MAX_TRACKS: raise ValueError("Index too large for resident worker")
        paths=self.importer.active_paths()
        roots=self.importer.roots() if paths is not None else None
        if paths is not None:
            tracks={p:t for p,t in tracks.items() if p in paths and any(inside(Path(p),r) for r in roots)}
        snap=Snapshot(tracks,roots,sum(_valid_embedding(t) for t in tracks.values()))
        if self.fingerprint()!=before: raise ValueError("Index changed while loading")
        self.signature=before
        self.snapshot=snap
        # Only exact in-memory metadata is warmed; no decoding, scans of
        # media files, or background activity. Limit total cache occupancy.
        if len(tracks)<=32768:
            self._metadata_warm_iterator=iter(tracks.values())
        return snap

    def prepare_metadata(self,budget=.8):
        """Bounded prewarm on an explicit status/preparation request only."""
        from .live_rank import recording_identity
        from .genre import style_evidence,edition_evidence
        if self._metadata_warm_iterator is None:return
        deadline=time.monotonic()+budget
        for i,t in enumerate(self._metadata_warm_iterator):
            recording_identity(t);style_evidence(t);edition_evidence(str(t.title or ""))
            self._metadata_warm_count+=1
            if i%128==0 and time.monotonic()>deadline:return
        self._metadata_warm_iterator=None

    def stable(self):
        return self.signature is not None and self.fingerprint()==self.signature

def error(state="cache_error"):
    return {"ok":False,"state":state,"count":0,"audio_count":0,"reference":None,"matches":[]}

def handle_request(provider,payload):
    """Validate a bounded argv list and use the same parser/ranker as one-shot."""
    from .live import parse_args, run
    rid=None
    try:
        data=json.loads(payload)
        rid=data.get("id")
        if type(rid) is not int or not 0<=rid<2**53: raise ValueError("id")
        argv=data["args"]
        if not isinstance(argv,list) or len(argv)>40 or any(not isinstance(a,str) or len(a)>8192 or "\x00" in a for a in argv):
            raise ValueError("args")
        if any(a in ("-h","--help") for a in argv):raise ValueError("help")
        # argparse raises SystemExit on invalid request; no traceback/private
        # input is echoed to stdout. stderr is discarded by the native caller.
        args=parse_args(argv)
        result=run(args,store=provider.store,snapshot_provider=provider)
        if result.get("ok") and not provider.stable():
            provider.clear()
            result=error("cache_changed")
        elif not result.get("ok"):
            provider.clear()
    except (Exception,SystemExit):
        provider.clear()
        result=error()
    return {"id":rid,"result":result}

def main():
    try: os.nice(5)
    except (AttributeError,OSError): pass
    provider=SnapshotProvider()
    buffer=bytearray()
    # Nothing runs while waiting for a request; stdin EOF means app closed.
    # A quiet process exits after 300s even if a caller forgot to close it.
    while True:
        ready,_,_=select.select([0],[],[],IDLE_SECONDS)
        if not ready:return 0
        data=os.read(0,4096)
        if not data:return 0
        buffer.extend(data)
        if len(buffer)>MAX_REQUEST:return 1
        while b"\n" in buffer:
            line,_,rest=buffer.partition(b"\n")
            buffer=bytearray(rest)
            reply=handle_request(provider,line)
            try:
                out=(json.dumps(reply,ensure_ascii=False,allow_nan=False)+"\n").encode("utf-8")
                # PyInstaller windowed stdio may be None despite valid pipes.
                with os.fdopen(os.dup(1),"wb") as f:f.write(out);f.flush()
            except (OSError,ValueError):return 1
