"""Read-only library discovery and resumable local index for the native UI."""
from __future__ import annotations
import argparse, fcntl, hashlib, json, math, os, sqlite3, stat, sys, tempfile, time
from pathlib import Path
from dataclasses import replace
from urllib.parse import urlparse, unquote
from .core import Store, Track, EXTS, UNKNOWN, camelot, positive_bpm, classify_many, path_key, decode_embedding, same_audio_model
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
    # macOS exposes the system /var and /tmp aliases; only permit these
    # exact OS-defined symlinks, not arbitrary user-created links.
    if sys.platform=="darwin":
        for alias,target in ((Path("/var"),Path("/private/var")),(Path("/tmp"),Path("/private/tmp"))):
            if inside(p,alias) and alias.is_symlink() and alias.resolve()==target:
                p=target/p.relative_to(alias);break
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
    # A readable Serato 4 master is the authoritative list. Do not even
    # enumerate other directories or legacy crates when it exists.
    master=home/"Library/Application Support/Serato/Library/master.sqlite"
    try:
        if master.resolve(strict=True)==master and master.is_file():
            return [master]
    except (OSError,RuntimeError):
        pass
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
        fields=[first(c,*aliases) for aliases in FIELDS.values()] + [first(c,"file_size"),first(c,"is_missing")]
        expr=[("substr("+q(x)+",1,4097)") if x else "NULL" for x in paths+fields]
        where=" WHERE "+q(c["type"])+"='audio'" if "type" in c else ""
        for i,row in enumerate(con.execute("SELECT "+",".join(expr)+" FROM asset"+where+" LIMIT ?",(MAX_ROWS+1,))):
            if i>=MAX_ROWS: raise ValueError("Serato 曲库超过扫描上限")
            yield list(row[:len(paths)]),dict(zip([*FIELDS,"file_size","is_missing"],row[len(paths):]))
    finally: con.close()

def legacy_rows(p):
    if p.stat().st_size>MAX_FILE_BYTES: raise ValueError("Serato 数据文件超过扫描上限")
    tags={b"tsng":"title",b"tart":"artist",b"tbpm":"bpm",b"tkey":"key",b"tgen":"genre"}
    for tag,body in records(p.read_bytes()):
        if tag!=b"otrk": continue
        attrs={t:d.decode("utf-16-be",errors="replace").rstrip("\x00") for t,d in records(body) if t in (b"ptrk",b"pfil",*tags)}
        yield [attrs.get(b"ptrk"),attrs.get(b"pfil")],{name:attrs[t] for t,name in tags.items() if t in attrs}

def candidates(raw,source,volumes,home):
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
    if local and local in volumes: return [local/p]
    absolute=Path("/")/p
    # Central Serato DB uses volume-relative Users/... for boot disk.
    # Do not guess which external drive contains an unanchored relative path.
    if inside(absolute,home) or (p.parts and p.parts[0]=="Users"):
        return [absolute]
    if p.parts and p.parts[0]=="Volumes": return [absolute]
    return []

def discover_rows(roots=None,home=None,volumes=None):
    home=Path(home or Path.home())
    volumes=volume_roots() if volumes is None else volumes
    results={}; absent=set(); errors=0; count=0; paths_seen=set(); missing=set()
    srcs=sources(home,volumes)
    # Prefer the authoritative modern library; stale legacy crates must not
    # resurrect rows excluded by its is_missing/type flags.
    modern=[p for p in srcs if p.suffix==".sqlite"]
    if modern: srcs=modern
    for source in srcs:
        try:
            iterator=db_rows(source) if source.suffix==".sqlite" else legacy_rows(source)
            for raw,hints in iterator:
                count+=1
                if count>MAX_ROWS: raise ValueError("曲目超过扫描上限")
                opts=list(dict.fromkeys(p for x in raw for p in candidates(x,source,volumes,home)))
                identity=next((x for x in raw if isinstance(x,str) and x),"")
                if not identity: continue
                if str(hints.get("is_missing")) in ("1","True","true"):
                    missing.add(identity);continue
                paths_seen.add(identity)
                if len(opts)!=1:
                    absent.add(identity);continue
                p=opts[0]
                # Check only mount-level availability, never stat each song.
                if inside(p,Path("/Volumes")) and not any(inside(p,v) for v in volumes):
                    absent.add(identity);continue
                if roots is not None and not any(inside(p,r) for r in roots):
                    absent.add(identity);continue
                key=path_key(p)
                item=results.setdefault(key,{})
                item.update({k:v for k,v in hints.items() if v not in ("",None) and not item.get(k)})
        except (OSError,sqlite3.Error,ValueError): errors+=1
    return results,len(absent),errors,len(paths_seen),len(srcs),len(missing)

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

def path_signature(paths):
    digest=hashlib.sha256()
    for path in sorted(paths):
        digest.update(os.fsencode(path));digest.update(b"\0")
    return digest.hexdigest()

class Importer:
    def __init__(self,store=None,home=None,volumes=None):
        self.store=store or Store()
        self.config=self.store.folder/"library_import.json"
        self.snapshot=self.store.folder/"serato_index.json"
        self.availability=self.store.folder/"serato_availability.json"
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
    def active_paths(self):
        if not self.snapshot.exists(): return None
        return set(json.loads(self.snapshot.read_text())["paths"])
    def recent_file_births(self,days=15,now=None):
        """Only return actual cached filesystem creation times for the same
        authorized Serato index. Never use mtime/ctime as a download date.
        The background verifier collects these only when Serato is closed.
        """
        now=time.time() if now is None else now
        if days!=15 or not math.isfinite(now): return {}
        try:
            info=json.loads(self.snapshot.read_text())
            saved=json.loads(self.availability.read_text())
            if (not info.get("signature") or saved.get("signature")!=info["signature"]
                    or saved.get("roots")!=sorted(map(str,self.roots()))):
                return {}
            active=set(info["paths"])
            result={}
            for p,value in saved.get("file_births",{}).items():
                if (p in active and isinstance(value,(int,float)) and not isinstance(value,bool)
                        and math.isfinite(value) and now-days*86400<=value<=now):
                    result[p]=float(value)
            return result
        except (OSError,ValueError,TypeError,AttributeError,KeyError): return {}
    def status(self,tracks=None,roots=None,**kw):
        tracks=self.store.load() if tracks is None else tracks
        roots=self.roots() if roots is None else roots
        active=self.active_paths()
        authorized=[t for t in tracks.values() if any(inside(Path(t.path),r) for r in roots)]
        indexed=[t for t in authorized if active is None or t.path in active]
        info=json.loads(self.snapshot.read_text()) if self.snapshot.exists() else {}
        previous={}
        try:
            saved=json.loads(self.availability.read_text())
            if (info.get("signature") and saved.get("signature")==info["signature"]
                and saved.get("roots")==sorted(map(str,roots))
                and saved.get("verified_count")==len(indexed)):
                previous=dict(last_available_count=saved["available_count"],
                              last_file_unavailable_count=saved["file_unavailable_count"],
                              last_verified_at=saved["verified_at"])
        except (OSError,ValueError,KeyError,TypeError): pass
        from .genre import STYLE_VERSION
        analyzed=[t for t in indexed if t.mtime and t.embedding_model and decode_embedding(t.audio_embedding)]
        style_checked=sum(t.style_analysis_version==STYLE_VERSION and not t.ai_error for t in analyzed)
        return dict(ok=True,state="ready" if indexed else "empty",message="",roots=list(map(str,roots)),count=len(indexed),
                    audio_count=len(analyzed),style_checked_count=style_checked,style_pending_count=len(indexed)-style_checked,
                    available_count=None,offline_count=info.get("missing",0),
                    unauthorized_count=len(tracks)-len(authorized),unresolved_count=info.get("unresolved",0),**previous,**kw)
    def inspect(self):
        rows,unresolved,errors,total,ns,missing=discover_rows(None,self.home,self.volumes)
        out=self.status(suggested_roots=suggest(rows,self.home,self.volumes),source_count=ns,serato_count=total,source_errors=errors)
        out.update(unresolved_count=unresolved,offline_count=missing)
        return out
    def sync(self):
        roots=self.roots()
        if not roots: return {**self.status(), "state":"authorization_required","message":"请选择音乐文件夹"}
        tracks=self.store.load()
        rows,unresolved,errors,total,ns,missing=discover_rows(roots,self.home,self.volumes)
        if not ns or errors:
            return {**self.status(tracks,roots),"ok":False,"state":"serato_unavailable","message":"无法读取 Serato 曲库数据库，请检查 Serato 文件访问权限","source_count":ns,"source_errors":errors}
        changed=0
        for p,hints in rows.items():
            prev=tracks.get(p)
            try: size=max(0,int(hints.get("file_size") or 0))
            except (ValueError,TypeError,OverflowError):size=0
            # Cheap metadata identity only. Existing embeddings are never
            # trusted during live ranking until on-demand stat verification.
            t=replace(prev) if prev and (not size or prev.size==size) else Track(p,title=Path(p).stem,size=size)
            if prev and prev.manual_genre:
                t.genre,t.genre_tags,t.genre_source,t.manual_genre=prev.genre,prev.genre_tags,prev.genre_source,True
            t.source="Serato"
            t.title=str(hints.get("title") or t.title)
            t.artist=str(hints.get("artist") or t.artist)
            if positive_bpm(hints.get("bpm")): t.bpm,t.bpm_source=positive_bpm(hints["bpm"]),"Serato"
            if camelot(hints.get("key")): t.key,t.key_source=camelot(hints["key"]),"Serato"
            if not t.manual_genre and classify_many(str(hints.get("genre") or "")):
                t.genre_tags=classify_many(str(hints["genre"])); t.genre=t.genre_tags[0];t.genre_source="Serato"
            if t!=prev: changed+=1;tracks[p]=t
        if changed: self.store.save(tracks)
        snapshot={"paths":sorted(rows),"signature":path_signature(rows),"unresolved":unresolved,"missing":missing}
        try: unchanged=json.loads(self.snapshot.read_text())==snapshot
        except (OSError,ValueError,TypeError): unchanged=False
        # Preserve the resident cache's generation when the exact Serato
        # library is unchanged; a real change still gets an atomic snapshot.
        if not unchanged: atomic_json(self.snapshot,snapshot)
        return self.status(tracks,roots,changed_count=changed,source_count=ns,source_errors=errors,serato_count=total)
    def verify(self):
        """Read the indexed exact paths only, without audio or directory scans.
        A failed stat means unavailable now, not proof that the file was deleted.
        Never alter Serato or the metadata snapshot; a later mount can recover it.
        """
        roots=self.roots()
        active=self.active_paths()
        result=self.status()
        if not roots or active is None:
            return {**result,"state":"authorization_required"}
        available=unavailable=0
        signature=path_signature(active)
        births={}; now=time.time()
        for i,p in enumerate(sorted(active)):
            st=safe_stat(p,roots)
            if st:
                available+=1
                birth=getattr(st,"st_birthtime",None)
                if (isinstance(birth,(int,float)) and math.isfinite(birth)
                        and now-15*86400<=birth<=now):
                    births[p]=float(birth)
            else: unavailable+=1
            # Yield periodically during large libraries to keep live decks fluid.
            if i and i%128==0: time.sleep(0.015)
        # A mount/sync/authorization change may race the independent check.
        # Keep only last-checked counts for the exact same path list and roots.
        if self.roots()!=roots or self.active_paths()!=active:
            return {**result,"ok":False,"state":"verification_stale"}
        checked=dict(signature=signature,roots=sorted(map(str,roots)),
                     available_count=available,file_unavailable_count=unavailable,
                     verified_count=available+unavailable,verified_at=time.time(),file_births=births)
        atomic_json(self.availability,checked)
        return {**result,**{k:v for k,v in checked.items() if k not in ("signature","roots","file_births")}}
    def analysis_priority(self,active):
        """Offstage ordering only: analyze likely useful tracks first using
        exact, already-indexed paths, Serato play counts and addition dates.
        Never use this to assert playback or a genre, or resolve a basename.
        """
        if active is None:return {}
        db=self.home/"Library/Application Support/Serato/Library/master.sqlite"
        result={};con=None;deadline=time.monotonic()+0.5
        try:
            con=connect(db)
            con.set_progress_handler(lambda:int(time.monotonic()>deadline),1000)
            fields=columns(con,"asset")
            if not {"portable_id","dj_play_count","time_added"}.issubset(fields):return {}
            for raw,count,stamp in con.execute("SELECT substr(portable_id,1,4097),dj_play_count,time_added FROM asset LIMIT 100001"):
                if time.monotonic()>deadline:break
                if not isinstance(raw,str) or len(raw)>4096:continue
                if raw.startswith(("Users/","Volumes/")): raw="/"+raw
                if not raw.startswith("/"):continue
                key=path_key(raw)
                if key not in active:continue
                count=count if type(count) is int and count>=0 else 0
                stamp=stamp if type(stamp) in (int,float) and 946684800<=stamp<=time.time() else 0
                result[key]=max(result.get(key,(0,0)),(count,stamp))
        except (OSError,sqlite3.Error,ValueError):pass
        finally:
            if con:con.close()
        return result

    def analyze(self,limit):
        from .audio import LocalGenreModel,bundled_model,analyze,analyze_ai
        from .genre import style_analysis_complete
        if not 1<=limit<=100: raise ValueError("分析批次须为 1–100 首")
        roots=self.roots(); tracks=self.store.load()
        if not roots: return {**self.status(tracks,roots),"state":"authorization_required"}
        folder=bundled_model()
        if not folder: return {**self.status(tracks,roots),"ok":False,"state":"model_unavailable","message":"完整本地 AI 模型不可用"}
        model=LocalGenreModel(folder)
        done=errors=0
        # Process unfinished tracks first, prioritizing historically useful
        # and recently added tracks, then inspect already checked fingerprints.
        # Failed tracks go last; never loop on all-failure automatic batches.
        active=self.active_paths()
        priority=self.analysis_priority(active)
        def order(t):
            count,stamp=priority.get(t.path,(0,0))
            return (bool(t.ai_error),style_analysis_complete(t,model.identity),-count,-stamp,t.path)
        for t in sorted(tracks.values(),key=order):
            if done>=limit: break
            if active is not None and t.path not in active: continue
            st=safe_stat(t.path,roots)
            if not st: continue
            same=(t.mtime,t.size)==(st.st_mtime_ns,st.st_size)
            if same and style_analysis_complete(t,model.identity): continue
            if done>=limit: break
            try:
                if same and t.energy>=0: new=analyze_ai(t,model)
                else:
                    hints={k:getattr(t,k) for k in FIELDS}
                    if t.genre_source not in ("Serato","文件标签","手动确认"):hints["genre"]=""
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
    parser.add_argument("operation",choices=["inspect","status","authorize","sync","verify","analyze"])
    parser.add_argument("--root",action="append",default=[])
    parser.add_argument("--limit",type=int,default=25)
    a=parser.parse_args(argv)
    importer=Importer()
    try:
        if a.operation in ("inspect","status","verify"):
            if a.operation=="verify":
                try: os.nice(10)
                except OSError: pass
            result=getattr(importer,a.operation)()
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
    except Exception as exc:
        result=dict(ok=False,state="import_error",diagnostic=type(exc).__name__,message="无法读取曲库或保存索引（"+type(exc).__name__+"），请检查文件夹访问权限",roots=[],count=0,audio_count=0,available_count=0,offline_count=0,unresolved_count=0)
    payload=json.dumps(result,ensure_ascii=False,allow_nan=False)+"\n"
    if sys.stdout is None: os.write(1,payload.encode("utf-8"))
    else: sys.stdout.write(payload);sys.stdout.flush()
    return 0 if result["ok"] else 1
