"""Fixture-only tests. Never operate on the user's Serato installation."""
import io
import json
import os
from pathlib import Path
import plistlib
import struct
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
