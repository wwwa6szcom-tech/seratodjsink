import json, os, sqlite3, struct, tempfile, unittest
from pathlib import Path
from unittest.mock import patch
from shadyflow.library_import import Importer, discover_rows, safe_stat
from shadyflow.core import Store, Track, pack_embedding

class ImportTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory()
        self.home=Path(self.temp.name).resolve()
        self.music=self.home/"Music"; self.music.mkdir()
        self.vol=self.home/"External";self.vol.mkdir()
        self.db=self.home/"Library/Application Support/Serato/Library/master.sqlite"
        self.db.parent.mkdir(parents=True)
        self.store=Store(self.home/"cache")
        self.imp=Importer(self.store,self.home,[self.vol])
    def tearDown(self): self.temp.cleanup()
    def track(self,root,name):
        p=root/name;p.parent.mkdir(parents=True,exist_ok=True);p.touch();return p
    def make_db(self,rows):
        with sqlite3.connect(self.db) as c:
            c.execute("CREATE TABLE asset(id INTEGER PRIMARY KEY,portable_id TEXT,title TEXT,artist TEXT,bpm REAL,key TEXT,genre TEXT)")
            c.executemany("INSERT INTO asset VALUES(?,?,?,?,?,?,?)",rows)
            c.execute("CREATE TABLE history_entry(id INT, path TEXT)")
            c.execute("INSERT INTO history_entry VALUES(1,'not-a-library-track.mp3')")
    def test_metadata_import_and_resume(self):
        a=self.track(self.music,"A.mp3"); b=self.track(self.vol,"DJ/B.wav"); c=self.track(self.music,"other.mp3")
        self.make_db([(1,str(a),"Title","Artist",130,"8A","Trap"),(2,str(b),"External","Other",65,"8B","R&B"),(3,"Unanchored/missing.mp3","Missing","X",0,"","")])
        before=self.db.read_bytes()
        out=self.imp.inspect();self.assertEqual(out["serato_count"],3);self.assertEqual(out["count"],0)
        self.assertIn(str(self.music),out["suggested_roots"])
        self.imp.authorize([str(self.music),str(self.vol)])
        out=self.imp.sync()
        self.assertEqual(out["count"],2);self.assertEqual(out["unresolved_count"],1)
        loaded=self.store.load(); self.assertEqual(loaded[str(a)].artist,"Artist")
        self.assertEqual(loaded[str(b)].bpm,65); self.assertNotIn(str(c),loaded)
        loaded[str(a)].audio_embedding=pack_embedding([1,2]);loaded[str(a)].embedding_model="test"
        loaded[str(a)].manual_genre=True;loaded[str(a)].genre="Jazz";self.store.save(loaded)
        self.assertEqual(self.imp.sync()["changed_count"],0)
        self.assertEqual(self.store.load()[str(a)].genre,"Jazz")
        self.assertEqual(self.db.read_bytes(),before)
        b.unlink()
        self.assertEqual(self.imp.sync()["offline_count"],0) # DB snapshot only, physical verification deferred
        self.assertIn(str(b),self.store.load())
        verified=self.imp.verify()
        self.assertEqual(verified["available_count"],1)
        self.assertEqual(verified["file_unavailable_count"],1)
        self.assertEqual(verified["verified_count"],2)
        self.assertEqual(verified["unresolved_count"],1)
        self.assertEqual(self.imp.status()["count"],2)
        self.assertIsNone(self.imp.status()["available_count"]) # no stale availability claim
        self.assertEqual(self.imp.status()["last_available_count"],1)
        self.assertEqual(self.imp.status()["last_file_unavailable_count"],1)
        b.touch()
        self.assertEqual(self.imp.verify()["available_count"],2)
    def test_recent_birth_cache_is_local_and_index_bound(self):
        from types import SimpleNamespace
        import time
        a=self.track(self.music,"A.mp3"); b=self.track(self.music,"B.mp3")
        self.make_db([(1,str(a),"A","X",100,"8A","Trap"),(2,str(b),"B","Y",100,"8A","Trap")])
        self.imp.authorize([str(self.music)]);self.imp.sync()
        now=time.time()
        def checked(path,roots):
            # macOS birth time, never fallback to mtime.
            return SimpleNamespace(st_birthtime=now-(5 if path==str(a) else 16)*86400)
        with patch("shadyflow.library_import.safe_stat",side_effect=checked):
            outcome=self.imp.verify()
        self.assertNotIn("file_births",outcome)
        self.assertEqual(set(self.imp.recent_file_births(now=now)),{str(a)})
        self.assertEqual(self.imp.recent_file_births(now=now+12*86400),{})
        # Authorization or active index change invalidates the cache.
        self.imp.authorize([str(self.vol)])
        self.assertEqual(self.imp.recent_file_births(now=now),{})

    def test_reject_escape_and_unapproved(self):
        a=self.track(self.vol,"private.mp3")
        (self.music/"alias.mp3").symlink_to(a)
        (self.music/"linked").symlink_to(self.vol,target_is_directory=True)
        self.make_db([(1,str(a),"Other","X",90,"",""),(2,str(self.music/"alias.mp3"),"Alias","X",90,"","")])
        self.imp.authorize([str(self.music)])
        self.assertEqual(self.imp.sync()["count"],1) # lexical entry; never opened until checked
        self.assertIsNone(safe_stat(self.music/"alias.mp3",[self.music]))
    def test_legacy_external(self):
        a=self.track(self.vol,"Music/A.mp3")
        folder=self.vol/"_Serato_"/"Subcrates";folder.mkdir(parents=True)
        def rec(tag,data):return tag+struct.pack(">I",len(data))+data
        (folder/"test.crate").write_bytes(rec(b"otrk",rec(b"ptrk","Music/A.mp3".encode("utf-16-be"))+rec(b"tsng","Legacy".encode("utf-16-be"))))
        self.imp.authorize([str(self.vol)])
        self.assertEqual(self.imp.sync()["count"],1)
        self.assertEqual(self.store.load()[str(a)].title,"Legacy")
    def test_invalidated_file_retains_manual_only(self):
        a=self.track(self.music,"A.mp3")
        with sqlite3.connect(self.db) as c:
            c.execute("CREATE TABLE asset(portable_id TEXT,file_size INTEGER)")
            c.execute("INSERT INTO asset VALUES (?,?)",(str(a),1))
        self.imp.authorize([str(self.music)])
        self.imp.sync()
        ts=self.store.load();t=ts[str(a)];t.audio_embedding=pack_embedding([1,2]);t.embedding_model="test";t.manual_genre=True;t.genre="Jazz";self.store.save(ts)
        a.write_bytes(b"updated")
        with sqlite3.connect(self.db) as c:c.execute("UPDATE asset SET file_size=7")
        self.imp.sync();new=self.store.load()[str(a)]
        self.assertFalse(new.audio_embedding);self.assertEqual(new.genre,"Jazz")
    def test_real_schema_portable_id_and_track_name(self):
        a=self.track(self.music,"home.mp3"); b=self.track(self.vol,"Folder/volume.mp3")
        with sqlite3.connect(self.db) as c:
            c.execute("CREATE TABLE asset(id INTEGER PRIMARY KEY, location_id INTEGER, portable_id TEXT, file_name TEXT, name TEXT, artist TEXT, bpm REAL, key TEXT, genre TEXT, type TEXT, is_missing INTEGER, file_size INTEGER)")
            c.executemany("INSERT INTO asset VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",[
                (1,1,str(a).lstrip("/"),a.name,"Home Track","Artist A",80,"7A","Hip Hop","audio",0,0),
                (2,2,"Folder/volume.mp3",b.name,"Volume Track","Artist B",84,"8A","R&B","audio",0,0),
                (3,1,str(a.parent/"offline.mp3"),"offline.mp3","Missing","X",80,"8A","Trap","audio",1,100),
                (4,1,str(a.parent/"clip.mp3"),"clip.mp3","Video","X",80,"8A","Trap","video",0,100)])
        self.imp.authorize([str(self.music),str(self.vol)])
        with patch("os.walk",side_effect=AssertionError("no folder traversal")),patch("shadyflow.library_import.safe_stat",side_effect=AssertionError("no song stat")):
            report=self.imp.sync()
        self.assertEqual(report["count"],1);self.assertEqual(report["unresolved_count"],1);self.assertEqual(report["offline_count"],1)
        self.assertEqual(self.store.load()[str(a)].title,"Home Track")
        self.assertNotIn(str(b),self.store.load())
    def test_reauthorize_retains_known_disconnected_root(self):
        self.imp.authorize([str(self.vol)])
        self.vol.rmdir()
        self.imp.authorize([str(self.vol),str(self.music)])
        self.assertEqual(set(self.imp.status()["roots"]),{str(self.vol),str(self.music)})
        with self.assertRaises(FileNotFoundError):
            self.imp.authorize([str(self.home/"unknown")])
    def test_no_authorization(self):
        self.assertEqual(self.imp.status()["roots"],[])
        self.assertEqual(self.imp.sync()["state"],"authorization_required")
        with self.assertRaises(ValueError):self.imp.authorize(["/"])
    def test_bounded_batch_and_resume(self):
        a=self.track(self.music,"A.mp3");b=self.track(self.music,"B.mp3")
        self.make_db([(1,str(a),"A","X",100,"8A","Trap"),(2,str(b),"B","X",100,"8A","Trap")])
        self.imp.authorize([str(self.music)]);self.imp.sync()
        class Model: identity="test-model"
        def fake_analyze(path,source,hints,previous,model):
            from dataclasses import replace
            return replace(previous,mtime=Path(path).stat().st_mtime_ns,size=Path(path).stat().st_size,energy=.4,audio_embedding=pack_embedding([1,2]),embedding_model=model.identity,style_analysis_version="style-v1")
        with patch("shadyflow.audio.bundled_model",return_value="fake"),patch("shadyflow.audio.LocalGenreModel",return_value=Model()),patch("shadyflow.audio.analyze",side_effect=fake_analyze) as analyze:
            result=self.imp.analyze(1);self.assertEqual(result["analyzed_count"],1);self.assertEqual(result["audio_count"],1)
            result=self.imp.analyze(1);self.assertEqual(result["audio_count"],2)
            result=self.imp.analyze(1);self.assertEqual(result["analyzed_count"],0)
            self.assertEqual(analyze.call_count,2)
    def test_legacy_genre_analysis_backfill_abstention_once(self):
        from types import SimpleNamespace
        from unittest.mock import Mock
        a=self.track(self.music,"A.mp3")
        self.make_db([(1,str(a),"A","X",100,"8A","")])
        self.imp.authorize([str(self.music)]);self.imp.sync()
        tracks=self.store.load();t=tracks[str(a)];st=a.stat()
        t.mtime,t.size,t.energy=st.st_mtime_ns,st.st_size,.5
        t.audio_embedding=pack_embedding([1,2]);t.embedding_model="test-model"
        t.genre="Trap";t.genre_source="AI 预测 50%"
        self.store.save(tracks)
        model=SimpleNamespace(identity="test-model",analyze_content=Mock(return_value=("待确认",.3,pack_embedding([1,2]))))
        with patch("shadyflow.audio.bundled_model",return_value="fake"),patch("shadyflow.audio.LocalGenreModel",return_value=model),patch("shadyflow.audio.metadata",return_value=({},30.)):
            self.assertEqual(self.imp.analyze(1)["analyzed_count"],1)
            migrated=self.store.load()[str(a)]
            self.assertEqual(migrated.style_analysis_version,"style-v1")
            self.assertEqual(migrated.genre,"待确认")
            self.assertEqual(migrated.mtime,st.st_mtime_ns)
            self.assertEqual(self.imp.analyze(1)["analyzed_count"],0)
            model.analyze_content.assert_called_once()
    def test_batch_model_unavailable(self):
        self.imp.authorize([str(self.music)])
        with patch("shadyflow.audio.bundled_model",return_value=None):
            self.assertEqual(self.imp.analyze(1)["state"],"model_unavailable")

if __name__=="__main__": unittest.main()
