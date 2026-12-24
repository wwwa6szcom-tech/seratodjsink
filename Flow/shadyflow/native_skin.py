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
from dataclasses import dataclass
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
# Only positively verified externally prepared layouts may be registered.
# A new Serato version MUST be checked on that actual version before adding it.
VERIFIED_LAYOUTS = {VERSION: LAYOUT}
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
    def __init__(self,message,code="unsafe",details=None):
        super().__init__(message)
        self.code=code
        self.details=details or {}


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


def canonical_staged_source(path: Path) -> Path:
    """Normalize only macOS's system-owned /var/folders temporary input alias.

    Foundation can return /var even after URL.resolvingSymlinksInPath().
    Never resolve arbitrary symlinks: regular() still checks every component
    of the resulting path, including the PNG itself. Targets, cache files and
    backups still use the strict unmodified path checks.
    """
    p = absolute(path)
    if sys.platform == "darwin" and p.parts[:3] == ("/", "var", "folders"):
        alias = Path("/var")
        st = alias.lstat()
        if (stat.S_ISLNK(st.st_mode) and st.st_uid == 0
                and os.readlink(alias) in ("private/var", "/private/var")):
            return Path("/private").joinpath(*p.parts[1:])
    return p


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
    cache_count: int = 0
    reference_cache_count: int = 0
    orphan_image_count: int = 0

    @property
    def assets(self):
        return {k:v for k,v in (("background",self.background),("platter",self.platter)) if v}


def installed_version(app: Path = APP) -> str:
    info = plistlib.loads(regular(absolute(app)/"Contents"/"Info.plist",2*1024*1024))
    version = info.get("CFBundleShortVersionString") if isinstance(info,dict) else None
    if (not isinstance(info,dict) or info.get("CFBundleIdentifier") != "com.serato.seratodj"
            or not isinstance(version,str) or not re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,3}",version)):
        raise SkinError("Serato 安装信息不匹配 / Invalid Serato installation identity")
    return version


def find_references(home: Path, app: Path = APP) -> Prepared:
    """Discover exact existing references; do not infer or create them."""
    home = absolute(home)
    try:
        version = installed_version(app)
    except (OSError,ValueError,plistlib.InvalidFileException,SkinError) as e:
        code="app_missing" if safe_path(absolute(app),allow_missing=True) is None else "app_invalid"
        raise SkinError(f"无法验证 Serato 安装 / Cannot verify Serato installation: {e}",code) from e
    layout_id = VERIFIED_LAYOUTS.get(version)
    if not layout_id or version != VERSION:
        raise SkinError(f"Serato {version} 未验证，禁止原生写入 / Unsupported Serato version; no native writes","version_unsupported")
    directory = home/"Library"/"Application Support"/layout_id
    cache = home/"Library"/"Caches"/"serato"/"seratodj"/"qmlcache"
    for path,code in ((cache,"cache_missing"),(directory,"layout_missing")):
        try: st=safe_path(path,allow_missing=True)
        except SkinError as e:
            raise SkinError(f"已准备路径不安全 / Unsafe prepared path: {e}","unsafe") from e
        if st is None or not stat.S_ISDIR(st.st_mode):
            if code=="cache_missing":
                message="缺少 Serato 缓存；正常打开并退出 Serato 后重新检测。不会自动生成换肤引用 / No runtime cache; reopen and quit Serato, then recheck"
            else:
                message="未发现已准备的原生主题目录；原版 Serato 不能由本工具自动初始化 / No prepared theme directory; stock initialization unsupported"
            raise SkinError(message,code)
    refs = set()
    total = count = reference_cache_count = 0
    try:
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
            found=referenced_assets(data,directory)
            if found: reference_cache_count+=1
            refs.update(found)
    except (SkinError,OSError) as e:
        raise SkinError(f"缓存引用无法安全读取 / Cannot safely read existing references: {e}","cache_unreadable") from e
    background = directory/"background.png" if "background.png" in refs else None
    platter_names = sorted(name for name in refs if asset_name("platter",name))
    platter = directory/platter_names[0] if len(platter_names)==1 else None
    # Count leftover files without inspecting their contents. Their presence
    # does not prove an active native reference, and we never overwrite them.
    orphan_images=0
    try:
        for i,p in enumerate(directory.iterdir()):
            if i>=MAX_CACHE_COUNT:break
            if (asset_name("background",p.name) or asset_name("platter",p.name)) and p.name not in refs:
                if stat.S_ISREG(p.lstat().st_mode): orphan_images+=1
    except OSError: pass
    details=dict(cache_count=count,reference_cache_count=reference_cache_count,
                 orphan_image_count=orphan_images)
    if not background and not platter:
        raise SkinError("当前 Serato 没有已验证的原生 PNG 引用。残留图片不是可用皮肤；原版初始化仍未验证，不能通过修复创建引用。预览与导出仍可使用 / No verified native PNG references; a leftover wallpaper alone cannot activate a skin. Stock initialization unverified; preview/export remain available.","no_references",details)
    return Prepared(directory,background,platter,len(platter_names)>1,count,reference_cache_count,orphan_images)


def detect(home: Path, app: Path = APP) -> Prepared:
    layout=find_references(home,app)
    # A stale reference must never be interpreted as a usable write target.
    for kind,path in layout.assets.items():
        if safe_path(path,allow_missing=True) is None:
            raise SkinError(f"已引用的 {kind} PNG 缺失 / Referenced PNG missing","asset_missing")
        try: validate_png(regular(path,MAX_IMAGE,single_link=True))
        except (SkinError,OSError) as e:
            raise SkinError(f"已引用的 {kind} PNG 无效或不安全 / Invalid or unsafe referenced PNG: {e}","asset_invalid") from e
    return layout


def empty_manifest():
    return {"schema":1,"serato_version":VERSION,"assets":{},"pending":None}


def valid_hash(value):
    return isinstance(value,str) and HASH_RE.fullmatch(value) is not None


def pending_entries(p):
    """Read a legacy single-asset journal or a v2 multi-asset journal."""
    if p is None:
        return []
    if not isinstance(p,dict):
        raise SkinError("未完成事务清单无效 / Invalid pending transaction")
    if "batch" in p:
        entries=p["batch"]
        if (set(p)!={"batch"} or not isinstance(entries,list) or
                not 1 <= len(entries) <= 2):
            raise SkinError("未完成事务清单无效 / Invalid pending transaction")
        return entries
    return [p]


def validate_manifest(m):
    if (not isinstance(m,dict) or type(m.get("schema")) is not int or m.get("schema")!=1 or
            "pending" not in m or m.get("serato_version")!=VERSION or not isinstance(m.get("assets"),dict)):
        raise SkinError("备份清单无效 / Invalid backup manifest")
    for kind,item in m["assets"].items():
        if (not isinstance(item,dict) or not asset_name(kind,item.get("filename")) or
            not valid_hash(item.get("original_hash")) or not valid_hash(item.get("last_hash"))):
            raise SkinError("备份清单条目无效 / Invalid backup entry")
    seen=set()
    for p in pending_entries(m.get("pending")):
        if (not isinstance(p,dict) or not isinstance(p.get("kind"),str) or
            p.get("kind") not in m["assets"] or p["kind"] in seen or
            not asset_name(p.get("kind"),p.get("filename")) or
            not valid_hash(p.get("before_hash")) or not valid_hash(p.get("after_hash")) or
            p["filename"]!=m["assets"][p["kind"]]["filename"] or
            p["before_hash"]!=m["assets"][p["kind"]]["last_hash"]):
            raise SkinError("未完成事务清单无效 / Invalid pending transaction")
        seen.add(p["kind"])
    return m


class NativeSkin:
    def __init__(self, home: Path | None = None, app: Path = APP, guard=lambda:None, state_override=None):
        self.home=absolute(home or Path.home())
        self.app=absolute(app)
        self.base_state=self.home/"Library"/"Application Support"/"DJ NB"/"NativeSkin"
        self.state=self.base_state
        if state_override is not None:
            candidate=absolute(state_override)
            if self.base_state not in candidate.parents:
                raise SkinError("本机配置图片备份目录无效 / Invalid local profile image state")
            self.state=candidate
        self.manifest=self.state/"manifest.json"
        self.guard=guard

    def check_assets(self,m,layout):
        """Read-only preflight. Return dimensions and recoverable missing files.

        Existing files are never clobbered by repair. Missing files require a
        previous DJ NB manifest, exact current external reference and validated
        blob of last_hash (or the journal before_hash).
        """
        missing={}
        dimensions={}
        entries={p["kind"]:p for p in pending_entries(m["pending"])}
        for kind,entry in m["assets"].items():
            try: self.get_blob(kind,entry["original_hash"])
            except (SkinError,OSError) as e:
                raise SkinError(f"原始备份无效 / Original backup invalid: {e}","backup_invalid") from e
            path=layout.assets.get(kind)
            if path is None or path.name!=entry["filename"]:
                raise SkinError("引用已改变，需手动检查 / Prepared reference changed","reference_changed")
            if kind in entries:
                try: self.get_blob(kind,entries[kind]["before_hash"])
                except (SkinError,OSError) as e:
                    raise SkinError(f"待恢复备份无效 / Recovery backup invalid: {e}","backup_invalid") from e
        for kind,path in layout.assets.items():
            entry=m["assets"].get(kind)
            pending=entries.get(kind)
            try: st=safe_path(path,allow_missing=True)
            except (SkinError,OSError) as e:
                raise SkinError(f"目标路径不安全 / Unsafe target path: {e}","asset_invalid") from e
            if st is None:
                if not entry:
                    raise SkinError(f"已引用的 {kind} PNG 缺失，且没有可信备份 / Referenced PNG missing; no known backup","asset_missing")
                expected=pending["before_hash"] if pending else entry["last_hash"]
                try: data=self.get_blob(kind,expected)
                except (SkinError,OSError) as e:
                    raise SkinError(f"已引用的 {kind} PNG 缺失，无对应版本可信备份 / Referenced PNG missing; matching backup unavailable","asset_missing") from e
                missing[kind]=(path,data)
                continue
            try:
                data=regular(path,MAX_IMAGE,single_link=True)
                dimensions[kind]=validate_png(data)
            except (SkinError,OSError) as e:
                raise SkinError(f"已引用的 {kind} PNG 无效或不安全 / Invalid or unsafe referenced PNG: {e}","asset_invalid") from e
            if entry:
                acceptable={entry["last_hash"]}
                if pending: acceptable.add(pending["after_hash"])
                if digest(data) not in acceptable:
                    raise SkinError("检测到外部图像改动，禁用写入 / Foreign modification","foreign_modification")
        return dimensions,missing

    def inspect(self):
        """Read-only. No lock, directory creation or journal recovery."""
        info=empty_report()
        try:
            info["version"]=installed_version(self.app)
            info["version_verified"]=info["version"] == VERSION and VERSION in VERIFIED_LAYOUTS
        except (SkinError,OSError,ValueError,plistlib.InvalidFileException):
            pass
        try:
            m,_=self.load()
            info["has_backup"]=bool(m["assets"])
            info["backup_scope"]="prepared_assets" if m["assets"] else "none"
            info["pending"]=m["pending"] is not None
        except (SkinError,OSError,ValueError) as e:
            info.update(ok=False,message=str(e),diagnosis_code="backup_invalid")
            return info
        try:
            layout=find_references(self.home,self.app)
            dimensions,missing=self.check_assets(m,layout)
            info.update(prepared=not missing,native_route="prepared_repair" if missing else "prepared_assets",
                        cache_count=layout.cache_count,reference_cache_count=layout.reference_cache_count,
                        orphan_image_count=layout.orphan_image_count,background="background" in dimensions,
                        platter="platter" in dimensions,
                        platter_experimental="platter" in dimensions,
                        backup_complete=not missing and bool(m["assets"]) and set(layout.assets)==set(m["assets"]))
            for kind,dims in dimensions.items():
                info[kind+"_width"],info[kind+"_height"]=dims
            info["background_regions_baked"]=info["prepared"] and info["background"]
            if missing:
                info.update(diagnosis_code="asset_missing",repair_available=True,repair_action="recreate",
                            message="已引用 PNG 缺失，可以从匹配的可信备份重建 / Referenced PNG missing; exact backup can recreate it")
            elif info["pending"]:
                info.update(diagnosis_code="recovery_pending",repair_available=True,repair_action="recover",
                            message="存在待恢复事务；可以安全回滚 / Interrupted DJ NB transaction can be recovered")
            elif (not info["backup_complete"] or
                  any(safe_path(self.blob_path(kind,entry["last_hash"]),allow_missing=True) is None
                      for kind,entry in m["assets"].items())):
                info.update(diagnosis_code="ready",repair_available=True,repair_action="snapshot",
                            message="检测到已准备的 Serato 图像路径；可安全备份 / Prepared image references found; snapshot available")
            else:
                info.update(diagnosis_code="ready",message="检测到已准备的 Serato 图像路径 / Prepared image references found")
            if layout.platter_ambiguous:
                info["message"]+="；唱盘引用不唯一，禁用唱盘 / Ambiguous platter disabled"
        except (SkinError,OSError,ValueError,plistlib.InvalidFileException) as e:
            code=getattr(e,"code","unsafe")
            info.update(getattr(e,"details",{}))
            info.update(prepared=False,native_route="unavailable",backup_complete=False,background_regions_baked=False,
                        repair_available=False,repair_action="none",diagnosis_code=code,message=str(e))
            if code=="backup_invalid": info["has_backup"]=False
        return info

    def repair(self):
        """Explicit guarded repair of prepared references only: no cache writes.

        Reconstruction is create-only and uses exact manifest hash. No
        guessed PNG, path or factory resource is created. A partial repair
        leaves each recreated missing file at its already known hash.
        """
        self.guard()
        report=self.inspect()
        if not report["repair_available"]:
            if report["prepared"] and report["diagnosis_code"]=="ready":
                report["message"]="已就绪，无需修复 / Ready; no repair needed"
            else:
                report["ok"]=False
            return report
        with self.locked():
            self.guard()
            layout=find_references(self.home,self.app)
            m,sha=self.load()
            _,missing=self.check_assets(m,layout)
            # Entire plan was preflighted including all existing PNGs,
            # original hashes, journal hashes and exact references.
            for kind,(path,data) in missing.items():
                fresh=find_references(self.home,self.app)
                if self.path_for(fresh,kind,m["assets"][kind])!=path:
                    raise SkinError("修复前引用已改变 / Reference changed before repair","reference_changed")
                atomic_file(path,data,expected=None,limit=MAX_IMAGE,guard=self.guard)
                if digest(regular(path,MAX_IMAGE,single_link=True))!=digest(data):
                    raise SkinError("修复后校验失败 / Repair hash verification failed")
            layout=detect(self.home,self.app)
            had_pending=m["pending"] is not None
            m,sha=self.recover(m,sha,layout)
            self.transaction_many(m,sha,layout,{},snapshot_all=True)
        report=self.inspect()
        if not report["prepared"]:
            report["ok"]=False
            return report
        report["message"]=("修复完成：仅使用可信备份重建缺失 PNG 并检查已准备布局 / Recreated missing referenced PNG from exact backup" if missing
                           else "待恢复事务已回滚；备份已保留 / Interrupted transaction recovered" if had_pending
                           else "验证完成：已备份现有已准备 PNG；未修改 Serato 界面 / Prepared PNGs verified and snapshotted; no native changes")
        return report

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
        # Check again before even creating the DJ NB state/lock directory.
        self.guard()
        create_dirs(self.base_state)
        create_dirs(self.state)
        # All profile transitions and per-profile image adapters share a
        # single global NativeSkin lock, even when backups are independent.
        lock=self.base_state/"operation.lock"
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

    def verify_layout(self, layout, kind, entry):
        # Recheck the precise read-only reference before each asset write.
        fresh=detect(self.home,self.app)
        if self.path_for(fresh,kind,entry)!=self.path_for(layout,kind,entry):
            raise SkinError("应用前引用已变化 / Reference changed before write")

    def recover(self,m,sha,layout):
        """Rollback all interrupted members, but only if every hash is ours."""
        entries=pending_entries(m["pending"])
        if not entries:
            return m,sha
        rollback=[]
        # Validate all managed files and all original backups first; never
        # partially roll back another asset when one is changed externally.
        for kind,entry in m["assets"].items():
            path=self.path_for(layout,kind,entry)
            self.get_blob(kind,entry["original_hash"])
            actual=digest(regular(path,MAX_IMAGE,single_link=True))
            pending=next((p for p in entries if p["kind"]==kind),None)
            if pending is None:
                if actual!=entry["last_hash"]:
                    raise SkinError("待恢复图像有外部修改，未覆盖 / Pending journal has foreign modification")
                continue
            before=self.get_blob(kind,pending["before_hash"])
            if actual==pending["after_hash"] and actual!=pending["before_hash"]:
                rollback.append((kind,entry,path,before,actual))
            elif actual!=pending["before_hash"]:
                raise SkinError("待恢复图像有外部修改，未覆盖 / Pending journal has foreign modification")
        for kind,entry,path,before,actual in rollback:
            self.guard()
            self.verify_layout(layout,kind,entry)
            atomic_file(path,before,expected=actual,limit=MAX_IMAGE,guard=self.guard)
            if digest(regular(path,MAX_IMAGE,single_link=True))!=entry["last_hash"]:
                raise SkinError("恢复后校验失败 / Rollback hash verification failed")
        m["pending"]=None
        return m,self.save(m,sha)

    def transaction_many(self,m,sha,layout,requested,*,snapshot_all=False):
        """Backup and journal every requested asset before any native writes.

        A durable pending batch is rolled back as a group on failure or next
        launch. A process crash during rollback leaves the journal intact, so
        it can safely retry members already restored as well as remaining ones.
        """
        if m["pending"] is not None:
            raise SkinError("请先完成待恢复事务 / Recovery pending")
        self.guard()
        # All previously managed assets must still match previous known hashes.
        for k,entry in m["assets"].items():
            self.current(layout,k,entry)
            self.get_blob(k,entry["original_hash"])
        for k in requested:
            self.path_for(layout,k)
        old_assets=set(m["assets"])
        kinds=set(layout.assets) if snapshot_all else set(requested)
        before_data={}
        for kind in sorted(kinds):
            entry=m["assets"].get(kind)
            path,before=self.current(layout,kind,entry)
            before_hash=digest(before)
            if entry is None:
                # Snapshot precisely the existing prepared image, not an
                # asserted stock Serato image. Hash-verify the saved bytes.
                self.store_blob(kind,before)
                entry={"filename":path.name,"original_hash":before_hash,"last_hash":before_hash}
                m["assets"][kind]=entry
            if snapshot_all:
                self.store_blob(kind,before)
            before_data[kind]=(path,before,before_hash)
        journal=[]
        for kind,new in requested.items():
            path,before,before_hash=before_data[kind]
            after_hash=digest(new)
            if before_hash==after_hash:
                continue
            self.store_blob(kind,before)
            # Keep exact replacement bytes for create-only missing-file repair.
            self.store_blob(kind,new)
            journal.append({"kind":kind,"filename":path.name,
                            "before_hash":before_hash,"after_hash":after_hash})
        # Verify every prepared original backup before any atomically published
        # image replacement. Preserve legacy single-member journal encoding.
        for k,entry in m["assets"].items():
            self.get_blob(k,entry["original_hash"])
        if not journal:
            return (self.save(m,sha) if set(m["assets"])!=old_assets else sha),0
        m["pending"]=journal[0] if len(journal)==1 else {"batch":journal}
        pending_sha=self.save(m,sha)
        try:
            for p in journal:
                kind=p["kind"]; entry=m["assets"][kind]; path=before_data[kind][0]
                self.verify_layout(layout,kind,entry)
                atomic_file(path,requested[kind],expected=p["before_hash"],limit=MAX_IMAGE,guard=self.guard)
                if digest(regular(path,MAX_IMAGE,single_link=True))!=p["after_hash"]:
                    raise SkinError("写入后校验失败 / Replacement hash verification failed")
            m["pending"]=None
            for p in journal:
                m["assets"][p["kind"]]["last_hash"]=p["after_hash"]
            return self.save(m,pending_sha),len(journal)
        except Exception as original_error:
            try:
                disk,disksha=self.load()
                if disk["pending"] is not None:
                    self.recover(disk,disksha,detect(self.home,self.app))
                elif all(disk["assets"].get(p["kind"],{}).get("last_hash")==p["after_hash"]
                         and digest(regular(before_data[p["kind"]][0],MAX_IMAGE,single_link=True))==p["after_hash"]
                         for p in journal):
                    return disksha,len(journal)
            except Exception as recovery_error:
                raise SkinError(f"操作失败；保留待恢复事务 / Recovery pending: {recovery_error}") from original_error
            raise SkinError(f"操作已停止，原图已保留或恢复 / Operation stopped safely: {original_error}") from original_error

    def apply(self,kind,source):
        return self.apply_theme({kind:source})

    def apply_theme(self,sources):
        if not sources or any(kind not in ("background","platter") for kind in sources):
            raise SkinError("不支持目标区域 / Unsupported image kind")
        self.guard()
        requested={}
        for kind,source in sources.items():
            data=regular(canonical_staged_source(source),MAX_IMAGE,single_link=True)
            validate_png(data,normalized=True)
            requested[kind]=data
        layout=detect(self.home,self.app)
        for kind in requested:
            self.path_for(layout,kind)
        with self.locked():
            self.guard()
            layout=detect(self.home,self.app)
            m,sha=self.load(); m,sha=self.recover(m,sha,layout)
            _,changed=self.transaction_many(m,sha,layout,requested,snapshot_all=True)
        info=self.inspect()
        info["message"]="图片已应用；重新打开 Serato 查看 / Image applied; reopen Serato" if changed else "图片相同，无需更改 / No change"
        if "platter" in requested:
            info["message"]+="；共享唱盘仍是实验功能 / Shared platter experimental"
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
            _,count=self.transaction_many(m,sha,layout,prepared)
        info=self.inspect()
        info["message"]=f"已还原 {count} 项；原始备份已保留 / Restored {count}; originals retained"
        return info


def empty_report():
    # Capability flags describe the exact verified native operation, not
    # preview-only artwork or global settings in a rendered mockup.
    return {"ok":True,"message":"","version":"","version_verified":False,
            "prepared":False,"has_backup":False,"background":False,"platter":False,
            "platter_experimental":False,"pending":False,"backup_scope":"none",
            "backup_complete":False,"factory_stock_backup":False,
            "native_theme_color":False,"independent_platters":False,
            "region_opacity_native":False,"background_regions_baked":False,
            "background_width":None,"background_height":None,
            "platter_width":None,"platter_height":None,
            "diagnosis_code":"unknown","repair_available":False,"repair_action":"none",
            "stock_initialization_supported":False,"native_route":"unavailable",
            "stock_initialization_reason":"未验证原版 Serato 加载自定义主题的官方接口；现有 PNG 适配不能创建原生引用 / No verified stock theme-loading interface; prepared PNG adapter cannot create native references",
            "native_platter_text_color":False,
            "native_platter_pointer_color":False,
            "cache_count":None,"reference_cache_count":None,"orphan_image_count":None}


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
        commands.add_parser("repair",add_help=False)
        for profile_command in ("profile-capture-stock","profile-capture-prepared","profile-activate","profile-restore","profile-recover","profile-finalize-stock"):
            profile_parser=commands.add_parser(profile_command,add_help=False)
            profile_parser.add_argument("--confirmed",action="store_true")
        apply=commands.add_parser("apply",add_help=False)
        group=apply.add_mutually_exclusive_group(required=True)
        group.add_argument("--background");group.add_argument("--platter")
        theme=commands.add_parser("apply-theme",add_help=False)
        theme.add_argument("--background");theme.add_argument("--platter")
        restore=commands.add_parser("restore",add_help=False)
        group=restore.add_mutually_exclusive_group()
        group.add_argument("--background",action="store_true");group.add_argument("--platter",action="store_true")
        args=parser.parse_args(argv)
        if sys.platform!="darwin":raise SkinError("原生换肤仅支持 macOS / macOS only")
        from .native_profile import NativeProfile
        adapter=NativeSkin(guard=ensure_apps_closed)
        profile=NativeProfile(home=adapter.home,app=adapter.app,guard=ensure_apps_closed)
        explicit=args.command.startswith("profile-")
        if explicit:
            if args.command=="profile-capture-stock":profile_info=profile.capture_stock(args.confirmed)
            elif args.command=="profile-capture-prepared":profile_info=profile.capture_prepared(args.confirmed)
            elif args.command=="profile-activate":profile_info=profile.switch("prepared",args.confirmed)
            elif args.command=="profile-restore":profile_info=profile.switch("stock",args.confirmed)
            elif args.command=="profile-finalize-stock":profile_info=profile.finalize_stock(args.confirmed)
            else:profile_info=profile.recover(args.confirmed)
        else:
            profile_info=profile.inspect()
        # Independent image backup namespace only for a verified complete
        # local profile. Unknown or interrupted profile states fail closed.
        profile_blocked=profile_info.get("profile_pending") or (
            profile_info.get("profile_stock_saved") and not profile_info.get("ok"))
        if profile_info.get("profile_state")=="prepared":
            state=profile.image_state_path()
            if state is not None:
                adapter=NativeSkin(home=adapter.home,app=adapter.app,guard=ensure_apps_closed,state_override=state)
        if explicit or args.command=="inspect":
            result=adapter.inspect()
            if explicit:
                result.update(ok=profile_info["ok"],message=profile_info["profile_message"])
            if profile_blocked:
                result.update(prepared=False,repair_available=False,repair_action="none",
                              message=profile_info["profile_message"])
        elif profile_blocked:
            raise SkinError(profile_info["profile_message"],"profile_blocked")
        elif args.command=="repair":result=adapter.repair()
        elif args.command=="apply":
            result=adapter.apply("background",args.background) if args.background else adapter.apply("platter",args.platter)
        elif args.command=="apply-theme":
            result=adapter.apply_theme({k:v for k,v in (("background",args.background),("platter",args.platter)) if v})
        else:
            result=adapter.restore("background" if args.background else "platter" if args.platter else None)
        result.update({k:v for k,v in profile_info.items() if k.startswith("profile_") or k=="local_profile_only"})
        emit_result(result)
        return 0 if result["ok"] else 1
    except (SkinError,OSError,ValueError,plistlib.InvalidFileException,subprocess.SubprocessError) as e:
        report=empty_report();report.update(ok=False,message=str(e),diagnosis_code=getattr(e,"code","unsafe"));emit_result(report)
        return 1


if __name__=="__main__":
    raise SystemExit(main())
