"""Synthetic fixture tests; never open, capture or modify the user's Serato."""
import os
import io
import json
from contextlib import redirect_stdout
from pathlib import Path
import plistlib
import struct
import tempfile
import unittest
from unittest.mock import patch
import zlib

from shadyflow import native_profile as np
from shadyflow import native_skin as ns


def png():
    def chunk(kind,data):
        return struct.pack(">I",len(data))+kind+data+struct.pack(">I",zlib.crc32(kind+data)&0xffffffff)
    return ns.PNG_SIGNATURE+chunk(b"IHDR",struct.pack(">IIBBBBB",1,1,8,2,0,0,0))+chunk(b"IDAT",zlib.compress(b"\0\x20\x40\x60"))+chunk(b"IEND",b"")


class NativeProfileTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory()
        self.base=Path(self.tmp.name).resolve()
        self.home=self.base/"home"
        self.app=self.base/"Serato DJ Pro.app"
        self.info=self.app/"Contents/Info.plist"
        self.info.parent.mkdir(parents=True)
        self.info.write_bytes(plistlib.dumps({"CFBundleIdentifier":"com.serato.seratodj","CFBundleShortVersionString":"4.0.0","CFBundleVersion":"4.0.0.2697","CFBundleExecutable":"Serato DJ Pro"}))
        self.exe=self.app/"Contents/MacOS/Serato DJ Pro"
        self.exe.parent.mkdir()
        self.exe.write_bytes(b"fake signed test executable")
        for name in ("QtCore","QtQml","QtQuick"):
            path=self.app/f"Contents/qt/lib/{name}.framework/Versions/A/{name}"
            path.parent.mkdir(parents=True)
            path.write_bytes(("test runtime "+name).encode())
        self.cache=self.home/"Library/Caches/serato/seratodj/qmlcache"
        self.layout=self.home/"Library/Application Support"/ns.LAYOUT
        self.cache.mkdir(parents=True)
        self.layout.mkdir(parents=True)
        self.bg=self.layout/"background.png"
        self.platter=self.layout/("platter-"+"a"*64+".png")
        self.bg.write_bytes(png()); self.platter.write_bytes(png())
        self.one=self.cache/"a.qmlc";self.two=self.cache/"b.qmlc";self.other=self.cache/"unrelated.qmlc"
        self.stock1=b"stock fixture a";self.stock2=b"stock fixture b"
        self.prep1=b"local prepared fixture "+self.bg.as_uri().encode()+b"\0"
        self.prep2=b"local prepared fixture "+self.platter.as_uri().encode("utf-16le")+b"\0\0"
        self.one.write_bytes(self.stock1);self.two.write_bytes(self.stock2);self.other.write_bytes(b"old unrelated")
        self.p=np.NativeProfile(self.home,self.app,guard=lambda:None,machine=lambda:ns.digest(b"machine fixture"),signature=lambda app:None)

    def tearDown(self):
        self.tmp.cleanup()

    def prepare(self):
        self.one.write_bytes(self.prep1)
        self.two.write_bytes(self.prep2)
        self.other.write_bytes(b"new unrelated regeneration")
        (self.cache/"another.qmlc").write_bytes(b"new runtime cache generated normally")

    def pair(self):
        self.p.capture_stock(confirmed=True)
        self.prepare()
        self.p.capture_prepared(confirmed=True)

    def test_confirmed_capture_and_exact_two_anchor_roundtrip(self):
        self.assertTrue(self.p.inspect()["profile_can_capture_stock"])
        result=self.p.capture_stock(confirmed=True)
        self.assertEqual(result["profile_state"],"stock_captured")
        self.prepare()
        result=self.p.inspect()
        self.assertTrue(result["profile_can_capture_prepared"])
        result=self.p.capture_prepared(confirmed=True)
        self.assertEqual(result["profile_state"],"prepared")
        self.assertEqual(result["profile_target_count"],2)
        profile_id=result["profile_id"]
        self.assertEqual(self.p.image_state_path().name,profile_id)
        self.other.write_bytes(b"regenerated again")
        extra=self.cache/"another.qmlc"
        extra.unlink()
        app=self.exe.read_bytes()
        self.assertEqual(self.p.switch("stock",confirmed=True)["profile_state"],"stock")
        self.assertEqual(self.one.read_bytes(),self.stock1)
        self.assertEqual(self.two.read_bytes(),self.stock2)
        self.assertEqual(self.other.read_bytes(),b"regenerated again")
        self.assertFalse(extra.exists())
        self.assertIsNone(self.p.image_state_path())
        self.assertEqual(self.p.switch("prepared",confirmed=True)["profile_state"],"prepared")
        self.assertEqual(self.one.read_bytes(),self.prep1)
        self.assertEqual(self.two.read_bytes(),self.prep2)
        self.assertEqual(self.other.read_bytes(),b"regenerated again")
        self.assertEqual(self.exe.read_bytes(),app)
        self.assertEqual(self.p.profile_id(),profile_id)

    def test_integrated_cli_capture_switch_and_profile_image_namespace(self):
        real_skin=ns.NativeSkin
        def run(args):
            out=io.StringIO()
            with patch.object(ns.sys,"platform","darwin"),patch.object(ns,"NativeSkin",side_effect=skin),patch.object(np,"NativeProfile",return_value=self.p),redirect_stdout(out):
                # NativeProfile internal callers use positional home/app; the
                # fixture factory below handles both forms.
                status=ns.main(args)
            return status,json.loads(out.getvalue())
        def skin(*args,**kwargs):
            if len(args)>=2:
                kwargs.pop("home",None);kwargs.pop("app",None)
            else:
                kwargs.update(home=self.home,app=self.app)
            kwargs["guard"]=lambda:None
            return real_skin(*args,**kwargs)
        status,report=run(["profile-capture-stock","--confirmed"])
        self.assertEqual(status,0);self.assertTrue(report["profile_stock_saved"])
        self.prepare()
        status,report=run(["profile-capture-prepared","--confirmed"])
        self.assertEqual(status,0);self.assertTrue(report["prepared"])
        self.assertEqual(report["profile_state"],"prepared")
        status,report=run(["repair"])
        self.assertEqual(status,0)
        self.assertTrue((self.p.image_state_path()/"manifest.json").exists())
        status,report=run(["profile-restore","--confirmed"])
        self.assertEqual(status,0);self.assertFalse(report["prepared"])
        status,report=run(["profile-activate","--confirmed"])
        self.assertEqual(status,0);self.assertTrue(report["prepared"])

    def test_stock_capture_requires_explicit_confirmation_and_no_refs(self):
        with self.assertRaises(ns.SkinError):self.p.capture_stock()
        self.assertFalse(self.p.state.exists())
        self.prepare()
        self.assertFalse(self.p.inspect()["profile_can_capture_stock"])
        with self.assertRaises(ns.SkinError):self.p.capture_stock(confirmed=True)
        self.assertFalse(self.p.state.exists())

    def test_prepared_capture_requires_original_anchor_and_confirmation(self):
        self.p.capture_stock(confirmed=True)
        self.prepare()
        with self.assertRaises(ns.SkinError):self.p.capture_prepared()
        self.two.rename(self.cache/"third.qmlc")
        with self.assertRaises(ns.SkinError):self.p.capture_prepared(confirmed=True)
        self.assertFalse(self.p.load()[0]["anchors"])

    def test_additional_prepared_anchor_blocks_capture_or_switch(self):
        self.p.capture_stock(confirmed=True)
        self.prepare()
        third=self.cache/"unknown.qmlc"
        third.write_bytes(self.prep2)
        with self.assertRaises(ns.SkinError):self.p.capture_prepared(confirmed=True)
        third.unlink()
        self.p.capture_prepared(confirmed=True)
        third.write_bytes(self.prep1)
        with self.assertRaises(ns.SkinError):self.p.switch("stock",confirmed=True)
        self.assertEqual(self.one.read_bytes(),self.prep1)
        self.assertEqual(self.two.read_bytes(),self.prep2)

    def test_anchor_foreign_change_stops_before_any_cache_write(self):
        self.pair()
        self.one.write_bytes(b"foreign selected anchor")
        previous=self.p.manifest.read_bytes()
        with self.assertRaises(ns.SkinError):self.p.switch("stock",confirmed=True)
        self.assertEqual(self.one.read_bytes(),b"foreign selected anchor")
        self.assertEqual(self.two.read_bytes(),self.prep2)
        self.assertEqual(self.p.manifest.read_bytes(),previous)

    def test_changed_app_hash_or_timestamp_blocks_replay(self):
        self.pair()
        self.exe.write_bytes(b"different executable")
        self.assertFalse(self.p.inspect()["ok"])
        with self.assertRaises(ns.SkinError):self.p.switch("stock",confirmed=True)
        self.assertEqual(self.one.read_bytes(),self.prep1)

    def test_machine_binding_blocks_replay(self):
        self.pair()
        self.p.machine=lambda:ns.digest(b"other machine")
        with self.assertRaises(ns.SkinError):self.p.switch("stock",confirmed=True)
        self.assertEqual(self.one.read_bytes(),self.prep1)

    def test_missing_or_foreign_image_blocks_replay(self):
        self.pair()
        self.bg.unlink()
        with self.assertRaises(ns.SkinError):self.p.switch("stock",confirmed=True)
        self.assertEqual(self.one.read_bytes(),self.prep1)

    def test_symlink_anchor_blocks_replay_without_following(self):
        self.pair()
        self.one.unlink()
        outside=self.base/"outside";outside.write_bytes(self.prep1)
        self.one.symlink_to(outside)
        with self.assertRaises(ns.SkinError):self.p.switch("stock",confirmed=True)
        self.assertEqual(outside.read_bytes(),self.prep1)
        self.assertTrue(self.one.is_symlink())

    def test_corrupt_snapshot_blob_never_overwritten_or_replayed(self):
        self.pair()
        m,_=self.p.load()
        blob=self.p.blob_path(m["stock"][self.one.name]["sha"])
        blob.write_bytes(b"corrupt")
        with self.assertRaises(ns.SkinError):self.p.switch("stock",confirmed=True)
        self.assertEqual(self.one.read_bytes(),self.prep1)
        self.assertEqual(blob.read_bytes(),b"corrupt")

    def test_interrupted_switch_journal_recovers_selected_anchors_only(self):
        self.pair()
        actual=ns.atomic_file
        def crash_second(path,*args,**kwargs):
            if path==self.two:raise KeyboardInterrupt
            return actual(path,*args,**kwargs)
        with patch.object(ns,"atomic_file",side_effect=crash_second):
            with self.assertRaises(KeyboardInterrupt):self.p.switch("stock",confirmed=True)
        self.assertEqual(self.one.read_bytes(),self.stock1)
        self.assertEqual(self.two.read_bytes(),self.prep2)
        self.assertTrue(self.p.inspect()["profile_pending"])
        self.other.write_bytes(b"unrelated changed while interrupted")
        result=self.p.recover(confirmed=True)
        self.assertFalse(result["profile_pending"])
        self.assertEqual(self.one.read_bytes(),self.prep1)
        self.assertEqual(self.two.read_bytes(),self.prep2)
        self.assertEqual(self.other.read_bytes(),b"unrelated changed while interrupted")

    def test_initial_guard_failure_has_no_profile_state(self):
        def blocked():raise ns.SkinError("Serato open")
        self.p.guard=blocked
        with self.assertRaises(ns.SkinError):self.p.capture_stock(confirmed=True)
        self.assertFalse(self.p.state.exists())

    def test_stock_exact_after_external_restore_is_recognized_even_if_images_disappear(self):
        self.pair()
        self.one.write_bytes(self.stock1); self.two.write_bytes(self.stock2)
        self.other.write_bytes(b"old unrelated")
        (self.cache/"another.qmlc").unlink()
        self.bg.unlink(); self.platter.unlink()
        before = self.p.manifest.read_bytes()
        report = self.p.inspect()
        self.assertTrue(report["profile_stock_verified"])
        self.assertEqual(report["profile_state"],"stock")
        self.assertFalse(report["profile_can_activate"])
        self.assertEqual(before,self.p.manifest.read_bytes())

    def test_completed_stock_target_finalizes_journal_without_replaying_cache(self):
        self.pair()
        m, sha = self.p.load()
        m["pending"]="stock"
        self.p.save(m,sha)
        self.one.write_bytes(self.stock1); self.two.write_bytes(self.stock2)
        self.other.write_bytes(b"old unrelated")
        (self.cache/"another.qmlc").unlink()
        self.bg.unlink(); self.platter.unlink()
        orig = self.p.metadata(self.p.inventory())
        self.assertTrue(self.p.inspect()["profile_can_finalize_stock"])
        result=self.p.finalize_stock(confirmed=True)
        self.assertFalse(result["profile_pending"])
        self.assertTrue(result["profile_stock_verified"])
        self.assertEqual(self.p.metadata(self.p.inventory()),orig)
        self.assertFalse(self.bg.exists())

    def test_stock_anchors_alone_do_not_finalize_pending_restore(self):
        self.pair()
        m,sha=self.p.load()
        m["pending"]="stock"
        self.p.save(m,sha)
        self.one.write_bytes(self.stock1); self.two.write_bytes(self.stock2)
        self.bg.unlink()
        self.assertFalse(self.p.inspect()["profile_can_finalize_stock"])
        with self.assertRaises(ns.SkinError):self.p.finalize_stock(confirmed=True)
        self.assertEqual(self.p.load()[0]["pending"],"stock")

    def test_native_png_edit_in_same_profile_manifest_is_allowed(self):
        self.pair()
        native=ns.NativeSkin(self.home,self.app,guard=lambda:None)
        native.state=self.p.image_state_path()
        native.manifest=native.state/"manifest.json"
        source=self.base/"art.png"
        # Distinct valid image: insert ancillary text chunk before IEND.
        data=png()
        payload=b"Comment\0fixture"
        chunk=struct.pack(">I",len(payload))+b"tEXt"+payload+struct.pack(">I",zlib.crc32(b"tEXt"+payload)&0xffffffff)
        source.write_bytes(data[:-12]+chunk+data[-12:])
        native.apply("background",source)
        self.assertNotEqual(self.bg.read_bytes(),data)
        self.assertEqual(self.p.switch("stock",confirmed=True)["profile_state"],"stock")
        self.assertEqual(self.p.switch("prepared",confirmed=True)["profile_state"],"prepared")
        self.assertEqual(self.bg.read_bytes(),source.read_bytes())

if __name__=="__main__":
    unittest.main()
