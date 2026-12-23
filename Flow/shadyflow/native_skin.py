"""Prepared-layout-only native Serato 4.0.0 image adapter.

This module never creates/modifies QML caches, injects code or edits the Serato
application, library or license data. It recognizes only existing, exact local
file references in the prepared IceBlue-SDJ-400 layout. An independently
generated PNG replaces an already referenced image; persistent original
backups and a small transaction journal allow safe restoration.
"""
from __future__ import annotations

import argparse
from contextlib import contextmanager
from dataclasses import dataclass, field
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import struct
import subprocess
import sys
import tempfile
from urllib.parse import unquote_to_bytes, urlsplit
import zlib

VERSION = "4.0.0"
LAYOUT = "IceBlue-SDJ-400"
APP = Path("/Applications/Serato DJ Pro.app")
MAX_IMAGE = 32 * 1024 * 1024
MAX_PIXELS = 32 * 1024 * 1024
MAX_DIM = 8192
MAX_CACHE_FILE = 4 * 1024 * 1024
MAX_CACHE_TOTAL = 128 * 1024 * 1024
MAX_CACHE_COUNT = 4096
MAX_MANIFEST = 64 * 1024
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
HASH_RE = re.compile(r"[0-9a-f]{64}\Z")
PLATTER_RE = re.compile(r"platter-[0-9a-fA-F]{64}\.png\Z")
URL_RE = re.compile(r"file:///[^\x00-\x1f\x7f\ufffd\"'<>]{1,2048}?/(?:background\.png|platter-[0-9a-fA-F]{64}\.png)(?![A-Za-z0-9_.%/?#\\-])")


class SkinError(RuntimeError):
    pass


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def absolute(path) -> Path:
    p = Path(path)
    if not p.is_absolute() or ".." in p.parts:
        raise SkinError("需要绝对路径，不能包含上级目录 / Absolute path required")
    return p


def safe_path(path: Path, *, allow_missing=False):
    """Reject symlinks at every component, even inside a trusted directory."""
    p = absolute(path)
    cur = Path(p.anchor)
    for part in p.parts[1:]:
        cur = cur / part
        try:
            st = cur.lstat()
        except FileNotFoundError:
            if allow_missing:
                return None
            raise SkinError(f"文件或目录不存在 / Missing: {cur.name}") from None
        if stat.S_ISLNK(st.st_mode):
            raise SkinError(f"拒绝符号链接 / Symlink rejected: {cur.name}")
        if cur != p and not stat.S_ISDIR(st.st_mode):
            raise SkinError("父路径不是目录 / Parent is not a directory")
    return p.lstat()


def regular(path: Path, limit: int, *, single_link=False) -> bytes:
    st = safe_path(path)
    if not stat.S_ISREG(st.st_mode) or (single_link and st.st_nlink != 1):
        raise SkinError("拒绝非普通文件或多重链接 / Unsafe file type")
    if st.st_size > limit:
        raise SkinError("文件超过安全大小限制 / File is too large")
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags)
        with os.fdopen(fd, "rb") as f:
            current = os.fstat(f.fileno())
            if (not stat.S_ISREG(current.st_mode) or
                (single_link and current.st_nlink != 1) or
                (st.st_dev, st.st_ino) != (current.st_dev, current.st_ino)):
                raise SkinError("读取时文件发生变化 / File changed during read")
            data = f.read(limit + 1)
            end = os.fstat(f.fileno())
    except OSError as e:
        raise SkinError(f"无法读取 / Read failed: {e.strerror}") from e
    if len(data) > limit or (current.st_size,current.st_mtime_ns) != (end.st_size,end.st_mtime_ns):
        raise SkinError("读取过程中已变化或超过大小限制 / File changed while reading")
    return data


def create_dirs(path: Path):
    p = absolute(path)
    cur = Path(p.anchor)
    for part in p.parts[1:]:
        cur = cur / part
        try:
            os.mkdir(cur, 0o700)
        except FileExistsError:
            pass
        st = safe_path(cur)
        if not stat.S_ISDIR(st.st_mode):
            raise SkinError("备份路径不是目录 / Backup directory is unsafe")


def sync_dir(path: Path):
    # Some filesystems do not support directory fsync. The file itself is
    # fsynced before atomic rename/link in all cases.
    fd = os.open(path, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
    try:
        try:
            os.fsync(fd)
        except OSError:
            pass
    finally:
        os.close(fd)


def atomic_file(path: Path, data: bytes, *, expected: str | None, limit: int,
                guard=lambda: None):
    """Write an fsynced sibling temp, then atomically replace/create.

    expected=None means create-only, not overwrite. Otherwise compare the
    complete previous hash before writing and immediately before rename.
    """
    parent = path.parent
    if not stat.S_ISDIR(safe_path(parent).st_mode):
        raise SkinError("目标父目录无效 / Invalid destination directory")
    st = safe_path(path, allow_missing=True)
    if expected is None:
        if st is not None:
            raise SkinError("文件已存在 / Destination already exists")
        mode = 0o600
    else:
        if st is None or digest(regular(path, limit, single_link=True)) != expected:
            raise SkinError("目标有外部变更，拒绝覆盖 / Foreign modification; refusing overwrite")
        mode = stat.S_IMODE(st.st_mode) & 0o777
    tmp = None
    try:
        fd, name = tempfile.mkstemp(prefix=".djnb-skin-", dir=parent)
        tmp = Path(name)
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            os.fchmod(f.fileno(), mode)
            f.flush()
            os.fsync(f.fileno())
        safe_path(parent)
        guard()
        if expected is None:
            # link() is an atomic no-clobber publish on the same filesystem.
            if safe_path(path, allow_missing=True) is not None:
                raise SkinError("创建文件时已有外部变更 / Destination appeared")
            os.link(tmp, path, follow_symlinks=False)
        else:
            if digest(regular(path, limit, single_link=True)) != expected:
                raise SkinError("写入前发现外部修改 / Foreign modification before replacement")
            os.replace(tmp, path)
        sync_dir(parent)
    except OSError as e:
        raise SkinError(f"原子写入失败 / Atomic write failed: {e.strerror}") from e
    finally:
        if tmp is not None:
            try:
                tmp.unlink()
            except FileNotFoundError:
                pass


def validate_png(data: bytes, *, normalized=False) -> tuple[int, int]:
    """Bound PNG dimensions/structure and CRC; verify normalized IDAT decoding."""
    if len(data) > MAX_IMAGE or not data.startswith(PNG_SIGNATURE):
        raise SkinError("仅支持有效 PNG / Valid PNG required")
    pos = len(PNG_SIGNATURE)
    dims = None
    idat = []
    ended = False
    idat_finished = False
    depth = colour = interlace = None
    palette = False
    while pos < len(data):
        if len(data) - pos < 12:
            raise SkinError("PNG 数据截断 / Truncated PNG")
        length, kind = struct.unpack_from(">I4s", data, pos)
        stop = pos + 12 + length
        if length > MAX_IMAGE or stop > len(data):
            raise SkinError("PNG 块大小无效 / Invalid PNG chunk size")
        payload = data[pos+8:pos+8+length]
        crc = struct.unpack_from(">I", data, pos+8+length)[0]
        if (zlib.crc32(kind+payload) & 0xffffffff) != crc:
            raise SkinError("PNG CRC 校验失败 / PNG checksum failed")
        if dims is None and kind != b"IHDR":
            raise SkinError("PNG 缺少首个 IHDR / Missing PNG header")
        if kind == b"IHDR":
            if dims is not None or length != 13:
                raise SkinError("PNG IHDR 无效 / Invalid PNG header")
            w,h,depth,colour,compression,filtering,interlace = struct.unpack(">IIBBBBB",payload)
            supported = {0:{1,2,4,8,16},2:{8,16},3:{1,2,4,8},4:{8,16},6:{8,16}}
            if not (0 < w <= MAX_DIM and 0 < h <= MAX_DIM and w*h <= MAX_PIXELS
                    and depth in supported.get(colour,set()) and compression==0
                    and filtering==0 and interlace in (0,1)):
                raise SkinError("PNG 尺寸或格式不支持 / Unsupported PNG dimensions/format")
            if normalized and (depth != 8 or colour not in (0,2,4,6) or interlace != 0):
                raise SkinError("请导出标准 8 位非隔行 PNG / Use a standard 8-bit non-interlaced PNG")
            dims = (w,h)
        elif kind == b"PLTE":
            if idat or palette or not 3 <= length <= 768 or length%3:
                raise SkinError("PNG 调色板无效 / Invalid PNG palette")
            palette = True
        elif kind == b"IDAT":
            if idat_finished:
                raise SkinError("PNG IDAT 顺序无效 / Invalid PNG data order")
            idat.append(payload)
        elif kind == b"IEND":
            if length or stop != len(data):
                raise SkinError("PNG 结尾无效 / Invalid PNG end")
            ended = True
            break
        elif kind and 65 <= kind[0] <= 90:
            raise SkinError("PNG 有未知关键块 / Unknown critical PNG chunk")
        if idat and kind != b"IDAT":
            idat_finished = True
        pos = stop
    if not dims or not idat or not ended or (colour == 3 and not palette):
        raise SkinError("PNG 数据不完整 / Incomplete PNG")
    if normalized:
        channels = {0:1,2:3,4:2,6:4}[colour]
        row = dims[0]*channels+1
        expected_n = row*dims[1]
        # Stream bounded output rather than decompressing unbounded image data.
        decoder = zlib.decompressobj()
        seen = 0
        try:
            for payload in idat:
                part = payload
                while part:
                    raw = decoder.decompress(part, min(1024*1024, expected_n-seen+1))
                    start = (-seen) % row
                    if any(raw[i] > 4 for i in range(start,len(raw),row)):
                        raise SkinError("PNG 行过滤器无效 / Invalid PNG scanline")
                    seen += len(raw)
                    if seen > expected_n or decoder.unused_data:
                        raise SkinError("PNG 像素数据大小错误 / Invalid PNG pixel data size")
                    next_part = decoder.unconsumed_tail
                    if next_part == part and not raw:
                        raise SkinError("PNG 解码停滞 / Invalid PNG compressed data")
                    part = next_part
            if not decoder.eof or seen != expected_n:
                raise SkinError("PNG 像素数据不完整 / Incomplete PNG pixel data")
        except zlib.error as e:
            raise SkinError("PNG 解压校验失败 / Invalid PNG compressed data") from e
    return dims


def asset_name(kind, filename):
    return ((kind == "background" and filename == "background.png") or
            (kind == "platter" and isinstance(filename,str) and PLATTER_RE.fullmatch(filename)))


def referenced_assets(data: bytes, directory: Path) -> set[str]:
    """Decode bounded ASCII/UTF-16LE QML cache strings, exact path only."""
    found = set()
    texts = [data.decode("utf-8",errors="replace"),
             data.decode("utf-16le",errors="replace"),
             data[1:].decode("utf-16le",errors="replace")]
    for source in texts:
        for m in URL_RE.finditer(source):
            try:
                parsed = urlsplit(m.group(0))
                if parsed.scheme != "file" or parsed.netloc or parsed.query or parsed.fragment:
                    continue
                decoded = unquote_to_bytes(parsed.path).decode("utf-8","strict")
                name = decoded.rsplit("/",1)[-1]
                if decoded != str(directory / name):
                    continue
                if asset_name("background",name) or asset_name("platter",name):
                    found.add(name)
            except (UnicodeError,ValueError):
                continue
    return found


@dataclass(frozen=True)
class Prepared:
    directory: Path
    background: Path | None
    platter: Path | None
    platter_ambiguous: bool = False

    @property
    def assets(self):
        return {k:v for k,v in (("background",self.background),("platter",self.platter)) if v}


def detect(home: Path, app: Path = APP) -> Prepared:
    home = absolute(home)
    app = absolute(app)
    info = plistlib.loads(regular(app/"Contents"/"Info.plist",2*1024*1024))
    if (info.get("CFBundleShortVersionString") != VERSION or
            info.get("CFBundleIdentifier") != "com.serato.seratodj"):
        raise SkinError(f"只支持已验证 Serato DJ Pro {VERSION} / Unsupported Serato version")
    directory = home/"Library"/"Application Support"/LAYOUT
    cache = home/"Library"/"Caches"/"serato"/"seratodj"/"qmlcache"
    if not stat.S_ISDIR(safe_path(directory).st_mode) or not stat.S_ISDIR(safe_path(cache).st_mode):
        raise SkinError("未找到已准备界面 / Prepared layout unavailable")
    refs = set()
    total = count = 0
    for p in cache.iterdir():
        if p.suffix.lower() != ".qmlc":
            continue
        count += 1
        if count > MAX_CACHE_COUNT:
            raise SkinError("QML 缓存文件数量超限 / Cache scan limit exceeded")
        data = regular(p,MAX_CACHE_FILE)
        total += len(data)
        if total > MAX_CACHE_TOTAL:
            raise SkinError("QML 缓存总大小超限 / Cache scan limit exceeded")
        refs.update(referenced_assets(data,directory))
    background = directory/"background.png" if "background.png" in refs else None
    platter_names = sorted(name for name in refs if asset_name("platter",name))
    platter = directory/platter_names[0] if len(platter_names)==1 else None
    # A stale reference must never be interpreted as usable.
    for p in (background,platter):
        if p:
            validate_png(regular(p,MAX_IMAGE,single_link=True))
    if not background and not platter:
        raise SkinError("未检测到可替换的现有 PNG 引用 / No prepared image references")
    return Prepared(directory,background,platter,len(platter_names)>1)


def empty_manifest():
    return {"schema":1,"serato_version":VERSION,"assets":{},"pending":None}


def valid_hash(value):
    return isinstance(value,str) and HASH_RE.fullmatch(value) is not None


def validate_manifest(m):
    if (not isinstance(m,dict) or m.get("schema")!=1 or
            m.get("serato_version")!=VERSION or not isinstance(m.get("assets"),dict)):
        raise SkinError("备份清单无效 / Invalid backup manifest")
    for kind,item in m["assets"].items():
        if (not isinstance(item,dict) or not asset_name(kind,item.get("filename")) or
            not valid_hash(item.get("original_hash")) or not valid_hash(item.get("last_hash"))):
            raise SkinError("备份清单条目无效 / Invalid backup entry")
    p=m.get("pending")
    if p is not None:
        if (not isinstance(p,dict) or p.get("kind") not in m["assets"] or
            not asset_name(p.get("kind"),p.get("filename")) or
            not valid_hash(p.get("before_hash")) or not valid_hash(p.get("after_hash")) or
            p["filename"]!=m["assets"][p["kind"]]["filename"] or
            p["before_hash"]!=m["assets"][p["kind"]]["last_hash"]):
            raise SkinError("未完成事务清单无效 / Invalid pending transaction")
    return m


class NativeSkin:
    def __init__(self, home: Path | None = None, app: Path = APP, guard=lambda:None):
        self.home=absolute(home or Path.home())
        self.app=absolute(app)
        self.state=self.home/"Library"/"Application Support"/"DJ NB"/"NativeSkin"
        self.manifest=self.state/"manifest.json"
        self.guard=guard

    def inspect(self):
        """Read-only. No lock, directory creation or journal recovery."""
        info={"ok":True,"message":"","version":"","prepared":False,"has_backup":False,
              "background":False,"platter":False,"platter_experimental":False,
              "pending":False}
        try:
            m,_=self.load()
            info["has_backup"]=bool(m["assets"])
            info["pending"]=m["pending"] is not None
        except (SkinError,OSError,ValueError) as e:
            info["ok"]=False
            info["message"]=str(e)
            return info
        try:
            layout=detect(self.home,self.app)
            info.update(version=VERSION,prepared=True,background=layout.background is not None,
                        platter=layout.platter is not None,
                        platter_experimental=layout.platter is not None)
            info["message"]="检测到已准备的 Serato 图像路径 / Prepared image references found"
            if layout.platter_ambiguous:
                info["message"]+="；唱盘引用不唯一，禁用唱盘 / Ambiguous platter disabled"
            # A changed reference/name or foreign modification blocks actual writes.
            for kind,item in m["assets"].items():
                try:self.get_blob(kind,item["original_hash"])
                except SkinError:
                    info["has_backup"]=False
                    raise
                path=layout.assets.get(kind)
                if path is None or path.name!=item["filename"]:
                    info["prepared"]=False;info["message"]="引用已改变，需手动检查 / Prepared reference changed";break
                actual=digest(regular(path,MAX_IMAGE,single_link=True))
                pending=m["pending"]
                acceptable={item["last_hash"]}
                if pending and pending["kind"]==kind: acceptable.add(pending["after_hash"])
                if actual not in acceptable:
                    info["prepared"]=False;info["message"]="检测到外部图像改动，禁用写入 / Foreign modification";break
            if info["pending"] and info["prepared"]:
                info["message"]+="；有待恢复事务，下次写入时处理 / Pending recovery"
        except (SkinError,OSError,ValueError,plistlib.InvalidFileException) as e:
            info["prepared"]=False
            info["message"]=str(e)
        return info

    def load(self):
        if safe_path(self.manifest,allow_missing=True) is None:
            return empty_manifest(),None
        raw=regular(self.manifest,MAX_MANIFEST,single_link=True)
        try: m=validate_manifest(json.loads(raw))
        except (ValueError,TypeError,KeyError) as e:
            raise SkinError("备份清单损坏 / Backup manifest unreadable") from e
        return m,digest(raw)

    def save(self,m,expected):
        validate_manifest(m)
        data=json.dumps(m,ensure_ascii=False,sort_keys=True,separators=(",",":")).encode("utf-8")
        atomic_file(self.manifest,data,expected=expected,limit=MAX_MANIFEST)
        return digest(data)

    @contextmanager
    def locked(self):
        create_dirs(self.state)
        lock=self.state/"operation.lock"
        safe_path(lock,allow_missing=True)
        flags=os.O_RDWR|os.O_CREAT|getattr(os,"O_NOFOLLOW",0)
        try: fd=os.open(lock,flags,0o600)
        except OSError as e: raise SkinError("无法打开操作锁 / Lock unavailable") from e
        try:
            st=os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_nlink!=1:
                raise SkinError("操作锁不安全 / Unsafe lock")
            try:fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
            except OSError as e:raise SkinError("已有换肤操作在运行 / Another skin operation is running") from e
            yield
        finally:
            os.close(fd)

    def blob_path(self,kind,sha):
        if kind not in ("background","platter") or not valid_hash(sha):
            raise SkinError("备份键无效 / Invalid backup key")
        return self.state/(kind+"-"+sha+".png")

    def store_blob(self,kind,data):
        sha=digest(data);p=self.blob_path(kind,sha)
        if safe_path(p,allow_missing=True) is None:
            atomic_file(p,data,expected=None,limit=MAX_IMAGE)
        if digest(regular(p,MAX_IMAGE,single_link=True))!=sha:
            raise SkinError("已有备份校验失败，拒绝覆盖 / Backup hash mismatch")
        return sha

    def get_blob(self,kind,sha):
        data=regular(self.blob_path(kind,sha),MAX_IMAGE,single_link=True)
        if digest(data)!=sha:
            raise SkinError("备份已损坏 / Backup hash mismatch")
        validate_png(data)
        return data

    def path_for(self,layout,kind,entry=None):
        p=layout.assets.get(kind)
        if p is None or (entry is not None and p.name!=entry["filename"]):
            raise SkinError("图像引用缺失或改变 / Prepared image reference changed")
        return p

    def current(self,layout,kind,entry=None):
        path=self.path_for(layout,kind,entry)
        data=regular(path,MAX_IMAGE,single_link=True)
        validate_png(data)
        if entry is not None and digest(data)!=entry["last_hash"]:
            raise SkinError("图像被其他软件修改，拒绝覆盖 / Foreign modification; no overwrite")
        return path,data

    def recover(self,m,sha,layout):
        """Roll back an interrupted transaction only if target is provably ours."""
        p=m["pending"]
        if p is None:return m,sha
        kind=p["kind"];entry=m["assets"][kind]
        path=self.path_for(layout,kind,entry)
        before=self.get_blob(kind,p["before_hash"])
        self.get_blob(kind,entry["original_hash"])
        actual=digest(regular(path,MAX_IMAGE,single_link=True))
        if actual==p["after_hash"] and actual!=p["before_hash"]:
            self.guard()
            atomic_file(path,before,expected=actual,limit=MAX_IMAGE,guard=self.guard)
        elif actual!=p["before_hash"]:
            raise SkinError("待恢复图像有外部修改，未覆盖 / Pending transaction has foreign modification")
        m["pending"]=None
        return m,self.save(m,sha)

    def transaction(self,m,sha,layout,kind,new):
        entry=m["assets"].get(kind)
        path,before=self.current(layout,kind,entry)
        before_hash=digest(before);after_hash=digest(new)
        if entry is not None:self.get_blob(kind,entry["original_hash"])
        if before_hash==after_hash:return sha,False
        self.guard()
        self.store_blob(kind,before)
        if entry is None:
            entry={"filename":path.name,"original_hash":before_hash,"last_hash":before_hash}
            m["assets"][kind]=entry
        # Write intent first. If power fails before the final manifest, the
        # pending entry contains the exact before/after hashes and saved bytes.
        m["pending"]={"kind":kind,"filename":path.name,"before_hash":before_hash,"after_hash":after_hash}
        pending_sha=self.save(m,sha)
        try:
            # Refresh read-only prepared references immediately before writing.
            fresh=detect(self.home,self.app)
            if self.path_for(fresh,kind,entry)!=path:
                raise SkinError("应用前引用已变化 / Reference changed before apply")
            atomic_file(path,new,expected=before_hash,limit=MAX_IMAGE,guard=self.guard)
            if digest(regular(path,MAX_IMAGE,single_link=True))!=after_hash:
                raise SkinError("写入后校验失败 / Replacement hash verification failed")
            m["pending"]=None
            entry["last_hash"]=after_hash
            return self.save(m,pending_sha),True
        except Exception as original_error:
            # Reload durable state (a final manifest write can itself fail).
            # Never roll back when another application changed the file.
            try:
                disk,disksha=self.load()
                if disk["pending"] is not None:
                    self.recover(disk,disksha,detect(self.home,self.app))
                elif (disk["assets"].get(kind,{}).get("last_hash")==after_hash
                      and digest(regular(path,MAX_IMAGE,single_link=True))==after_hash):
                    # The final manifest was already durably visible despite
                    # a late error; do not undo a committed transaction.
                    return disksha,True
            except Exception as recovery_error:
                raise SkinError(f"操作失败；保留待恢复事务 / Recovery pending: {recovery_error}") from original_error
            raise SkinError(f"操作已停止，原图已保留或恢复 / Operation stopped safely: {original_error}") from original_error

    def apply(self,kind,source):
        if kind not in ("background","platter"):
            raise SkinError("不支持目标区域 / Unsupported image kind")
        self.guard()
        data=regular(absolute(source),MAX_IMAGE,single_link=True)
        validate_png(data,normalized=True)
        layout=detect(self.home,self.app)
        self.path_for(layout,kind)
        with self.locked():
            self.guard()
            layout=detect(self.home,self.app)
            m,sha=self.load();m,sha=self.recover(m,sha,layout)
            # Preflight all managed assets: mismatched foreign changes stop
            # further writes rather than silently replacing SSkin's edits.
            for k,entry in m["assets"].items():
                self.current(layout,k,entry)
                self.get_blob(k,entry["original_hash"])
            _,changed=self.transaction(m,sha,layout,kind,data)
        info=self.inspect()
        info["message"]="图片已应用；重新打开 Serato 查看 / Image applied; reopen Serato" if changed else "图片相同，无需更改 / No change"
        if kind=="platter":info["message"]+="；共享唱盘仍是实验功能 / Shared platter experimental"
        return info

    def restore(self,kind=None):
        self.guard()
        if kind not in (None,"background","platter"):
            raise SkinError("不支持目标区域 / Unsupported image kind")
        layout=detect(self.home,self.app)
        m,_=self.load()
        if not m["assets"] and m["pending"] is None:
            info=self.inspect();info["message"]="无备份，无需还原 / No backups";return info
        with self.locked():
            self.guard()
            layout=detect(self.home,self.app)
            m,sha=self.load();m,sha=self.recover(m,sha,layout)
            requested=[kind] if kind is not None else sorted(m["assets"])
            # Preflight all managed assets and original backups before any write.
            prepared={}
            for k,entry in m["assets"].items():
                self.current(layout,k,entry)
                original=self.get_blob(k,entry["original_hash"])
                if k in requested:prepared[k]=original
            count=0
            for k,data in prepared.items():
                sha,changed=self.transaction(m,sha,layout,k,data);count+=int(changed)
        info=self.inspect()
        info["message"]=f"已还原 {count} 项；原始备份已保留 / Restored {count}; originals retained"
        return info


def ensure_apps_closed():
    if sys.platform!="darwin":
        raise SkinError("原生换肤仅支持 macOS / macOS only")
    for name in ("Serato DJ Pro","Serato","SSkin","SSkinEngine","SeratoSkin"):
        try:
            p=subprocess.run(["/usr/bin/pgrep","-x",name],capture_output=True,timeout=5,check=False)
        except (OSError,subprocess.TimeoutExpired) as e:
            raise SkinError("无法确认应用是否关闭 / Cannot verify apps are closed") from e
        if p.returncode==0:
            raise SkinError("请完全退出 Serato 与 SSkin 后重试 / Quit Serato and SSkin first")
        if p.returncode!=1:
            raise SkinError("无法确认应用是否关闭 / Cannot verify apps are closed")


class JsonParser(argparse.ArgumentParser):
    def error(self,message):raise SkinError(message)


def emit_result(result):
    line=json.dumps(result,ensure_ascii=False,separators=(",",":"))+"\n"
    if sys.stdout is not None:
        print(line,end="",flush=True)
    else:
        # PyInstaller's windowed macOS bundle may set sys.stdout=None even
        # when its parent Process provides a real stdout pipe.
        data=line.encode("utf-8")
        while data:
            n=os.write(1,data)
            if n<=0:raise OSError("Native Skin JSON pipe unavailable")
            data=data[n:]


def main(argv=None):
    """Single-line JSON CLI consumed by the Swift panel; return exit status."""
    try:
        parser=JsonParser(prog="DJ NB Native Skin",add_help=False)
        commands=parser.add_subparsers(dest="command",required=True)
        commands.add_parser("inspect",add_help=False)
        apply=commands.add_parser("apply",add_help=False)
        group=apply.add_mutually_exclusive_group(required=True)
        group.add_argument("--background");group.add_argument("--platter")
        restore=commands.add_parser("restore",add_help=False)
        group=restore.add_mutually_exclusive_group()
        group.add_argument("--background",action="store_true");group.add_argument("--platter",action="store_true")
        args=parser.parse_args(argv)
        if sys.platform!="darwin":raise SkinError("原生换肤仅支持 macOS / macOS only")
        adapter=NativeSkin(guard=ensure_apps_closed)
        if args.command=="inspect":result=adapter.inspect()
        elif args.command=="apply":
            result=adapter.apply("background",args.background) if args.background else adapter.apply("platter",args.platter)
        else:
            result=adapter.restore("background" if args.background else "platter" if args.platter else None)
        emit_result(result)
        return 0 if result["ok"] else 1
    except (SkinError,OSError,ValueError,plistlib.InvalidFileException) as e:
        emit_result({"ok":False,"message":str(e),"prepared":False,"has_backup":False,
                     "background":False,"platter":False,"platter_experimental":False})
        return 1


if __name__=="__main__":
    raise SystemExit(main())
