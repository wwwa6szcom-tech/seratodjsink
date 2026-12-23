import json, tempfile, sqlite3, unittest, shutil
from pathlib import Path
from unittest.mock import patch
import numpy as np
from shadyflow.core import Track, Store, camelot, harmonic, fit_bpm, recommend, classify_many, discover
from shadyflow.audio import features, analyze
from shadyflow.serato import sqlite_library, HistoryMonitor, connect, legacy_library, resolve_path
import struct

class FlowTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory()
        self.root=Path(self.temp.name)
    def tearDown(self):self.temp.cleanup()
    def track(self,name,**kw):
        p=self.root/(name+".mp3");p.touch()
        return Track(str(p),title=name,**kw)
    def test_camelot(self):
        self.assertEqual(camelot("A minor"),"8A")
        self.assertEqual(camelot("C major"),"8B")
        self.assertEqual(camelot("F# minor"),"11A")
        self.assertEqual(harmonic("12A","1A")[0],.9)
        self.assertEqual(harmonic("8A","8B")[0],.95)
        self.assertEqual(harmonic("","8B")[0],0.)
    def test_half_double_and_sort(self):
        self.assertEqual(fit_bpm(130,65),(0.,2.))
        curr=self.track("Current",bpm=130,key="8A",genre="Trap")
        compatible=self.track("Compatible",bpm=65,key="8B",genre="Trap")
        unrelated=self.track("Unrelated",bpm=130,key="3B",genre="Jazz")
        outside=self.track("Outside",bpm=95,key="8A",genre="Trap")
        tracks=[curr,compatible,unrelated,outside]
        out=recommend(curr,tracks)
        self.assertEqual([r.track.title for r in out],["Compatible","Unrelated"])
        self.assertEqual(out[0].speed,"双拍")
        self.assertEqual([r.track.title for r in recommend(curr,tracks,played=[compatible.path])],["Unrelated"])
        self.assertEqual([r.track.title for r in recommend(curr,tracks,allow_double=False)],["Unrelated"])
    def test_multi_genre(self):
        self.assertIn("Trap",classify_many("Hip-Hop / Trap"))
        self.assertIn("Hip-Hop",classify_many("Hip-Hop / Trap"))
        self.assertIn("G-Funk",classify_many("G-Funk"))
        self.assertIn("R&B",classify_many("R&B / Soul"))
    def test_store(self):
        t=self.track("缓存",bpm=110,key="12A",genre="R&B",genre_tags=["R&B","Soul"])
        st=Store(self.root/"cache");st.save({t.path:t})
        self.assertEqual(st.load()[t.path],t)
    def test_discover(self):
        self.track("A");(self.root/"other.txt").touch()
        self.assertEqual(len(discover(self.root)),1)
    def test_volume_alias_same_file(self):
        track=self.track("Alias")
        alias=self.root/"boot-volume";alias.symlink_to(Path("/"),target_is_directory=True)
        with patch("shadyflow.serato.mounted_volumes",return_value=[alias]):
            self.assertEqual(resolve_path(track.path.lstrip("/")),track.path)
    def test_distinct_volume_files_remain_ambiguous(self):
        track=self.track("Ambiguous")
        volume=self.root/"different-volume"
        duplicate=volume/track.path.lstrip("/")
        duplicate.parent.mkdir(parents=True);duplicate.touch()
        with patch("shadyflow.serato.mounted_volumes",return_value=[volume]):
            self.assertIsNone(resolve_path(track.path.lstrip("/")))
    def test_sqlite_import_history_readonly(self):
        a=self.track("One");b=self.track("Two")
        db=self.root/"master.sqlite"
        with sqlite3.connect(db) as con:
            con.execute("CREATE TABLE asset (id INTEGER PRIMARY KEY, portable_id TEXT, title TEXT, bpm REAL, key TEXT, genre TEXT)")
            con.executemany("INSERT INTO asset VALUES(?,?,?,?,?,?)",[(1,a.path.lstrip("/"),a.title,130,"8A","Trap"),(2,b.path,b.title,65,"8B","Trap")])
            con.execute("CREATE TABLE history_entry(id INTEGER PRIMARY KEY, asset_id INT, played INT)")
            con.execute("INSERT INTO history_entry VALUES(1,1,1)")
        before=db.read_bytes()
        tracks,missing=sqlite_library(db)
        self.assertEqual(missing,0)
        self.assertEqual(tracks[a.path]["bpm"],130)
        mon=HistoryMonitor(db);self.assertIsNone(mon.poll())
        self.assertEqual(before,db.read_bytes())
        ro=connect(db)
        with self.assertRaises(sqlite3.OperationalError):ro.execute("DELETE FROM asset")
        ro.close()
        with sqlite3.connect(db) as con:con.execute("INSERT INTO history_entry VALUES(2,2,1)")
        self.assertEqual(mon.poll()["path"],b.path)
        self.assertIsNone(mon.poll())
    def test_legacy_crate(self):
        t=self.track("Legacy")
        folder=self.root/"_Serato_";(folder/"Subcrates").mkdir(parents=True)
        def rec(tag,data):return tag+struct.pack(">I",len(data))+data
        (folder/"Subcrates/a.crate").write_bytes(rec(b"otrk",rec(b"ptrk",t.path.encode("utf-16-be"))))
        tracks,missing=legacy_library(folder)
        self.assertIn(t.path,tracks);self.assertEqual(missing,0)
    def test_audio_pulses(self):
        sr=22050
        y=np.zeros(sr*12,dtype=np.float32)
        for k in range(0,len(y)-500,sr//2):
            y[k:k+500]=np.hanning(500)
        bpm,key,energy=features(y,sr)
        self.assertTrue(min(abs(bpm-x) for x in (60,120,180))<2,bpm)
        self.assertGreaterEqual(energy,0)
    def test_silence_unknown(self):
        self.assertEqual(features(np.zeros(22050*5)),(0.,"",-1.))
    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"),"FFmpeg needed")
    def test_tagged_audio_end_to_end(self):
        p=self.root/"sample.mp3"
        # Original generated sine-wave fixture. Production FFmpeg is intentionally
        # decoder-only for MP3, so the test must not require libmp3lame encoding.
        shutil.copyfile(Path(__file__).parent/"fixtures"/"tagged-tone.mp3",p)
        before=p.read_bytes();t=analyze(p)
        self.assertEqual(t.title,"Test Song");self.assertEqual(t.genre,"Trap")
        self.assertEqual(t.artist,"Test Artist")
        self.assertEqual(t.bpm,130);self.assertEqual(t.key,"8A")
        self.assertEqual(t.error,"")
        self.assertGreaterEqual(t.energy,0)
        self.assertEqual(p.read_bytes(),before)
if __name__=="__main__":unittest.main()
