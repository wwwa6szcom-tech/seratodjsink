"""Fixture-only tests. Never operate on the user's Serato installation."""
import io
import json
import os
from pathlib import Path
import plistlib
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
from contextlib import redirect_stdout
import zlib
import shadyflow.native_skin as ns


def chunk(kind, data):
    return struct.pack(">I",len(data))+kind+data+struct.pack(">I",zlib.crc32(kind+data)&0xffffffff)


def png(r=20,g=40,b=60,w=2,h=2):
    ihdr=struct.pack(">IIBBBBB",w,h,8,2,0,0,0)
    raw=(b"\0"+bytes((r,g,b))*w)*h
    return ns.PNG_SIGNATURE+chunk(b"IHDR",ihdr)+chunk(b"IDAT",zlib.compress(raw))+chunk(b"IEND",b"")


class NativeSkinTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory()
        # macOS /var can be a symlink; the actual fixture root is canonical.
        self.base=Path(self.tmp.name).resolve()
        self.home=self.base/"home"
        self.app=self.base/"Serato DJ Pro.app"
        self.info=self.app/"Contents"/"Info.plist"
        self.info.parent.mkdir(parents=True)
        self.set_version(ns.VERSION)
        self.cache=self.home/"Library"/"Caches"/"serato"/"seratodj"/"qmlcache"
        self.directory=self.home/"Library"/"Application Support"/ns.LAYOUT
        self.directory.mkdir(parents=True);self.cache.mkdir(parents=True)
        self.bg=self.directory/"background.png"
        self.platter=self.directory/("platter-"+"a"*64+".png")
        self.orig=png(20,40,60);self.other=png(40,60,20);self.new=png(100,120,150)
        self.bg.write_bytes(self.orig);self.platter.write_bytes(self.other)
        self.src=self.base/"normalized.png";self.src.write_bytes(self.new)
        self.cache_file=self.cache/"one.qmlc"
        self.cache_file.write_bytes(b"\0"+self.bg.as_uri().encode()+b"\0junk\0"+
                                self.platter.as_uri().encode("utf-16le")+b"\0\0")
        self.adapter=ns.NativeSkin(self.home,self.app)
    def tearDown(self): self.tmp.cleanup()

    def set_version(self,version):
        self.info.write_bytes(plistlib.dumps({"CFBundleIdentifier":"com.serato.seratodj","CFBundleShortVersionString":version}))

    def test_capability_report_and_future_version_fail_closed(self):
        info=self.adapter.inspect()
        self.assertEqual(info["version"],"4.0.0")
        self.assertTrue(info["version_verified"] and info["background_regions_baked"])
        self.assertEqual(info["cache_count"],1)
        self.assertEqual(info["reference_cache_count"],1)
        self.assertEqual(info["orphan_image_count"],0)
        self.assertEqual((info["background_width"],info["background_height"]),(2,2))
        self.assertEqual(info["backup_scope"],"none")
        for key in ("factory_stock_backup","native_theme_color","independent_platters","region_opacity_native","backup_complete"):
            self.assertFalse(info[key])
        self.set_version("4.0.1")
        info=self.adapter.inspect()
        self.assertEqual(info["version"],"4.0.1")
        self.assertFalse(info["version_verified"] or info["prepared"] or info["background_regions_baked"])
        for command in (lambda:self.adapter.apply_theme({"background":self.src}),self.adapter.restore):
            with self.assertRaises(ns.SkinError):command()
        self.assertFalse(self.adapter.state.exists())
        self.assertEqual(self.bg.read_bytes(),self.orig)

    def test_first_apply_snapshots_all_prepared_assets_before_write(self):
        atomic=ns.atomic_file
        def assert_snapshots_exist(path,*args,**kwargs):
            if path==self.bg:
                manifest,_=self.adapter.load()
                self.assertEqual(set(manifest["assets"]),{"background","platter"})
                for kind,entry in manifest["assets"].items():
                    self.assertEqual(self.adapter.get_blob(kind,entry["original_hash"]),
                                     self.orig if kind=="background" else self.other)
            return atomic(path,*args,**kwargs)
        with patch.object(ns,"atomic_file",side_effect=assert_snapshots_exist):
            info=self.adapter.apply("background",self.src)
        self.assertTrue(info["backup_complete"])
        self.assertEqual(info["backup_scope"],"prepared_assets")
        self.assertFalse(info["factory_stock_backup"])
        self.assertEqual(self.platter.read_bytes(),self.other)
        self.adapter.restore()
        self.assertEqual(self.bg.read_bytes(),self.orig)

    def test_apply_theme_cli_then_restore_all_and_keep_library_unchanged(self):
        other_source=self.base/"second.png"; other_source.write_bytes(self.new)
        library=self.home/"Music"/"_Serato_"/"database V2"
        library.parent.mkdir(parents=True);library.write_bytes(b"fixture library")
        cache=self.cache_file.read_bytes()
        app=self.info.read_bytes()
        for args in (["apply-theme","--background",str(self.src),"--platter",str(other_source)],
                     ["restore"]):
            out=io.StringIO()
            with patch.object(ns.sys,"platform","darwin"),patch.object(ns,"NativeSkin",return_value=self.adapter),redirect_stdout(out):
                self.assertEqual(ns.main(args),0)
            info=json.loads(out.getvalue())
            self.assertTrue(info["ok"] and info["backup_complete"])
            self.assertEqual(info["backup_scope"],"prepared_assets")
            if args[0]=="apply-theme":
                self.assertEqual(self.bg.read_bytes(),self.new)
                self.assertEqual(self.platter.read_bytes(),self.new)
        self.assertEqual(self.bg.read_bytes(),self.orig)
        self.assertEqual(self.platter.read_bytes(),self.other)
        self.assertEqual(library.read_bytes(),b"fixture library")
        self.assertEqual(cache,self.cache_file.read_bytes())
        self.assertEqual(app,self.info.read_bytes())

    def test_batch_preflight_invalid_second_asset_leaves_no_state(self):
        invalid=self.base/"broken.png";invalid.write_bytes(b"invalid")
        with self.assertRaises(ns.SkinError):
            self.adapter.apply_theme({"background":self.src,"platter":invalid})
        self.assertFalse(self.adapter.state.exists())
        self.assertEqual(self.bg.read_bytes(),self.orig)
        self.assertEqual(self.platter.read_bytes(),self.other)

    def test_failed_second_write_rolls_back_full_batch(self):
        atomic=ns.atomic_file
        def fail_second(path,*args,**kwargs):
            if path==self.platter:
                raise ns.SkinError("simulated second asset write failure")
            return atomic(path,*args,**kwargs)
        with patch.object(ns,"atomic_file",side_effect=fail_second):
            with self.assertRaises(ns.SkinError):
                self.adapter.apply_theme({"background":self.src,"platter":self.src})
        self.assertEqual(self.bg.read_bytes(),self.orig)
        self.assertEqual(self.platter.read_bytes(),self.other)
        m,_=self.adapter.load()
        self.assertIsNone(m["pending"])
        self.assertEqual(set(m["assets"]),{"background","platter"})

    def test_crash_after_first_write_recovers_batch_before_next_write(self):
        atomic=ns.atomic_file
        def interrupt_second(path,*args,**kwargs):
            if path==self.platter:
                raise KeyboardInterrupt
            return atomic(path,*args,**kwargs)
        with patch.object(ns,"atomic_file",side_effect=interrupt_second):
            with self.assertRaises(KeyboardInterrupt):
                self.adapter.apply_theme({"background":self.src,"platter":self.src})
        self.assertEqual(self.bg.read_bytes(),self.new)
        self.assertEqual(self.platter.read_bytes(),self.other)
        info=self.adapter.inspect()
        self.assertTrue(info["pending"] and info["backup_complete"])
        self.adapter.restore()
        self.assertEqual(self.bg.read_bytes(),self.orig)
        self.assertEqual(self.platter.read_bytes(),self.other)
        self.assertFalse(self.adapter.inspect()["pending"])

    def test_crash_foreign_modification_stops_batch_recovery_without_writes(self):
        atomic=ns.atomic_file
        def interrupt_second(path,*args,**kwargs):
            if path==self.platter:
                raise KeyboardInterrupt
            return atomic(path,*args,**kwargs)
        with patch.object(ns,"atomic_file",side_effect=interrupt_second):
            with self.assertRaises(KeyboardInterrupt):
                self.adapter.apply_theme({"background":self.src,"platter":self.src})
        self.platter.write_bytes(self.orig)
        before=self.adapter.manifest.read_bytes()
        self.assertFalse(self.adapter.inspect()["prepared"])
        with self.assertRaises(ns.SkinError):
            self.adapter.restore()
        self.assertEqual(self.adapter.manifest.read_bytes(),before)
        self.assertEqual(self.bg.read_bytes(),self.new)
        self.assertEqual(self.platter.read_bytes(),self.orig)

    def test_restore_batch_rolls_back_if_second_restore_fails(self):
        self.adapter.apply_theme({"background":self.src,"platter":self.src})
        atomic=ns.atomic_file
        def fail_second(path,*args,**kwargs):
            if path==self.platter:
                raise ns.SkinError("simulated second restore failure")
            return atomic(path,*args,**kwargs)
        with patch.object(ns,"atomic_file",side_effect=fail_second):
            with self.assertRaises(ns.SkinError):self.adapter.restore()
        self.assertEqual(self.bg.read_bytes(),self.new)
        self.assertEqual(self.platter.read_bytes(),self.new)
        self.assertFalse(self.adapter.inspect()["pending"])
        self.adapter.restore()
        self.assertEqual(self.bg.read_bytes(),self.orig)
        self.assertEqual(self.platter.read_bytes(),self.other)

    def test_repair_stock_no_references_leaves_everything_unchanged(self):
        cache=b"native stock fixture with no external references"
        self.cache_file.write_bytes(cache)
        report=self.adapter.inspect()
        self.assertEqual(report["diagnosis_code"],"no_references")
        self.assertEqual(report["native_route"],"unavailable")
        self.assertTrue(report["stock_initialization_reason"])
        self.assertIn("leftover wallpaper",report["message"])
        self.assertEqual(report["reference_cache_count"],0)
        self.assertEqual(report["orphan_image_count"],2)
        self.assertFalse(report["stock_initialization_supported"])
        self.assertFalse(report["native_platter_text_color"])
        self.assertFalse(report["native_platter_pointer_color"])
        self.assertFalse(report["repair_available"])
        out=io.StringIO()
        with patch.object(ns.sys,"platform","darwin"),patch.object(ns,"NativeSkin",return_value=self.adapter),redirect_stdout(out):
            self.assertEqual(ns.main(["repair"]),1)
        report=json.loads(out.getvalue())
        self.assertEqual(report["diagnosis_code"],"no_references")
        self.assertFalse(self.adapter.state.exists())
        self.assertEqual(self.cache_file.read_bytes(),cache)
        self.assertEqual(self.bg.read_bytes(),self.orig)
        self.assertEqual(self.platter.read_bytes(),self.other)

    def test_repair_first_snapshot_does_not_change_native_files(self):
        report=self.adapter.inspect()
        self.assertEqual(report["repair_action"],"snapshot")
        self.assertEqual(report["native_route"],"prepared_assets")
        self.assertFalse(report["stock_initialization_supported"])
        self.assertTrue(report["repair_available"])
        self.assertEqual((report["platter_width"],report["platter_height"]),(2,2))
        self.assertFalse(self.adapter.state.exists())
        out=io.StringIO()
        with patch.object(ns.sys,"platform","darwin"),patch.object(ns,"NativeSkin",return_value=self.adapter),redirect_stdout(out):
            self.assertEqual(ns.main(["repair"]),0)
        report=json.loads(out.getvalue())
        self.assertTrue(report["backup_complete"])
        self.assertFalse(report["factory_stock_backup"])
        self.assertFalse(report["repair_available"])
        self.assertEqual(self.bg.read_bytes(),self.orig)
        self.assertEqual(self.platter.read_bytes(),self.other)
        self.assertEqual(self.adapter.get_blob("background",ns.digest(self.orig)),self.orig)

    def test_repair_recreate_missing_exact_last_hash_then_restore(self):
        self.adapter.apply("background",self.src)
        self.bg.unlink()
        info=self.adapter.inspect()
        self.assertFalse(info["prepared"])
        self.assertEqual(info["diagnosis_code"],"asset_missing")
        self.assertEqual(info["repair_action"],"recreate")
        self.assertEqual(info["native_route"],"prepared_repair")
        self.assertTrue(info["repair_available"])
        report=self.adapter.repair()
        self.assertTrue(report["ok"] and report["prepared"])
        self.assertEqual(self.bg.read_bytes(),self.new)
        self.adapter.restore()
        self.assertEqual(self.bg.read_bytes(),self.orig)

    def test_repair_missing_unbacked_image_refuses_to_guess(self):
        self.bg.unlink()
        report=self.adapter.inspect()
        self.assertEqual(report["diagnosis_code"],"asset_missing")
        self.assertFalse(report["repair_available"])
        self.assertFalse(self.adapter.repair()["ok"])
        self.assertFalse(self.bg.exists())
        self.assertFalse(self.adapter.state.exists())

    def test_repair_foreign_existing_asset_blocks_recreate_other_member(self):
        self.adapter.apply_theme({"background":self.src,"platter":self.src})
        self.bg.unlink()
        self.platter.write_bytes(self.orig)
        manifest=self.adapter.manifest.read_bytes()
        self.assertEqual(self.adapter.inspect()["diagnosis_code"],"foreign_modification")
        self.assertFalse(self.adapter.repair()["ok"])
        self.assertFalse(self.bg.exists())
        self.assertEqual(self.platter.read_bytes(),self.orig)
        self.assertEqual(self.adapter.manifest.read_bytes(),manifest)

    def test_repair_reference_change_refuses_missing_image_recreation(self):
        self.adapter.apply("background",self.src)
        self.bg.unlink()
        self.cache_file.write_bytes(self.platter.as_uri().encode())
        self.assertEqual(self.adapter.inspect()["diagnosis_code"],"reference_changed")
        self.assertFalse(self.adapter.repair()["ok"])
        self.assertFalse(self.bg.exists())

    def test_repair_missing_png_matching_backup_required(self):
        self.adapter.apply("background",self.src)
        self.adapter.blob_path("background",ns.digest(self.new)).unlink()
        self.bg.unlink()
        self.assertFalse(self.adapter.inspect()["repair_available"])
        self.assertFalse(self.adapter.repair()["ok"])
        self.assertFalse(self.bg.exists())

    def test_repair_can_snapshot_legacy_last_image_when_still_present(self):
        self.adapter.apply("background",self.src)
        self.adapter.blob_path("background",ns.digest(self.new)).unlink()
        info=self.adapter.inspect()
        self.assertTrue(info["prepared"] and info["backup_complete"] and info["repair_available"])
        self.assertEqual(info["repair_action"],"snapshot")
        self.assertTrue(self.adapter.repair()["ok"])
        self.bg.unlink()
        self.assertEqual(self.adapter.inspect()["repair_action"],"recreate")
        self.assertTrue(self.adapter.repair()["ok"])
        self.assertEqual(self.bg.read_bytes(),self.new)

    def test_repair_crash_journal_and_missing_member_resume(self):
        atomic=ns.atomic_file
        def interrupt_second(path,*args,**kwargs):
            if path==self.platter:raise KeyboardInterrupt
            return atomic(path,*args,**kwargs)
        with patch.object(ns,"atomic_file",side_effect=interrupt_second):
            with self.assertRaises(KeyboardInterrupt):
                self.adapter.apply_theme({"background":self.src,"platter":self.src})
        self.platter.unlink()
        report=self.adapter.inspect()
        self.assertTrue(report["repair_available"])
        self.assertEqual(report["repair_action"],"recreate")
        self.assertTrue(self.adapter.repair()["ok"])
        self.assertFalse(self.adapter.inspect()["pending"])
        self.assertEqual(self.bg.read_bytes(),self.orig)
        self.assertEqual(self.platter.read_bytes(),self.other)

    def test_repair_running_apps_guard_prevents_snapshot(self):
        def blocked():raise ns.SkinError("Serato open")
        a=ns.NativeSkin(self.home,self.app,guard=blocked)
        with self.assertRaises(ns.SkinError):a.repair()
        self.assertFalse(a.state.exists())
        self.assertEqual(self.bg.read_bytes(),self.orig)

    def test_repair_guard_recheck_before_lock_refuses_without_state(self):
        calls=0
        def blocked_after_inspect():
            nonlocal calls
            calls+=1
            if calls>1:raise ns.SkinError("Serato opened after inspect")
        a=ns.NativeSkin(self.home,self.app,guard=blocked_after_inspect)
        with self.assertRaises(ns.SkinError):a.repair()
        self.assertFalse(a.state.exists())
        self.assertEqual(self.bg.read_bytes(),self.orig)

    def test_repair_guard_at_publish_does_not_recreate_missing_asset(self):
        self.adapter.apply("background",self.src)
        self.bg.unlink()
        manifest=self.adapter.manifest.read_bytes()
        real_atomic=ns.atomic_file
        def blocked():raise ns.SkinError("Serato opened before publish")
        def fail_publish(path,*args,**kwargs):
            if path==self.bg:kwargs["guard"]=blocked
            return real_atomic(path,*args,**kwargs)
        with patch.object(ns,"atomic_file",side_effect=fail_publish):
            with self.assertRaises(ns.SkinError):self.adapter.repair()
        self.assertFalse(self.bg.exists())
        self.assertEqual(self.adapter.manifest.read_bytes(),manifest)
        self.assertEqual(self.platter.read_bytes(),self.other)
        self.assertEqual(list(self.directory.glob(".djnb-skin-*")),[])

    def test_repair_never_follows_replacement_symlink(self):
        self.adapter.apply("background",self.src)
        self.bg.unlink()
        external=self.base/"outside.png";external.write_bytes(self.other)
        self.bg.symlink_to(external)
        manifest=self.adapter.manifest.read_bytes()
        report=self.adapter.inspect()
        self.assertEqual(report["diagnosis_code"],"asset_invalid")
        self.assertFalse(report["repair_available"])
        self.assertFalse(self.adapter.repair()["ok"])
        self.assertTrue(self.bg.is_symlink())
        self.assertEqual(external.read_bytes(),self.other)
        self.assertEqual(self.adapter.manifest.read_bytes(),manifest)

    def test_detect_uri_encodings_and_read_only_inspect(self):
        prepared=ns.detect(self.home,self.app)
        self.assertEqual(prepared.background,self.bg)
        self.assertEqual(prepared.platter,self.platter)
        info=self.adapter.inspect()
        self.assertTrue(info["ok"] and info["prepared"] and info["background"] and info["platter"])
        self.assertTrue(info["platter_experimental"])
        self.assertFalse(info["has_backup"])
        self.assertFalse(self.adapter.state.exists())
        raw=("file://"+str(self.bg)).encode()
        self.assertEqual(ns.referenced_assets(raw,self.directory),{"background.png"})

    def test_only_exact_anchor_and_exact_filename(self):
        text=("file://"+str(self.base/"IceBlue-SDJ-400"/"background.png")+"\0"+
              self.bg.as_uri()+".bak\0"+
              self.bg.as_uri().replace("background.png","../background.png")+"\0"+
              self.bg.as_uri()+"%2eextra\0")
        self.assertEqual(ns.referenced_assets(text.encode(),self.directory),set())
        self.cache_file.write_bytes(text.encode())
        with self.assertRaises(ns.SkinError):ns.detect(self.home,self.app)

    def test_version_and_missing_target(self):
        self.set_version("4.1.0")
        self.assertFalse(self.adapter.inspect()["prepared"])
        self.set_version(ns.VERSION)
        self.bg.unlink()
        self.assertFalse(self.adapter.inspect()["prepared"])

    def test_ambiguous_platter_not_writable_but_background_is(self):
        another=self.directory/("platter-"+"b"*64+".png");another.write_bytes(self.other)
        with self.cache_file.open("ab") as f:f.write(b"\0"+another.as_uri().encode()+b"\0")
        info=self.adapter.inspect()
        self.assertTrue(info["prepared"] and info["background"])
        self.assertFalse(info["platter"])
        with self.assertRaises(ns.SkinError):self.adapter.apply("platter",self.src)
        self.assertFalse(self.adapter.state.exists())
        self.adapter.apply("background",self.src)
        self.assertEqual(self.bg.read_bytes(),self.new)

    def test_apply_twice_restore_exact_original_no_app_cache_changes(self):
        program=self.info.read_bytes();cached=self.cache_file.read_bytes()
        self.assertTrue(self.adapter.apply("background",self.src)["has_backup"])
        self.assertEqual(self.bg.read_bytes(),self.new)
        self.assertEqual(self.platter.read_bytes(),self.other)
        self.src.write_bytes(self.other);self.adapter.apply("background",self.src)
        self.assertEqual(self.bg.read_bytes(),self.other)
        m,_=self.adapter.load()
        self.assertEqual(m["assets"]["background"]["original_hash"],ns.digest(self.orig))
        self.assertEqual(m["assets"]["background"]["last_hash"],ns.digest(self.other))
        self.assertEqual(self.adapter.get_blob("background",ns.digest(self.orig)),self.orig)
        self.adapter.restore()
        self.assertEqual(self.bg.read_bytes(),self.orig)
        self.assertEqual(self.info.read_bytes(),program)
        self.assertEqual(self.cache_file.read_bytes(),cached)
        self.assertTrue(self.adapter.inspect()["has_backup"])

    def test_shared_platter_writes_only_single_existing_file(self):
        self.adapter.apply("platter",self.src)
        self.assertEqual(self.bg.read_bytes(),self.orig)
        self.assertEqual(self.platter.read_bytes(),self.new)
        self.adapter.restore("platter")
        self.assertEqual(self.platter.read_bytes(),self.other)

    def test_foreign_change_blocks_apply_and_restore(self):
        self.adapter.apply("background",self.src)
        self.bg.write_bytes(self.other)
        before=self.adapter.manifest.read_bytes()
        self.assertFalse(self.adapter.inspect()["prepared"])
        for fn in (lambda:self.adapter.apply("background",self.src),self.adapter.restore):
            with self.assertRaises(ns.SkinError):fn()
        self.assertEqual(self.bg.read_bytes(),self.other)
        self.assertEqual(self.adapter.manifest.read_bytes(),before)

    def test_restore_all_preflights_foreign_changes(self):
        self.adapter.apply("background",self.src)
        self.adapter.apply("platter",self.src)
        # Foreign overwrite of a different asset must not cause partial restore.
        self.platter.write_bytes(self.orig)
        with self.assertRaises(ns.SkinError):self.adapter.restore()
        self.assertEqual(self.bg.read_bytes(),self.new)
        self.assertEqual(self.platter.read_bytes(),self.orig)

    def test_stale_prepared_reference_is_not_written(self):
        self.adapter.apply("background",self.src)
        self.cache_file.write_bytes(self.platter.as_uri().encode())
        with self.assertRaises(ns.SkinError):self.adapter.restore()
        self.assertEqual(self.bg.read_bytes(),self.new)
        self.assertFalse(self.adapter.inspect()["prepared"])

    @unittest.skipUnless(sys.platform == "darwin", "requires macOS system /var alias")
    def test_macos_var_folders_source_alias_applies_and_preserves_symlink_checks(self):
        root = Path(os.environ.get("TMPDIR", tempfile.gettempdir())).resolve()
        if root.parts[:4] != ("/", "private", "var", "folders"):
            raw=subprocess.check_output(["/usr/bin/getconf","DARWIN_USER_TEMP_DIR"],text=True).strip()
            self.assertTrue(raw,"getconf did not provide Darwin temporary folder")
            root=Path(raw).resolve()
        self.assertEqual(root.parts[:4],("/", "private", "var", "folders"),
                         "Darwin regression requires actual /private/var/folders temp path")
        with tempfile.TemporaryDirectory(dir=root) as directory:
            canonical = Path(directory) / "background.png"
            canonical.write_bytes(self.new)
            alias = Path("/").joinpath(*canonical.parts[2:])
            self.assertEqual(ns.canonical_staged_source(alias), canonical)
            with self.assertRaises(ns.SkinError):
                ns.safe_path(alias)
            self.assertTrue(self.adapter.apply("background", alias)["ok"])
            self.assertEqual(self.bg.read_bytes(), self.new)
            self.adapter.restore()
            self.assertEqual(self.bg.read_bytes(), self.orig)
            linked = canonical.with_name("linked.png")
            linked.symlink_to(canonical)
            linked_alias = Path("/").joinpath(*linked.parts[2:])
            with self.assertRaises(ns.SkinError):
                self.adapter.apply("background", linked_alias)
            self.assertEqual(self.bg.read_bytes(), self.orig)

    def test_symlinks_source_target_cache_and_state(self):
        link=self.base/"symlink.png";link.symlink_to(self.src)
        with self.assertRaises(ns.SkinError):self.adapter.apply("background",link)
        self.assertEqual(self.bg.read_bytes(),self.orig)
        self.bg.unlink();self.bg.symlink_to(self.src)
        self.assertFalse(self.adapter.inspect()["prepared"])
        self.bg.unlink();self.bg.write_bytes(self.orig)
        badcache=self.cache/"symlink.qmlc";badcache.symlink_to(self.cache_file)
        self.assertFalse(self.adapter.inspect()["prepared"]);badcache.unlink()
        self.adapter.state.parent.mkdir(parents=True)
        external=self.base/"outside";external.mkdir()
        self.adapter.state.symlink_to(external,target_is_directory=True)
        with self.assertRaises(ns.SkinError):self.adapter.apply("background",self.src)
        self.assertEqual(list(external.iterdir()),[])

    def test_invalid_png_rejected_no_backup(self):
        broken=bytearray(self.new);broken[-1]^=1
        self.src.write_bytes(broken)
        with self.assertRaises(ns.SkinError):self.adapter.apply("background",self.src)
        self.src.write_bytes(ns.PNG_SIGNATURE+chunk(b"IHDR",struct.pack(">IIBBBBB",2,2,8,2,0,0,0))+
                            chunk(b"IDAT",b"not-zlib")+chunk(b"IEND",b""))
        with self.assertRaises(ns.SkinError):self.adapter.apply("background",self.src)
        self.src.write_bytes(ns.PNG_SIGNATURE+chunk(b"IHDR",struct.pack(">IIBBBBB",9000,9000,8,2,0,0,0))+
                            chunk(b"IDAT",zlib.compress(b"x"))+chunk(b"IEND",b""))
        with self.assertRaises(ns.SkinError):self.adapter.apply("background",self.src)
        self.assertFalse(self.adapter.state.exists())
        self.assertEqual(self.bg.read_bytes(),self.orig)

    def test_journal_rollback_after_commit_write_failure(self):
        save=self.adapter.save;calls=0
        def fail_final(m,expected):
            nonlocal calls
            calls+=1
            if calls==2:raise ns.SkinError("simulated manifest commit failure")
            return save(m,expected)
        with patch.object(self.adapter,"save",side_effect=fail_final):
            with self.assertRaises(ns.SkinError):self.adapter.apply("background",self.src)
        self.assertEqual(self.bg.read_bytes(),self.orig)
        m,_=self.adapter.load()
        self.assertIsNone(m["pending"])
        self.assertEqual(m["assets"]["background"]["last_hash"],ns.digest(self.orig))
        self.assertEqual(self.adapter.get_blob("background",ns.digest(self.orig)),self.orig)

    def test_interrupted_journal_recovers_before_next_apply(self):
        ns.create_dirs(self.adapter.state);m=ns.empty_manifest()
        before=self.adapter.store_blob("background",self.orig);after=ns.digest(self.new)
        m["assets"]["background"]={"filename":self.bg.name,"original_hash":before,"last_hash":before}
        m["pending"]={"kind":"background","filename":self.bg.name,"before_hash":before,"after_hash":after}
        self.adapter.save(m,None)
        self.bg.write_bytes(self.new)
        self.assertTrue(self.adapter.inspect()["pending"])
        self.src.write_bytes(self.other)
        self.adapter.apply("background",self.src)
        m,_=self.adapter.load()
        self.assertIsNone(m["pending"])
        self.assertEqual(m["assets"]["background"]["original_hash"],before)
        self.assertEqual(self.bg.read_bytes(),self.other)
        self.adapter.restore()
        self.assertEqual(self.bg.read_bytes(),self.orig)

    def test_closed_apps_guard_prevents_any_write(self):
        def blocked():raise ns.SkinError("Serato open")
        a=ns.NativeSkin(self.home,self.app,guard=blocked)
        with self.assertRaises(ns.SkinError):a.apply("background",self.src)
        self.assertFalse(a.state.exists());self.assertEqual(self.bg.read_bytes(),self.orig)

    def test_windowed_helper_stdout_fallback_and_missing_app(self):
        out=[]
        def writer(fd,data):
            self.assertEqual(fd,1);out.append(bytes(data));return len(data)
        missing=ns.NativeSkin(self.home,self.base/"missing.app")
        with patch.object(ns.sys,"platform","darwin"),patch.object(ns.sys,"stdout",None), \
             patch.object(ns,"NativeSkin",return_value=missing),patch.object(ns.os,"write",side_effect=writer):
            self.assertEqual(ns.main(["inspect"]),0)
        result=json.loads(b"".join(out))
        self.assertFalse(result["prepared"]);self.assertTrue(result["ok"])

    def test_inspect_cli_schema_and_argument_errors(self):
        for args,expect in ((["inspect"],0),(["apply"],1)):
            out=io.StringIO()
            with patch.object(ns.sys,"platform","darwin"),patch.object(ns,"NativeSkin",return_value=self.adapter),redirect_stdout(out):
                self.assertEqual(ns.main(args),expect)
            data=json.loads(out.getvalue())
            self.assertIsInstance(data["ok"],bool);self.assertIsInstance(data["message"],str)
            for k in ["prepared","has_backup","background","platter"]:self.assertIsInstance(data[k],bool)


if __name__=="__main__":unittest.main()
