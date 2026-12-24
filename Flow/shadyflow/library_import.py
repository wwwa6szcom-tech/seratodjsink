"""Read-only library discovery and resumable local index for the native UI."""
from __future__ import annotations
import argparse, fcntl, json, os, sqlite3, stat, sys, tempfile
from pathlib import Path
from dataclasses import replace
from urllib.parse import urlparse, unquote
from .core import Store, Track, EXTS, UNKNOWN, camelot, positive_bpm, classify_many, path_key, unpack_embedding, same_audio_model
from .serato import connect, columns, first, q, records

MAX_ROWS=500_000
MAX_FILE_BYTES=256*1024*1024
FIELDS={"title":("title","name"),"artist":("artist","album_artist"),"bpm":("bpm","tempo"),"key":("key","initial_key","musical_key"),"genre":("genre",)}
EXCLUDED={"_Serato_","_Serato_Backup","node_modules",".Trash"}

def inside(path,root):
    return path==root or root in path.parents

def canonical(path):
    p=Path(path)
    if not p.is_absolute() or ".." in p.parts:
        raise ValueError("需要绝对路径")
    return p

def safe_stat(path, roots):
    """Never follow a symlink outside an authorized root."""
    p=canonical(path)
    for root in roots:
        if not inside(p,root): continue
        try:
            if root.resolve(strict=True)!=root: continue
            if p.resolve(strict=True)!=p: continue
            st=p.stat()
            if stat.S_ISREG(st.st_mode): return st
        except (OSError,RuntimeError,ValueError): pass
    return None

def volume_roots():
    try:
        return [p for p in Path("/Volumes").iterdir() if p.is_dir() and not p.is_symlink()]
    except OSError: return []

def sources(home=None, volumes=None):
    home=Path(home or Path.home())
    volumes=volume_roots() if volumes is None else volumes
    folders=[home/"Music"/"_Serato_",home/"Library/Application Support/Serato/Library",*(v/"_Serato_" for v in volumes)]
    dbs=[home/"Library/Application Support/Serato/Library/master.sqlite"]
    for folder in folders:
        if folder.name=="Library":
            dbs.extend(folder.glob("master.sqlite"))
        else:
            dbs.extend([folder/"master.sqlite",folder/"database V2"])
            dbs.extend((folder/"Subcrates").glob("*.crate"))
    result=[]
    for p in dict.fromkeys(dbs):
        try:
            if p.resolve(strict=True)==p and p.is_file(): result.append(p)
        except (OSError,RuntimeError): pass
    return result

def db_rows(p):
    con=connect(p)
    try:
        c=columns(con,"asset")
        paths=[c[x] for x in ("path","file_path","location","portable_id","filename") if x in c]
        if not paths: raise ValueError("未知 Serato asset 路径字段")
        fields=[first(c,*aliases) for aliases in FIELDS.values()]
        expr=[("substr("+q(x)+",1,4097)") if x else "NULL" for x in paths+fields]
        for i,row in enumerate(con.execute("SELECT "+",".join(expr)+" FROM asset LIMIT ?",(MAX_ROWS+1,))):
            if i>=MAX_ROWS: raise ValueError("Serato 曲库超过扫描上限")
            yield list(row[:len(paths)]),dict(zip(FIELDS,row[len(paths):]))
    finally: con.close()

def legacy_rows(p):
    if p.stat().st_size>MAX_FILE_BYTES: raise ValueError("Serato 数据文件超过扫描上限")
    tags={b"tsng":"title",b"tart":"artist",b"tbpm":"bpm",b"tkey":"key",b"tgen":"genre"}
    for tag,body in records(p.read_bytes()):
        if tag!=b"otrk": continue
        attrs={t:d.decode("utf-16-be",errors="replace").rstrip("\x00") for t,d in records(body) if t in (b"ptrk",b"pfil",*tags)}
        yield [attrs.get(b"ptrk"),attrs.get(b"pfil")],{name:attrs[t] for t,name in tags.items() if t in attrs}

def candidates(raw,source,volumes):
    if not isinstance(raw,str) or not 0<len(raw)<=4096 or "\x00" in raw: return []
    if raw.startswith("file:"):
        parsed=urlparse(raw)
        if parsed.netloc not in ("","localhost"): return []
        raw=unquote(parsed.path)
    raw=raw.replace("\\","/")
    p=Path(raw)
    if ".." in p.parts or p.suffix.lower() not in EXTS: return []
    if p.is_absolute(): return [p]
    if ":" in raw.split("/")[0]: return []
    local=next((parent.parent for parent in source.parents if parent.name=="_Serato_"),None)
    # Legacy external crates identify their own volume; do not substitute a
    # same-named cut from another volume if that source is gone.
    if local and local in volumes: return [local/p]
    return list(dict.fromkeys([Path("/")/p,*([local/p] if local else []),*(v/p for v in volumes)]))

def discover_rows(roots=None,home=None,volumes=None):
    volumes=volume_roots() if volumes is None else volumes
    results={}; absent=set(); errors=0; count=0; paths_seen=set()
    srcs=sources(home,volumes)
    for source in srcs:
        try:
            iterator=db_rows(source) if source.suffix==".sqlite" else legacy_rows(source)
            for raw,hints in iterator:
                count+=1
                if count>MAX_ROWS: raise ValueError("曲目超过扫描上限")
                opts=list(dict.fromkeys(p for x in raw for p in candidates(x,source,volumes)))
                if not opts: continue
                paths_seen.add(str(opts[0]))
                permitted=opts if roots is None else [p for p in opts if any(inside(p,r) for r in roots)]
                matches={}
                for p in permitted:
                    try:
                        st=safe_stat(p,roots if roots is not None else [Path("/")])
                        if st: matches.setdefault((st.st_dev,st.st_ino),(p,st))
                    except (ValueError,OSError): pass
                if len(matches)==1:
                    p,st=next(iter(matches.values()))
                    key=path_key(p)
                    item=results.setdefault(key,(st,{}))[1]
                    item.update({k:v for k,v in hints.items() if v not in ("",None) and not item.get(k)})
                elif permitted:
                    absent.add(str(permitted[0]))
        except (OSError,sqlite3.Error,ValueError): errors+=1
    return results, len(absent), errors, len(paths_seen),len(srcs)

def folder_rows(roots,known=()):
    for root in roots:
        try:
            if root.resolve(strict=True)!=root or not root.is_dir(): continue
        except (OSError,RuntimeError): continue
        for folder,dirs,files in os.walk(root,followlinks=False):
            dirs[:]=[d for d in dirs if not d.startswith(".") and d not in EXCLUDED and not (Path(folder)/d).is_symlink()]
            for name in files:
                p=Path(folder)/name
                if name.startswith(".") or p.suffix.lower() not in EXTS: continue
                key=path_key(p)
                if key in known: continue
                st=safe_stat(p,[root])
                if st: yield key,st

def suggest(paths,home=None,volumes=None):
    home=Path(home or Path.home())
    volumes=volume_roots() if volumes is None else volumes
    roots=set()
    for path in paths:
        p=Path(path)
        if inside(p,home):
            relative=p.relative_to(home)
            root=home/relative.parts[0] if len(relative.parts)>1 else p.parent
        else:
            v=next((v for v in volumes if inside(p,v)),None)
            root=v if v else p.parent
        if root not in (Path("/"),home,Path("/Volumes")): roots.add(str(root))
    return sorted(roots)[:100]

def atomic_json(path,obj):
    path.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.NamedTemporaryFile("w",encoding="utf-8",dir=path.parent,delete=False) as f:
        tmp=Path(f.name)
        try:
            json.dump(obj,f,ensure_ascii=False,allow_nan=False)
            f.flush();os.fsync(f.fileno())
            os.replace(tmp,path)
        finally: tmp.unlink(missing_ok=True)

class Importer:
    def __init__(self,store=None,home=None,volumes=None):
        self.store=store or Store()
        self.config=self.store.folder/"library_import.json"
        self.home=home; self.volumes=volumes
    def roots(self):
        if not self.config.exists(): return []
        data=json.loads(self.config.read_text())
        return [canonical(r) for r in data["roots"]]
    def authorize(self,values):
        roots=[]
        existing=set(self.roots())
        for value in values:
            raw=canonical(value)
            try:
                p=raw.resolve(strict=True)
            except FileNotFoundError:
                if raw not in existing: raise
                # Retain only a previously authorized disconnected folder.
                p=raw
            if (p not in existing and not p.is_dir()) or p in (Path("/"),Path("/Volumes"),Path(self.home or Path.home())):
                raise ValueError("请选择具体音乐文件夹或外接卷")
            if p not in roots: roots.append(p)
        atomic_json(self.config,{"roots":[str(p) for p in roots]})
    def status(self,tracks=None,roots=None,**kw):
        tracks=self.store.load() if tracks is None else tracks
        roots=self.roots() if roots is None else roots
        authorized=[t for t in tracks.values() if any(inside(Path(t.path),r) for r in roots)]
        available=sum(safe_stat(t.path,roots) is not None for t in authorized)
        # Preserve old cached records, even when drives are disconnected.
        return dict(ok=True,state="ready" if tracks else "empty",message="",roots=list(map(str,roots)),count=len(tracks),
                    audio_count=sum(bool(t.embedding_model and unpack_embedding(t.audio_embedding)) for t in tracks.values()),
                    available_count=available,offline_count=len(authorized)-available,unauthorized_count=len(tracks)-len(authorized),unresolved_count=0,**kw)
    def inspect(self):
        rows,missing,errors,total,ns=discover_rows(None,self.home,self.volumes)
        out=self.status(suggested_roots=suggest(rows,self.home,self.volumes),source_count=ns,serato_count=total,source_errors=errors)
        out["unresolved_count"]=missing
        return out
    def sync(self):
        roots=self.roots()
        if not roots: return {**self.status(), "state":"authorization_required","message":"请选择音乐文件夹"}
        tracks=self.store.load()
        rows,missing,errors,total,ns=discover_rows(roots,self.home,self.volumes)
        for p,st in folder_rows(roots,rows):
            if len(rows)>=MAX_ROWS and p not in rows: raise ValueError("曲目超过扫描上限")
            rows.setdefault(p,(st,{}))
        changed=0
        for p,(st,hints) in rows.items():
            prev=tracks.get(p)
            same=bool(prev and prev.mtime==st.st_mtime_ns and prev.size==st.st_size)
            t=replace(prev) if same else Track(p,title=Path(p).stem,mtime=st.st_mtime_ns,size=st.st_size)
            if prev and prev.manual_genre:
                t.genre,t.genre_tags,t.genre_source,t.manual_genre=prev.genre,prev.genre_tags,prev.genre_source,True
            if hints:
                t.source="Serato"
                t.title=str(hints.get("title") or t.title)
                t.artist=str(hints.get("artist") or t.artist)
                if positive_bpm(hints.get("bpm")): t.bpm,t.bpm_source=positive_bpm(hints["bpm"]),"Serato"
                if camelot(hints.get("key")): t.key,t.key_source=camelot(hints["key"]),"Serato"
                if not t.manual_genre and classify_many(str(hints.get("genre") or "")):
                    t.genre_tags=classify_many(str(hints["genre"])); t.genre=t.genre_tags[0];t.genre_source="Serato"
            if t!=prev: changed+=1;tracks[p]=t
        if changed: self.store.save(tracks)
        result=self.status(tracks,roots,changed_count=changed,source_count=ns,source_errors=errors,serato_count=total)
        result["unresolved_count"]=missing
        return result
    def analyze(self,limit):
        from .audio import LocalGenreModel,bundled_model,analyze,analyze_ai
        if not 1<=limit<=100: raise ValueError("分析批次须为 1–100 首")
        roots=self.roots(); tracks=self.store.load()
        if not roots: return {**self.status(tracks,roots),"state":"authorization_required"}
        folder=bundled_model()
        if not folder: return {**self.status(tracks,roots),"ok":False,"state":"model_unavailable","message":"完整本地 AI 模型不可用"}
        model=LocalGenreModel(folder)
        done=errors=0
        # Failed AI tracks go after untouched ones; retry on later explicit passes.
        for t in sorted(tracks.values(),key=lambda t:(bool(t.ai_error),t.path)):
            st=safe_stat(t.path,roots)
            if not st: continue
            same=(t.mtime,t.size)==(st.st_mtime_ns,st.st_size)
            if same and same_audio_model(t,model.identity) and not t.ai_error: continue
            if done>=limit: break
            try:
                if same and t.energy>=0: new=analyze_ai(t,model)
                else:
                    hints={k:getattr(t,k) for k in FIELDS}
                    new=analyze(t.path,t.source,hints,previous=t,model=model)
                after=safe_stat(t.path,roots)
                if not after or (after.st_dev,after.st_ino,after.st_size,after.st_mtime_ns)!=(st.st_dev,st.st_ino,st.st_size,st.st_mtime_ns): continue
                tracks[t.path]=new; errors+=bool(new.ai_error)
            except Exception:
                tracks[t.path]=replace(t,ai_error="本地音频分析失败");errors+=1
            done+=1
            if done%5==0:self.store.save(tracks)
        if done%5:self.store.save(tracks)
        return self.status(tracks,roots,analyzed_count=done,analysis_errors=errors)

def main(argv=None):
    parser=argparse.ArgumentParser(description="Local library index")
    parser.add_argument("operation",choices=["inspect","status","authorize","sync","analyze"])
    parser.add_argument("--root",action="append",default=[])
    parser.add_argument("--limit",type=int,default=25)
    a=parser.parse_args(argv)
    importer=Importer()
    try:
        if a.operation in ("inspect","status"): result=getattr(importer,a.operation)()
        else:
            importer.store.folder.mkdir(parents=True,exist_ok=True)
            with (importer.store.folder/"library_import.lock").open("a") as lock:
                try: fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
                except BlockingIOError: result={**importer.status(),"ok":False,"state":"busy","message":"曲库任务正在运行"}
                else:
                    if a.operation=="authorize":
                        importer.authorize(a.root);result=importer.status()
                    elif a.operation=="sync":result=importer.sync()
                    else:result=importer.analyze(a.limit)
    except Exception:
        result=dict(ok=False,state="import_error",message="无法读取曲库或保存索引，请检查文件夹访问权限",roots=[],count=0,audio_count=0,available_count=0,offline_count=0,unresolved_count=0)
    payload=json.dumps(result,ensure_ascii=False,allow_nan=False)+"\n"
    if sys.stdout is None: os.write(1,payload.encode("utf-8"))
    else: sys.stdout.write(payload);sys.stdout.flush()
    return 0 if result["ok"] else 1
