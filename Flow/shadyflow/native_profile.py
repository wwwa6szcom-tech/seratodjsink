"""Local, explicitly captured Serato skin-state profiles.

This module never generates or alters compiled QML data. It can only replay
a bounded set of exact bytes captured from this machine's user-confirmed
stock and successfully prepared active cache, with compatible signed app
identity and exact selected anchor bytes. Other caches are not restored. No import/export or seed
bundling is provided. Initial preparation itself is not implemented here.
"""
from __future__ import annotations

import argparse
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys

from . import native_skin as ns

MAX_PROFILE = 2 * 1024 * 1024
MAX_BINARY = 1024 * 1024 * 1024
MAX_ANCHORS = 2
CACHE_NAME = re.compile(r"[A-Za-z0-9_.-]{1,200}\.(?:qmlc|jsc|mjsc)\Z")
MACHINE_RE = re.compile(r'"IOPlatformUUID"\s*=\s*"([0-9a-fA-F-]{36})"')
BUNDLE_NAME = re.compile(r"[A-Za-z0-9 _.-]{1,128}\Z")


class ProfileError(ns.SkinError):
    pass


def reject(message):
    raise ProfileError(message, "profile_blocked")


def binary_identity(path):
    """Bounded streaming hash of a regular, non-symlink executable."""
    st = ns.safe_path(path)
    if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1 or st.st_size > MAX_BINARY:
        reject("Unsafe application identity file")
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    with os.fdopen(os.open(path, flags), "rb") as fd:
        first = os.fstat(fd.fileno())
        if (st.st_dev, st.st_ino) != (first.st_dev, first.st_ino):
            reject("Application identity changed while opening")
        h = hashlib.sha256()
        size = 0
        for chunk in iter(lambda: fd.read(1024 * 1024), b""):
            size += len(chunk)
            if size > MAX_BINARY:
                reject("Application identity size exceeded")
            h.update(chunk)
        last = os.fstat(fd.fileno())
    if (first.st_size, first.st_mtime_ns, first.st_ctime_ns) != (last.st_size, last.st_mtime_ns, last.st_ctime_ns):
        reject("Application identity changed while reading")
    if size != first.st_size:
        reject("Application identity read incomplete")
    # Executable mtime matters for resource-backed QML cache validation.
    return {"sha": h.hexdigest(), "size": size, "mtime_ns": first.st_mtime_ns}


def verified_machine():
    if sys.platform != "darwin":
        reject("Profiles require an actual Mac")
    result = subprocess.run(["/usr/sbin/ioreg", "-rd1", "-c", "IOPlatformExpertDevice"],
                            capture_output=True, timeout=10, check=True, text=True)
    match = MACHINE_RE.search(result.stdout)
    if not match:
        reject("Could not verify local machine identity")
    # Never persist or report the raw hardware identifier.
    return ns.digest(("DJNB native-profile machine v1:" + match.group(1).lower()).encode())


def signature_ok(app):
    if sys.platform != "darwin":
        reject("Profiles require an actual Mac")
    result = subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30)
    if result.returncode != 0:
        reject("Serato signature verification failed")


def safe_name(name):
    return isinstance(name, str) and not name.startswith(".") and CACHE_NAME.fullmatch(name) is not None


def meta(data, st):
    return {"sha": ns.digest(data), "size": len(data), "mode": stat.S_IMODE(st.st_mode),
            "uid": st.st_uid, "gid": st.st_gid}


def valid_meta(value):
    return (isinstance(value, dict) and set(value) == {"sha", "size", "mode", "uid", "gid"}
            and ns.valid_hash(value["sha"]) and all(type(value[k]) is int for k in
                ("size", "mode", "uid", "gid")) and 0 < value["size"] <= ns.MAX_CACHE_FILE
            and 0 <= value["mode"] <= 0o777 and value["uid"] >= 0 and value["gid"] >= 0)


class NativeProfile:
    def __init__(self, home=None, app=ns.APP, guard=ns.ensure_apps_closed,
                 machine=verified_machine, signature=signature_ok):
        self.home = ns.absolute(home or Path.home())
        self.app = ns.absolute(app)
        self.guard = guard
        self.machine = machine
        self.signature = signature
        self.cache = self.home / "Library/Caches/serato/seratodj/qmlcache"
        self.layout = self.home / "Library/Application Support" / ns.LAYOUT
        self.state = self.home / "Library/Application Support/DJ NB/NativeProfile"
        self.manifest = self.state / "profile.json"

    def identity(self):
        version = ns.installed_version(self.app)
        if version != ns.VERSION:
            reject("Only verified Serato 4.0.0 build is eligible")
        self.signature(self.app)
        raw = ns.regular(self.app / "Contents/Info.plist", 2 * 1024 * 1024)
        info = plistlib.loads(raw)
        exe = info.get("CFBundleExecutable")
        build = info.get("CFBundleVersion")
        if (not isinstance(exe, str) or not BUNDLE_NAME.fullmatch(exe)
                or exe in (".", "..") or not isinstance(build, str) or build != "4.0.0.2697"):
            reject("Unverified Serato bundle build or executable identity")
        files = {
            "executable": binary_identity(self.app/"Contents/MacOS"/exe),
            "QtCore": binary_identity(self.app/"Contents/qt/lib/QtCore.framework/Versions/A/QtCore"),
            "QtQml": binary_identity(self.app/"Contents/qt/lib/QtQml.framework/Versions/A/QtQml"),
            "QtQuick": binary_identity(self.app/"Contents/qt/lib/QtQuick.framework/Versions/A/QtQuick"),
        }
        machine = self.machine()
        if not ns.valid_hash(machine):
            reject("Unverified local machine identity")
        return {"bundle": info["CFBundleIdentifier"], "version": version, "build": build,
                "plist": ns.digest(raw), "app_path": str(self.app), "home_path": str(self.home),
                "machine": machine, "files": files}

    def inventory(self):
        """Read exact active cache bytes and metadata; no cache decoding."""
        if not stat.S_ISDIR(ns.safe_path(self.cache).st_mode):
            reject("Runtime cache directory unavailable")
        result = {}
        total = 0
        for path in sorted(self.cache.iterdir()):
            if path.suffix.lower() not in (".qmlc", ".jsc", ".mjsc"):
                continue
            if not safe_name(path.name) or len(result) >= ns.MAX_CACHE_COUNT:
                reject("Unsafe or excessive cache filename")
            st = ns.safe_path(path)
            data = ns.regular(path, ns.MAX_CACHE_FILE, single_link=True)
            final = ns.safe_path(path)
            if (st.st_dev, st.st_ino, st.st_mode, st.st_uid, st.st_gid, st.st_mtime_ns, st.st_ctime_ns) != (
                    final.st_dev, final.st_ino, final.st_mode, final.st_uid, final.st_gid,
                    final.st_mtime_ns, final.st_ctime_ns):
                reject("Cache metadata changed during capture")
            if st.st_uid != os.getuid() or stat.S_IMODE(st.st_mode) > 0o777:
                reject("Cache is not an ordinary current-user file")
            total += len(data)
            if total > ns.MAX_CACHE_TOTAL or not data:
                reject("Empty or excessive runtime cache")
            result[path.name] = (meta(data, st), data)
        if not result:
            reject("No active runtime cache")
        return result

    @staticmethod
    def metadata(inv):
        return {name: entry[0] for name, entry in inv.items()}

    def references(self, data):
        # Exact known external PNG file URLs only. No compilation-unit parsing.
        return ns.referenced_assets(data, self.layout)

    def blob_path(self, sha):
        if not ns.valid_hash(sha):
            reject("Invalid local snapshot key")
        return self.state / ("cache-" + sha + ".bin")

    def private_path(self, path):
        st = ns.safe_path(path)
        if st.st_uid != os.getuid() or stat.S_IMODE(st.st_mode) & 0o077:
            reject("Local profile is not private to this user")
        return st

    def blob(self, sha, size):
        path = self.blob_path(sha)
        self.private_path(self.state)
        self.private_path(path)
        data = ns.regular(path, ns.MAX_CACHE_FILE, single_link=True)
        if ns.digest(data) != sha or len(data) != size:
            reject("Local snapshot hash mismatch")
        return data

    def store(self, data):
        sha = ns.digest(data)
        path = self.blob_path(sha)
        if ns.safe_path(path, allow_missing=True) is None:
            ns.atomic_file(path, data, expected=None, limit=ns.MAX_CACHE_FILE, guard=self.guard)
        self.blob(sha, len(data))

    def validate(self, m):
        if (not isinstance(m, dict) or set(m) != {"schema","identity","stock","anchors","assets","pending"}
                or type(m.get("schema")) is not int or m.get("schema") != 1
                or not isinstance(m.get("identity"), dict)
                or not isinstance(m.get("stock"), dict)
                or not 1 <= len(m["stock"]) <= ns.MAX_CACHE_COUNT
                or not isinstance(m.get("anchors"), dict)
                or len(m["anchors"]) > MAX_ANCHORS
                or not isinstance(m.get("assets"), dict)
                or m.get("pending") not in (None, "stock", "prepared")):
            reject("Invalid local profile manifest")
        for name, entry in m["stock"].items():
            if not safe_name(name) or not valid_meta(entry):
                reject("Invalid stock snapshot entry")
        for name, entry in m["anchors"].items():
            if (name not in m["stock"] or not name.endswith(".qmlc") or not valid_meta(entry)
                    or entry["sha"] == m["stock"][name]["sha"]
                    or any(entry[k] != m["stock"][name][k] for k in ("mode", "uid", "gid"))):
                reject("Invalid prepared anchor")
        for name, entry in m["assets"].items():
            if (not isinstance(entry, dict) or set(entry) != {"kind","sha"}
                    or not ns.asset_name(entry["kind"], name) or not ns.valid_hash(entry["sha"])):
                reject("Invalid prepared image reference")
        if not m["anchors"]:
            if m["assets"] or m["pending"] is not None:
                reject("Invalid incomplete capture")
        elif (set(e["kind"] for e in m["assets"].values()) != {"background","platter"}
              or len(m["assets"]) != 2):
            reject("Both known prepared image references required")
        return m

    def load(self):
        if ns.safe_path(self.manifest, allow_missing=True) is None:
            return None, None
        self.private_path(self.state)
        self.private_path(self.manifest)
        raw = ns.regular(self.manifest, MAX_PROFILE, single_link=True)
        return self.validate(json.loads(raw)), ns.digest(raw)

    def save(self, m, expected):
        self.validate(m)
        raw = json.dumps(m, sort_keys=True, separators=(",", ":")).encode()
        if len(raw) > MAX_PROFILE:
            reject("Local profile manifest size exceeded")
        ns.atomic_file(self.manifest, raw, expected=expected, limit=MAX_PROFILE, guard=self.guard)
        return ns.digest(raw)

    @contextmanager
    def locked(self):
        # Use existing native skin operation lock to serialize both kinds of
        # work; state here contains only the user's captured snapshots.
        import fcntl
        self.guard()
        ns.create_dirs(self.state)
        self.private_path(self.state)
        lock = ns.NativeSkin(self.home, self.app, guard=self.guard)
        with lock.locked():
            self.guard()
            path = self.state / "profile.lock"
            ns.safe_path(path, allow_missing=True)
            fd = os.open(path, os.O_RDWR | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0), 0o600)
            try:
                st = os.fstat(fd)
                if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1 or st.st_uid != os.getuid():
                    reject("Unsafe profile lock")
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                self.guard()
                yield
            finally:
                os.close(fd)

    def require_identity(self, m):
        if self.identity() != m["identity"]:
            reject("Serato build, Qt runtime, machine, or application provenance changed")

    def capture_stock(self, confirmed=False):
        if not confirmed:
            reject("Explicit user confirmation of observed stock UI required")
        self.guard()
        identity = self.identity()
        inv = self.inventory()
        if any(self.references(data) for _, data in inv.values()):
            reject("Prepared references still active; stock capture refused")
        if self.load()[0] is not None:
            reject("Existing profile cannot be overwritten")
        with self.locked():
            if self.load()[0] is not None or self.identity() != identity or self.metadata(self.inventory()) != self.metadata(inv):
                reject("Capture changed before snapshot")
            for _, data in inv.values():
                self.store(data)
            if self.identity() != identity or self.metadata(self.inventory()) != self.metadata(inv):
                reject("Capture changed during snapshot")
            m = {"schema": 1, "identity": identity, "stock": self.metadata(inv),
                 "anchors": {}, "assets": {}, "pending": None}
            self.save(m, None)
        return self.inspect()

    def image_state(self, names):
        result = {}
        for name in sorted(names):
            kind = "background" if name == "background.png" else "platter"
            if not ns.asset_name(kind, name):
                reject("Unknown prepared image reference")
            data = ns.regular(self.layout/name, ns.MAX_IMAGE, single_link=True)
            ns.validate_png(data)
            result[name] = {"kind": kind, "sha": ns.digest(data)}
        return result

    def prepared_candidate(self, m, inv):
        """Select ONLY exact external reference anchors, not unrelated cache churn."""
        current = self.metadata(inv)
        changed = [name for name in sorted(current) if self.references(inv[name][1])]
        if not 1 <= len(changed) <= MAX_ANCHORS:
            reject("Prepared reference anchor count is outside bounded profile scope")
        refs = set()
        for name in changed:
            if name not in m["stock"]:
                reject("Prepared anchor has no exact stock counterpart")
            old = m["stock"][name]
            new = current[name]
            if (not name.endswith(".qmlc") or new["sha"] == old["sha"]
                    or any(new[k] != old[k] for k in ("mode", "uid", "gid"))):
                reject("Prepared reference anchor metadata or bytes are unverifiable")
            if self.references(self.blob(old["sha"], old["size"])):
                reject("Stock snapshot contains prepared references")
            refs.update(self.references(inv[name][1]))
        assets = self.image_state(refs)
        if len(assets) != 2 or {e["kind"] for e in assets.values()} != {"background","platter"}:
            reject("Prepared capture requires exactly one background and one shared platter")
        ns.detect(self.home, self.app)
        return changed, assets

    def profile_id(self, m=None):
        if m is None:
            m, _ = self.load()
        if not m or not m["anchors"]:
            return None
        return ns.digest(json.dumps({"identity":m["identity"], "anchors":m["anchors"],
                                     "stock":{name:m["stock"][name] for name in m["anchors"]}},
                                    sort_keys=True,separators=(",",":")).encode())

    def image_state_path(self, m=None):
        """Validated active prepared profile image-backup directory."""
        if m is None:
            m, _ = self.load()
            if not m or not m["anchors"]:
                return None
            self.require_identity(m)
            self.verify_anchor_blobs(m)
            if m["pending"] is not None:
                reject("Recover interrupted native profile before editing PNGs")
            if self.current_state(m) != "prepared":
                return None
            self.verify_assets(m)
        profile_id = self.profile_id(m)
        return self.home/"Library/Application Support/DJ NB/NativeSkin/ProfileImages"/profile_id if profile_id else None

    def capture_prepared(self, confirmed=False):
        if not confirmed:
            reject("Explicit confirmation that prepared theme rendered in Serato required")
        self.guard()
        m, sha = self.load()
        if not m or m["anchors"] or m["pending"]:
            reject("A one-time stock snapshot must be captured first")
        self.require_identity(m)
        inv = self.inventory()
        current = self.metadata(inv)
        changed, assets = self.prepared_candidate(m, inv)
        refs = set(assets)
        with self.locked():
            disk, disksha = self.load()
            if disksha != sha or disk != m:
                reject("Profile changed during capture")
            self.require_identity(m)
            if self.metadata(self.inventory()) != current or self.image_state(refs) != assets:
                reject("Prepared state changed before capture")
            for name in changed:
                self.store(inv[name][1])
            m["anchors"] = {name: current[name] for name in changed}
            m["assets"] = assets
            self.require_identity(m)
            if self.metadata(self.inventory()) != current or self.image_state(refs) != assets:
                reject("Prepared state changed during capture")
            self.save(m, sha)
            # Retain only changed anchor bytes. Unrelated stock hashes remain
            # in the manifest as guards; their data are no longer needed.
            keep = {m["stock"][name]["sha"] for name in changed}
            keep.update(m["anchors"][name]["sha"] for name in changed)
            for name, entry in m["stock"].items():
                if entry["sha"] in keep:
                    continue
                path = self.blob_path(entry["sha"])
                try:
                    if ns.safe_path(path, allow_missing=True) is not None:
                        self.blob(entry["sha"], entry["size"])
                        path.unlink()
                except (OSError, ns.SkinError):
                    # A retained local staging blob is harmless; never remove
                    # unknown/nonmatching bytes or interfere with the profile.
                    pass
        return self.inspect()

    def expected(self, m, target):
        if target not in ("stock", "prepared"):
            reject("Invalid profile state")
        if target == "prepared":
            return m["anchors"]
        return {name:m["stock"][name] for name in m["anchors"]}

    def current_state(self, m, inv=None):
        inv = inv if inv is not None else self.inventory()
        anchors = set(m["anchors"])
        if not anchors.issubset(inv):
            reject("A selected cache anchor is missing")
        refs = {name for name,(_,data) in inv.items() if self.references(data)}
        if refs - anchors:
            reject("An additional unknown active prepared-reference anchor exists")
        current = {name:inv[name][0] for name in anchors}
        if current == self.expected(m, "stock"):
            return "stock"
        if current == self.expected(m, "prepared"):
            return "prepared"
        if m["pending"]:
            for name, entry in current.items():
                if entry not in (m["stock"][name], m["anchors"][name]):
                    reject("Foreign selected-anchor change during interrupted operation")
            return "mixed"
        reject("Active selected cache anchor has foreign changes; no overwrite")

    def verify_assets(self, m):
        current = self.image_state(m["assets"])
        native = ns.NativeSkin(self.home, self.app, guard=self.guard)
        native.state = self.image_state_path(m)
        native.manifest = native.state/"manifest.json"
        skin_manifest, _ = native.load()
        if skin_manifest["pending"] is not None:
            reject("Resolve pending image operation before profile switching")
        refs = set(m["assets"])
        for kind, entry in skin_manifest["assets"].items():
            if entry["filename"] not in refs:
                reject("Managed image reference no longer matches captured profile")
            native.get_blob(kind, entry["original_hash"])
            if current[entry["filename"]]["sha"] != entry["last_hash"]:
                reject("Foreign change to previously managed PNG")
        for name, original in m["assets"].items():
            if current[name] == original:
                continue
            entry = skin_manifest["assets"].get(original["kind"])
            if not entry or entry["filename"] != name or entry["last_hash"] != current[name]["sha"]:
                reject("Prepared PNG changed outside this adapter")

    def verify_anchor_blobs(self, m):
        refs = set()
        for name, prepared in m["anchors"].items():
            stock = m["stock"][name]
            old = self.blob(stock["sha"], stock["size"])
            new = self.blob(prepared["sha"], prepared["size"])
            if self.references(old) or not self.references(new):
                reject("Local anchor snapshots no longer prove stock/prepared distinction")
            refs.update(self.references(new))
        if refs != set(m["assets"]):
            reject("Local anchor references no longer match captured profile")

    def inspect(self):
        report = {"ok": True, "profile_stock_saved": False, "profile_prepared_saved": False,
                  "profile_state": "not_captured", "profile_target_count": 0,
                  "profile_can_capture_stock": False, "profile_can_capture_prepared": False,
                  "profile_can_activate": False, "profile_can_restore": False,
                  "profile_pending": False, "profile_stock_verified": False, "profile_can_finalize_stock": False,
                  "profile_message": "", "profile_id": None,
                  "stock_initialization_supported": False, "local_profile_only": True}
        try:
            # An unreadable existing profile must not silently fall back to
            # the legacy image namespace when its manifest is corrupt.
            report["profile_stock_saved"] = os.path.lexists(self.manifest)
            m, _ = self.load()
            if m is None:
                self.identity()
                inv = self.inventory()
                if any(self.references(data) for _,data in inv.values()):
                    report.update(profile_state="prepared_without_stock",
                                  profile_message="Restore stock visually before capturing once / 请先恢复原始界面，再首次捕获")
                else:
                    report.update(profile_can_capture_stock=True,
                                  profile_message="Confirm stock UI was visually restored / 请确认原版界面已恢复")
                return report
            report["profile_stock_saved"] = True
            self.require_identity(m)
            if not m["anchors"]:
                inv = self.inventory()
                report["profile_stock_verified"] = self.metadata(inv) == m["stock"]
                if any(self.references(data) for _,data in inv.values()):
                    self.prepared_candidate(m,inv)
                    report.update(profile_can_capture_prepared=True,profile_state="prepared_uncaptured",
                                  profile_message="Confirm the prepared wallpaper and platter actually rendered / 请确认已准备主题已实际显示")
                else:
                    report.update(profile_state="stock_captured",
                                  profile_message="Stock captured; prepare once and verify visible theme / 已捕获原始状态，请完成一次准备并确认界面")
                return report
            report.update(profile_prepared_saved=True,profile_id=self.profile_id(m),
                          profile_target_count=len(m["anchors"]),profile_pending=m["pending"] is not None)
            self.verify_anchor_blobs(m)
            inv = self.inventory()
            state = self.current_state(m, inv)
            # A stock appearance is an observable fact even if the old
            # external PNGs were removed by another tool. Never infer it from
            # the last saved theme selection or only the two reference anchors.
            exact_stock = state == "stock" and self.metadata(inv) == m["stock"]
            report["profile_stock_verified"] = exact_stock
            if exact_stock and m["pending"] == "stock":
                report.update(profile_state="stock", profile_can_finalize_stock=True,
                              profile_message="已核验原始界面，待完成本工具还原记录 / Stock verified; finalize local restore record")
                return report
            try:
                self.verify_assets(m)
            except (ValueError, OSError, ns.SkinError, subprocess.SubprocessError):
                if exact_stock:
                    report.update(profile_state="stock", profile_message="原始界面已恢复，自定义图片引用失效 / Stock restored; prepared references unavailable")
                    return report
                raise
            report.update(profile_state="recovery_pending" if m["pending"] else state,
                          profile_can_activate=not m["pending"] and state=="stock",
                          profile_can_restore=not m["pending"] and state=="prepared",
                          profile_message="Exact user-local reference anchors only; theme color may remain unchanged / 仅恢复本机已验证壁纸和唱盘引用，主题色不保证还原")
            return report
        except (ValueError, OSError, ns.SkinError, subprocess.SubprocessError) as e:
            report.update(ok=False, profile_state="foreign", profile_message=str(e))
            return report

    @staticmethod
    def opposite(target):
        return "prepared" if target == "stock" else "stock"

    def publish_to(self, m, target):
        desired = self.expected(m, target)
        self.verify_anchor_blobs(m)
        self.verify_assets(m)
        for name in sorted(m["anchors"]):
            self.guard()
            self.require_identity(m)
            self.current_state(m)
            path = self.cache/name
            current = self.metadata(self.inventory())[name]
            entry = desired[name]
            if current == entry:
                continue
            data = self.blob(entry["sha"], entry["size"])
            def final_guard():
                self.guard()
                self.require_identity(m)
            # Existing file only. Atomic file writer checks previous hash,
            # keeps file mode, and refuses symlinks/hardlinks or new files.
            ns.atomic_file(path, data, expected=current["sha"], limit=ns.MAX_CACHE_FILE, guard=final_guard)
            if self.metadata(self.inventory())[name] != entry:
                reject("Published exact snapshot metadata mismatch")
        self.guard()
        self.require_identity(m)
        if self.current_state(m) != target:
            reject("Profile switch verification failed")

    def rollback(self, m, sha):
        if m["pending"] is None:
            return m, sha
        # Only existing exact known source/target bytes may be rolled back.
        self.publish_to(m, self.opposite(m["pending"]))
        m["pending"] = None
        return m, self.save(m, sha)

    def switch(self, target, confirmed=False):
        if target not in ("stock","prepared") or not confirmed:
            reject("Explicit profile-switch confirmation required")
        self.guard()
        initial,_=self.load()
        if not initial or not initial["anchors"]:
            reject("No complete same-machine local profile")
        with self.locked():
            m, sha = self.load()
            if not m or not m["anchors"]:
                reject("No complete same-machine local profile")
            self.require_identity(m)
            self.verify_anchor_blobs(m)
            self.verify_assets(m)
            self.current_state(m)
            m, sha = self.rollback(m, sha)
            if self.current_state(m) == target:
                return self.inspect()
            m["pending"] = target
            pending_sha = self.save(m, sha)
            try:
                self.publish_to(m, target)
                m["pending"] = None
                self.save(m, pending_sha)
            except Exception as original:
                disk, disksha = self.load()
                if disk["pending"] is not None:
                    # Guard failure, foreign mutation, or app/runtime change
                    # may block rollback; durable pending journal stays intact.
                    self.rollback(disk, disksha)
                elif self.current_state(disk) == target:
                    # Final durable commit already became visible.
                    return self.inspect()
                raise ProfileError(f"Profile operation stopped: {original}", "profile_blocked") from original
        return self.inspect()

    def finalize_stock(self, confirmed=False):
        """Finish only a fully verified stock target; never write appearance files."""
        if not confirmed:
            reject("Explicit stock-finalization confirmation required")
        self.guard()
        with self.locked():
            m, sha = self.load()
            if not m or not m["anchors"] or m["pending"] != "stock":
                reject("No pending stock target to finalize")
            self.require_identity(m)
            self.verify_anchor_blobs(m)
            inv = self.inventory()
            if self.current_state(m, inv) != "stock" or self.metadata(inv) != m["stock"]:
                reject("Original inventory is not fully restored; no automatic recovery")
            self.guard()
            self.require_identity(m)
            if self.metadata(self.inventory()) != m["stock"]:
                reject("Stock changed before finalizing the local record")
            m["pending"] = None
            self.save(m, sha)
        return self.inspect()

    def recover(self, confirmed=False):
        if not confirmed:
            reject("Explicit recovery confirmation required")
        self.guard()
        with self.locked():
            m, sha = self.load()
            if not m or not m["anchors"]:
                reject("No complete local profile")
            self.require_identity(m)
            self.verify_anchor_blobs(m)
            inv = self.inventory()
            # If the entire original inventory is already present and the
            # interrupted target was stock, finish the journal only. Do not
            # resurrect old prepared caches or missing external assets.
            if m["pending"] == "stock" and self.current_state(m, inv) == "stock" and self.metadata(inv) == m["stock"]:
                self.guard()
                self.require_identity(m)
                if self.metadata(self.inventory()) != m["stock"]:
                    reject("Stock changed before finalizing the local record")
                m["pending"] = None
                self.save(m, sha)
            else:
                self.verify_assets(m)
                self.current_state(m)
                self.rollback(m, sha)
        return self.inspect()


def main(argv=None):
    parser = argparse.ArgumentParser(description="Local captured Serato skin profiles")
    parser.add_argument("command", choices=("inspect", "capture-stock", "capture-prepared", "stock", "prepared", "recover"))
    parser.add_argument("--confirmed", action="store_true")
    args = parser.parse_args(argv)
    try:
        adapter = NativeProfile()
        if args.command == "inspect":
            report = adapter.inspect()
        elif args.command == "capture-stock":
            report = adapter.capture_stock(args.confirmed)
        elif args.command == "capture-prepared":
            report = adapter.capture_prepared(args.confirmed)
        elif args.command == "recover":
            report = adapter.recover(args.confirmed)
        else:
            report = adapter.switch(args.command, args.confirmed)
    except (ValueError, OSError, ns.SkinError, subprocess.SubprocessError) as e:
        report = {"ok": False, "profile_state": "foreign", "profile_message": str(e),
                  "stock_initialization_supported": False, "local_profile_only": True}
    ns.emit_result(report)
    return 0 if report["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
