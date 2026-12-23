"""Best-effort, strictly read-only adapters for Serato libraries and play history."""
from __future__ import annotations
from pathlib import Path
import sqlite3, struct, stat
from urllib.parse import unquote,urlparse
from .core import EXTS,path_key

def default_db():
    return Path.home()/"Library/Application Support/Serato/Library/master.sqlite"

def connect(path):
    p=Path(path).expanduser().resolve(strict=True)
    con=sqlite3.connect(p.as_uri()+"?mode=ro",uri=True,timeout=.4)
    con.row_factory=sqlite3.Row
    con.execute("PRAGMA query_only=ON")
    return con

def q(name): return '"'+str(name).replace('"','""')+'"'
def columns(con,table):
    return {r[1].lower():r[1] for r in con.execute("PRAGMA table_info("+q(table)+")")}
def first(cols,*names):
    return next((cols[x] for x in names if x in cols),None)
def get(row,*aliases):
    ks={k.lower():k for k in row.keys()}
    return next((row[ks[a]] for a in aliases if a in ks and row[ks[a]] not in (None,"")),None)

def mounted_volumes():
    """Return accessible volume roots; macOS may expose the boot disk twice."""
    try:
        return sorted(Path("/Volumes").iterdir())
    except OSError:
        return []

def resolve_path(value,base=None):
    if not isinstance(value,str) or not value.strip(): return None
    s=value.strip()
    if s.startswith("file://"): s=unquote(urlparse(s).path)
    s=s.replace("\\","/")
    if Path(s).suffix.lower() not in EXTS: return None
    options=[Path(s).expanduser()]
    if not s.startswith("/"):
        options.insert(0,Path("/")/s)
        if base: options.append(Path(base)/s)
        # Serato removable drive paths may be relative to a volume root.
        options.extend(v/s for v in mounted_volumes())
    # /Volumes/Macintosh HD and / can both refer to the boot disk; /var
    # and /private/var are aliases too. Distinct path strings do not imply
    # distinct files. Prefer the first matching spelling for cache stability.
    matches={}
    for p in options:
        try:
            info=p.stat()
        except (OSError, ValueError):
            continue
        if stat.S_ISREG(info.st_mode):
            matches.setdefault((info.st_dev,info.st_ino),path_key(p))
    # Still refuse genuinely ambiguous copies on different disks.
    return next(iter(matches.values())) if len(matches)==1 else None

def sqlite_library(db):
    tracks={}; missing=0
    con=connect(db)
    try:
        cols=columns(con,"asset")
        if not cols: raise ValueError("未识别 asset 表，可能是不同版本的数据库")
        for row in con.execute("SELECT * FROM asset"):
            p=resolve_path(get(row,"path","file_path","location","portable_id","filename"))
            if not p:
                missing+=1; continue
            tracks[p]={"title":get(row,"title","name"),"artist":get(row,"artist"),"bpm":get(row,"bpm","tempo"),"key":get(row,"key","initial_key","musical_key"),"genre":get(row,"genre")}
        return tracks,missing
    finally: con.close()

def records(data):
    pos=0
    while pos+8<=len(data):
        tag=data[pos:pos+4]; size=struct.unpack(">I",data[pos+4:pos+8])[0]; pos+=8
        if size>len(data)-pos: break
        yield tag,data[pos:pos+size]; pos+=size

def legacy_library(folder):
    folder=Path(folder); files=list((folder/"Subcrates").glob("*.crate"))
    db=folder/"database V2"
    if db.is_file(): files.append(db)
    tracks={}; missing=0
    for f in files:
        for tag,body in records(f.read_bytes()):
            if tag!=b"otrk": continue
            attrs={t:d.decode("utf-16-be",errors="replace").rstrip("\x00") for t,d in records(body) if t in (b"ptrk",b"pfil",b"tsng",b"tart",b"tbpm",b"tkey",b"tgen")}
            val=attrs.get(b"ptrk") or attrs.get(b"pfil")
            p=resolve_path(val,folder.parent)
            if not p:
                if val: missing+=1
                continue
            tracks.setdefault(p,{}).update({name:attrs[tag] for tag,name in [(b"tsng","title"),(b"tart","artist"),(b"tbpm","bpm"),(b"tkey","key"),(b"tgen","genre")] if tag in attrs})
    return tracks,missing

def import_library(location):
    p=Path(location).expanduser()
    return sqlite_library(p) if p.is_file() else legacy_library(p)

class HistoryMonitor:
    """Poll latest history event, not deck transport or mixer state.
    Refuses unknown schemas and starts with a baseline to avoid replaying old history."""
    def __init__(self,db):
        self.db=Path(db); self.last=None; self.initialized=False
    def poll(self):
        con=connect(self.db)
        try:
            cols=columns(con,"history_entry")
            if not cols: raise ValueError("未找到 history_entry 表，无法监听")
            sort=first(cols,"id","entry_id","start_time","started_at","start_timestamp","start")
            played=first(cols,"played","is_played","counted_as_played","was_played")
            if not sort: raise ValueError("未知的历史记录结构")
            # Watch newest recorded entry only; ignore unplayed entries when a flag exists.
            filt=(" WHERE "+q(played)+"=1") if played else ""
            row=con.execute("SELECT * FROM history_entry"+filt+" ORDER BY "+q(sort)+" DESC LIMIT 1").fetchone()
            if row is None:
                self.initialized=True; return None
            p=get(row,"path","file_path","portable_id","location","track_path","asset_path")
            title=get(row,"title","track_title","name"); artist=get(row,"artist","track_artist")
            aid=get(row,"asset_id","track_id")
            if (not p or not title) and aid is not None:
                ac=columns(con,"asset"); idcol=first(ac,"id","asset_id")
                if idcol:
                    a=con.execute("SELECT * FROM asset WHERE "+q(idcol)+"=?",(aid,)).fetchone()
                    if a:
                        p=p or get(a,"path","file_path","portable_id","location")
                        title=title or get(a,"title","name")
                        artist=artist or get(a,"artist")
            if not p and not title: raise ValueError("历史记录缺少可识别的歌曲路径与标题")
            sig=(str(row[sort]),str(p),str(title),str(artist))
            changed=self.initialized and sig!=self.last
            self.last=sig; self.initialized=True
            return {"path":resolve_path(p),"title":title or "","artist":artist or ""} if changed else None
        finally: con.close()
