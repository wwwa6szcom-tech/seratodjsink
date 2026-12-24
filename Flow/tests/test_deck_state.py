"""Synthetic current-session/WAL contract; no user records."""
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch
from shadyflow.deck_state import snapshot, main


class DeckStateTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name) / "test.sqlite"
        self.con = sqlite3.connect(self.path)
        self.addCleanup(self.con.close)
        self.con.execute("PRAGMA journal_mode=WAL")
        self.con.executescript("""
        CREATE TABLE history_session(id INTEGER PRIMARY KEY,start_time INTEGER,end_time INTEGER);
        CREATE TABLE history_entry(id INTEGER PRIMARY KEY,session_id INTEGER,asset_id INTEGER,
           deck TEXT,start_time INTEGER,end_time INTEGER,played INTEGER,name TEXT,artist TEXT,
           portable_id TEXT,bpm REAL,key TEXT);
        """)
        self.launch = 1_700_000_000
        self.now = self.launch + 1000
        self.session(1, self.launch - 86400, self.launch - 86000)
        self.session(2, self.launch + 10, -1)

    def session(self, i, start, end):
        self.con.execute("INSERT INTO history_session VALUES(?,?,?)", (i, start, end))
        self.con.commit()

    def load(self, i, d, at, title, *, session=2, close=-1, played=0, artist="Artist"):
        self.con.execute("INSERT INTO history_entry VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
                         (i,session,i,str(d),at,close,played,title,artist,f"Music/{i}.mp3",112,"8A"))
        self.con.commit()

    def read(self, launch=None):
        return snapshot(self.path, self.launch if launch is None else launch, now=self.now)

    def test_load_before_play_replacement_and_ejection_wal(self):
        empty=self.read()
        self.assertTrue(empty["ok"])
        self.assertEqual([d["loaded"] for d in empty["decks"]],[False,False])
        self.load(10,1,self.launch+15,"First",played=1)
        self.load(11,2,self.launch+20,"Second",played=0)
        loaded=self.read()
        self.assertTrue(loaded["ok"])
        self.assertEqual([d["title"] for d in loaded["decks"]],["First","Second"])
        self.assertEqual(loaded["last_loaded"],2)
        self.assertNotIn("played",loaded["decks"][0])
        self.assertNotIn("transport",loaded["decks"][0])
        self.con.execute("UPDATE history_entry SET end_time=? WHERE id=11",(self.launch+25,))
        self.load(12,2,self.launch+25,"Third")
        replaced=self.read()
        self.assertEqual(replaced["decks"][1]["title"],"Third")
        self.assertEqual(replaced["decks"][1]["event_id"],12)
        self.con.execute("UPDATE history_entry SET end_time=? WHERE id=12",(self.launch+30,))
        self.con.commit()
        ejected=self.read()
        self.assertTrue(ejected["ok"])
        self.assertFalse(ejected["decks"][1]["loaded"])
        self.assertTrue(ejected["decks"][0]["loaded"])
        self.assertEqual(ejected["last_loaded"],1)

    def test_live_wal_observed_and_no_data_mutation(self):
        self.load(10,1,self.launch+15,"Novel")
        before=self.con.execute("SELECT * FROM history_entry").fetchall()
        b=self.read()
        self.assertEqual(b["decks"][0]["title"],"Novel")
        self.assertEqual(before,self.con.execute("SELECT * FROM history_entry").fetchall())
        # A writer's uncommitted change is not a loaded state.
        self.con.execute("UPDATE history_entry SET name='Uncommitted' WHERE id=10")
        self.assertEqual(self.read()["decks"][0]["title"],"Novel")
        self.con.rollback()

    def test_stale_or_closed_session_never_reused(self):
        self.load(10,1,self.launch+15,"Old")
        self.assertEqual(self.read(self.launch+500)["state"],"session_stale")
        self.session(3,self.launch+100,self.launch+200)
        self.assertEqual(self.read()["state"],"session_closed")

    def test_ignores_prior_row_and_orphan_prior_launch(self):
        self.con.execute("UPDATE history_session SET end_time=-1 WHERE id=1")
        self.con.commit()
        self.load(1,1,self.launch-86390,"Stale",session=1)
        self.assertTrue(self.read()["ok"])
        self.assertFalse(self.read()["decks"][0]["loaded"])

    def test_orphaned_load_and_ambiguous_session(self):
        self.load(10,1,self.launch+15,"First")
        self.load(11,2,self.launch+17,"Other deck")
        self.load(12,1,self.launch+20,"Replacement")
        result=self.read()
        self.assertTrue(result["ok"])
        self.assertEqual([d["event_id"] for d in result["decks"]],[12,11])
        self.assertEqual(result["last_loaded"],1)
        self.con.execute("UPDATE history_entry SET end_time=? WHERE id=12",(self.launch+25,))
        self.con.commit()
        self.assertEqual([d["loaded"] for d in self.read()["decks"]],[False,True])
        self.session(3,self.launch+30,-1)
        self.assertEqual(self.read()["state"],"session_ambiguous")

    def test_bad_deck_bad_timestamp(self):
        self.load(10,3,self.launch+15,"Unsupported")
        self.assertEqual(self.read()["state"],"deck_unverified")
        self.con.execute("DELETE FROM history_entry")
        self.con.commit()
        self.load(11,1,self.launch-50,"Impossible")
        self.assertEqual(self.read()["state"],"load_unverified")

    def test_entrypoint_output(self):
        import io,json
        self.load(10,1,self.launch+15,"Verified")
        output=io.StringIO()
        with patch("shadyflow.deck_state.default_db",return_value=self.path), patch("sys.stdout",output):
            self.assertEqual(main(["--launch-time",str(self.launch)]),0)
        result=json.loads(output.getvalue())
        self.assertEqual(result["decks"][0]["title"],"Verified")
        self.assertTrue(result["ok"])


if __name__=="__main__":
    unittest.main()
