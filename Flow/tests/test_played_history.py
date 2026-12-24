"""Only synthetic Serato schema/metadata; no music content is generated or read."""
from pathlib import Path
import sqlite3
import tempfile
from unittest import TestCase
from unittest.mock import patch

from shadyflow.core import Track, Store
from shadyflow.played_history import read_played_session, MAX_PLAYED_TRACKS
from shadyflow.library_import import safe_stat, Importer, atomic_json, path_signature
from shadyflow.live import response_for

NOW=1798102266

class PlayedHistoryTests(TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup)
        self.root=Path(self.tmp.name).resolve();self.music=self.root/"music";self.music.mkdir()
        self.db=self.root/"master.sqlite";self.tracks={};self.ids={};self.i=0
        with sqlite3.connect(self.db) as con:
            con.executescript("""
                CREATE TABLE asset(id INTEGER PRIMARY KEY,portable_id TEXT,time_added INTEGER,dj_play_count INTEGER);
                CREATE TABLE history_session(id INTEGER PRIMARY KEY,start_time INTEGER,end_time INTEGER);
                CREATE TABLE history_entry(id INTEGER PRIMARY KEY,asset_id INTEGER,portable_id TEXT,
                    session_id INTEGER,start_time INTEGER,end_time INTEGER,played INTEGER,deck TEXT,
                    name TEXT,artist TEXT,bpm REAL,key TEXT,genre TEXT);
                CREATE INDEX by_session ON history_entry(session_id);
                INSERT INTO history_session VALUES(1,1798092266,1798093266);
                INSERT INTO history_session VALUES(2,1798101266,-1);
            """)
    def track(self,name,exists=True):
        path=self.music/(name+".mp3")
        if exists:path.touch()
        t=Track(str(path),name,"Cache artist",110,"8A","House")
        self.tracks[t.path]=t;self.i+=1;self.ids[name]=(self.i,t.path)
        with sqlite3.connect(self.db) as con:
            con.execute("INSERT INTO asset VALUES(?,?,?,10)",(self.i,t.path,NOW-10000))
        return t
    def event(self,name,begin,end,played=1,session=2,raw=None,metadata=True):
        aid,path=self.ids.get(name,(None,str(self.music/(name+".mp3"))))
        with sqlite3.connect(self.db) as con:
            con.execute("INSERT INTO history_entry(asset_id,portable_id,session_id,start_time,end_time,played,deck,name,artist,bpm,key,genre) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
                (aid,path if raw is None else raw,session,begin,end,played,"1",
                 name if metadata else None,"Recorded artist" if metadata else None,123 if metadata else None,
                 "7A" if metadata else None,"Trap" if metadata else None))
    def payload(self,sid=2,roots=None,current=None):
        roots=[self.music] if roots is None else roots
        snap=read_played_session(self.db,sid,now=NOW)
        return snap.payload(self.tracks,roots,lambda t:safe_stat(t.path,roots),current_path=current)

    def test_exact_session_completed_played_and_distinct_repeat_events(self):
        a=self.track("A");b=self.track("B");c=self.track("Missing",False)
        self.event("A",NOW-800,NOW-700)
        self.event("B",NOW-650,NOW-649)  # explicitly marked short
        self.event("A",NOW-600,NOW-500)
        self.event("Missing",NOW-400,NOW-300)
        self.event("A",NOW-200,-1)       # still loaded: never included
        self.event("B",NOW-170,NOW-160,played=0)
        self.event("B",NOW-9900,NOW-9800,session=1)
        before=self.db.read_bytes();r=self.payload(current=a.path)
        self.assertEqual(r["played_history_state"],"ready")
        self.assertEqual(r["session_recorded_count"],4)
        self.assertEqual([x["title"] for x in r["played_tracks"]],["Missing","A","B","A"])
        self.assertEqual(len({x["id"] for x in r["played_tracks"]}),4)
        self.assertEqual(r["previous_track"]["title"],"Missing")
        self.assertNotIn("artwork_file",r["played_tracks"][0])
        self.assertEqual(r["played_tracks"][1]["artwork_file"],a.path)
        self.assertEqual(r["played_tracks"][2]["bpm"],123)
        self.assertEqual(r["played_tracks"][2]["key"],"7A")
        self.assertEqual(r["played_tracks"][2]["genre"],"Trap")
        self.assertEqual(r["played_tracks"][2]["last_played_at"],NOW-649)
        self.assertEqual(self.db.read_bytes(),before)
        self.assertTrue(all("path" not in x and "portable_id" not in x for x in r["played_tracks"]))

    def test_previous_skips_exact_current_repeated_even_when_latest(self):
        a=self.track("A");b=self.track("B")
        self.event("B",NOW-800,NOW-700)
        self.event("A",NOW-600,NOW-500)
        self.event("A",NOW-400,NOW-300)
        r=self.payload(current=a.path)
        self.assertEqual(r["previous_track"]["title"],"B")
        self.assertEqual([x["title"] for x in r["played_tracks"]],["A","A","B"])

    def test_no_roots_metadata_only_and_no_current_guess(self):
        a=self.track("A");b=self.track("B")
        self.event("A",NOW-800,NOW-700)
        self.event("B",NOW-600,NOW-500)
        snap=read_played_session(self.db,2,now=NOW)
        with patch("shadyflow.played_history.inside",side_effect=AssertionError("no roots cannot authorize artwork")):
            result=snap.payload(self.tracks,[],lambda t: (_ for _ in ()).throw(AssertionError("no stat")))
        self.assertEqual(result["session_recorded_count"],2)
        self.assertTrue(all("artwork_file" not in x for x in result["played_tracks"]))
        unresolved=snap.payload(self.tracks,[],reference_portable_id="unanchored.mp3")
        self.assertIsNone(unresolved["previous_track"])

    def test_wrong_or_closed_session_rejected(self):
        self.track("A");self.event("A",NOW-800,NOW-700)
        for sid in (None,1,3):
            r=self.payload(sid=sid)
            self.assertEqual(r["played_tracks"],[])
            self.assertIsNone(r["session_recorded_count"])
        # A restart/new session invalidates old caller identity.
        with sqlite3.connect(self.db) as con:
            con.execute("INSERT INTO history_session VALUES(3,?,-1)",(NOW-100,))
        self.assertEqual(self.payload(sid=2)["played_history_state"],"session_unverified")

    def test_limit_72_and_unknown_path_not_used_for_previous(self):
        a=self.track("A");b=self.track("B")
        self.event("B",NOW-950,NOW-900)
        for i in range(80):self.event("A",NOW-800+i*3,NOW-798+i*3)
        self.event("Unindexed",NOW-400,NOW-399,raw="unanchored.mp3")
        r=self.payload(current=a.path)
        self.assertEqual(len(r["played_tracks"]),MAX_PLAYED_TRACKS)
        self.assertEqual(r["session_recorded_count"],82)
        self.assertEqual(r["played_tracks"][0]["title"],"Unindexed")
        self.assertNotIn("artwork_file",r["played_tracks"][0])
        self.assertEqual(r["previous_track"]["title"],"B")

    def test_status_and_ai_return_recorded_plays_without_touching_anti_repeat_count(self):
        a=self.track("A");b=self.track("B")
        self.event("B",NOW-800,NOW-799) # recorded but too short for anti-repeat
        store=Store(self.root/"index");store.save(self.tracks)
        importer=Importer(store);importer.authorize([str(self.music)])
        paths=sorted(self.tracks);atomic_json(importer.snapshot,dict(paths=paths,signature=path_signature(paths),missing=0,unresolved=0))
        # Freeze both history and category clocks at the fixture session.
        with patch("shadyflow.played_history.time.time",return_value=NOW), \
             patch("shadyflow.history_categories.time.time",return_value=NOW):
            status=response_for(store,status_only=True,browse_categories=True,history_db=self.db,current_session_id=2)
            active=response_for(store,"A","Cache artist",history_db=self.db,current_session_id=2,reference_portable_id=a.path)
        self.assertEqual(status["played_tracks"][0]["title"],"B")
        self.assertEqual(active["previous_track"]["title"],"B")
        self.assertEqual(active["session_recorded_count"],1)
        self.assertEqual(active["session_played_count"],0)
        self.assertIn("B",[m["title"] for m in active["matches"]])
