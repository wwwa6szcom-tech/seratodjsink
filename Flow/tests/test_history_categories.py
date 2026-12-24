"""Read-only history categories with real Serato 4-style tables and metadata only."""
from __future__ import annotations
from pathlib import Path
import sqlite3
import tempfile
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import patch

from shadyflow.core import Track
from shadyflow.history_categories import (category_context, capture_birthtimes,
    birthtime_still_matches, DAY, NEW_DAYS, CategoryMemory)

NOW=1798102266

class CategoriesTests(TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.folder=Path(self.temp.name)
        self.db=self.folder/"master.sqlite"
        self.music=self.folder/"music";self.music.mkdir()
        self.tracks={}
        self.assets={}
        self.i=0
        self.con=sqlite3.connect(self.db)
        self.addCleanup(self.con.close)
        self.con.executescript("""
            CREATE TABLE asset(id INTEGER PRIMARY KEY, location_id INTEGER,
                portable_id TEXT, type TEXT, is_missing INTEGER, time_added INTEGER,
                time_modified INTEGER, dj_play_count INTEGER,dj_recently_played INTEGER);
            CREATE TABLE history_session(id INTEGER PRIMARY KEY,start_time INTEGER,end_time INTEGER);
            CREATE TABLE history_entry(id INTEGER PRIMARY KEY,location_id INTEGER,portable_id TEXT,
                asset_id INTEGER,session_id INTEGER,start_time INTEGER,end_time INTEGER,played INTEGER,deck TEXT);
            CREATE INDEX hist_asset ON history_entry(asset_id);
            CREATE INDEX hist_session ON history_entry(session_id);
        """)
    def asset(self,name,added=None,count=1,missing=False):
        path=str(self.music/(name+".mp3"))
        # A non-audio placeholder; categories never read media.
        Path(path).write_bytes(b"fixture")
        self.i+=1;aid=self.i
        self.tracks[path]=Track(path,title=name,artist="Fixture")
        self.assets[name]=(aid,path)
        self.con.execute("INSERT INTO asset VALUES(?,?,?,'audio',?,?,?,?,0)",(
            aid,1,path,int(missing),NOW-100*DAY if added is None else added,NOW,count))
        return path
    def session(self,sid,age=40,active=False):
        start=NOW-age*DAY
        end=-1 if active else start+3*3600
        self.con.execute("INSERT INTO history_session VALUES(?,?,?)",(sid,start,end))
        return start
    def event(self,name,sid,start,duration=120,deck="1",played=1,open_row=False,other_path=None):
        aid,path=self.assets[name]
        self.con.execute("INSERT INTO history_entry(location_id,portable_id,asset_id,session_id,start_time,end_time,played,deck) VALUES(1,?,?,?,?,?,?,?)",
            (other_path if other_path is not None else path,aid,sid,start,-1 if open_row else start+duration,played,deck))
    def query(self,current=None,**kw):
        self.con.commit()
        return category_context(self.db,current,self.tracks,[self.music],now=NOW,**kw)

    def test_habits_direction_same_session_different_deck_no_bridge(self):
        a=self.asset("A");b=self.asset("B");c=self.asset("C")
        s=self.session(1)
        self.event("A",1,s,deck="1");self.event("B",1,s+60,deck="2")
        self.event("A",1,s+200,deck="1");self.event("B",1,s+260,deck="2")
        # A then C same deck; should not count. B then A reverse direction.
        self.event("A",1,s+400,deck="1");self.event("C",1,s+460,deck="1")
        s2=self.session(2,39);self.event("A",2,s2)
        s3=self.session(3,38);self.event("C",3,s3,deck="2")
        result=self.query(a)
        self.assertEqual(result["state"],"ready")
        self.assertEqual(result["habits"][b],{"count":2,"last_transition_at":s+260})
        self.assertNotIn(c,result["habits"])
        self.assertGreaterEqual(self.query(b)["habits"].get(a,{}).get("count",0),1)

    def test_habit_ambiguity_unresolved_entries_and_dwell(self):
        a=self.asset("A");b=self.asset("B");c=self.asset("C")
        s=self.session(1)
        # Simultaneous starts have no reliable direction.
        self.event("A",1,s,deck="1")
        self.event("B",1,s+60,deck="2")
        self.event("C",1,s+60,deck="3")
        # Unresolved qualified intermediate load blocks A->C.
        self.event("A",1,s+200)
        self.event("B",1,s+260,deck="2",other_path="/outside.mp3")
        self.event("C",1,s+320,deck="3")
        # Open/immediate/played=0 not historical evidence.
        self.event("A",1,s+500)
        self.event("B",1,s+560,duration=2,deck="2")
        self.event("B",1,s+570,deck="2",played=0)
        self.event("B",1,s+580,deck="2",open_row=True)
        self.assertEqual(self.query(a)["habits"],{})

    def test_new_15_days_and_true_birthtime_not_modification(self):
        a=self.asset("Current",NOW-1)
        recent=self.asset("Recent",NOW-15*DAY)
        old=self.asset("Old",NOW-15*DAY-1)
        birth=self.asset("Local creation",NOW-100*DAY)
        missing=self.asset("Missing",NOW-100,missing=True)
        future=self.asset("Future",NOW+1)
        self.assertEqual(NEW_DAYS,15)
        # file_births from authorized offstage snapshot, no live stat.
        births={birth:NOW-4*DAY,old:NOW-16*DAY,"/outside.mp3":NOW-1}
        with patch("shadyflow.history_categories.safe_stat",side_effect=AssertionError("no live file scan")):
            result=self.query(a,file_births=births)
        self.assertEqual(set(result["new"]),{recent,birth})
        self.assertEqual(result["new"][recent]["source"],"serato_added")
        self.assertEqual(result["new"][birth]["source"],"file_birthtime")
        self.assertEqual(result["new"][birth]["birthtime"],NOW-4*DAY)
        self.assertNotIn(missing,result["new"]);self.assertNotIn(future,result["new"])
        self.assertTrue(birthtime_still_matches(result["new"][birth],SimpleNamespace(st_birthtime=NOW-4*DAY)))
        self.assertFalse(birthtime_still_matches(result["new"][birth],SimpleNamespace(st_birthtime=NOW-5*DAY)))

    def test_dormant_known_last_count_not_unknown_or_current_session(self):
        old=self.asset("Old",count=50)
        zero=self.asset("Count zero",count=0)
        unknown=self.asset("No history",count=42)
        recent=self.asset("Recently played",count=3)
        conflict=self.asset("Reset count",count=0)
        now_played=self.asset("Current session",count=7)
        s=self.session(1,60)
        for n in ("Old","Reset count","Current session"):self.event(n,1,s)
        r=self.session(2,3);self.event("Recently played",2,r)
        live=self.session(3,0,active=True)
        # Shift into valid current time window, closed row + open load.
        self.event("Current session",3,live-240,duration=120)
        self.event("No history",3,live-30,open_row=True)
        result=self.query(current_session_id=3)
        self.assertEqual(set(result["dormant"]),{old})
        self.assertEqual(result["dormant"][old]["play_count"],50)
        self.assertEqual(result["dormant"][old]["last_played_at"],s+120)
        self.assertEqual(result["current_session_played"],{now_played})
        self.assertNotIn(zero,result["dormant"]);self.assertNotIn(unknown,result["dormant"])
        self.assertNotIn(recent,result["dormant"]);self.assertNotIn(conflict,result["dormant"])
        self.assertEqual(result["unknowns"]["conflicting_count"],1)

    def test_current_session_excluded_even_if_session_closed(self):
        a=self.asset("A");b=self.asset("B")
        s=self.session(1,40)
        self.event("A",1,s,deck="1");self.event("B",1,s+60,deck="2")
        result=self.query(a,current_session_id=1)
        self.assertEqual(result["habits"],{})
        self.assertEqual(result["current_session_played"],{a,b})
        self.assertEqual(result["dormant"],{})

    def test_offstage_birthtime_capture_does_not_substitute_ctime(self):
        a=self.asset("A");b=self.asset("B")
        with patch("shadyflow.history_categories.safe_stat",side_effect=[
            SimpleNamespace(st_birthtime=NOW-DAY,st_mtime_ns=123,st_size=10),
            SimpleNamespace(st_ctime=NOW-DAY,st_mtime_ns=321,st_size=20),
        ]):
            births=capture_birthtimes(self.tracks,[self.music],now=NOW,yield_every=0)
        self.assertEqual(births,{a:{"birthtime":NOW-DAY,"mtime_ns":123,"size":10}})

    def test_verified_identity_and_read_only_database(self):
        a=self.asset("A");b=self.asset("B",added=NOW-DAY)
        s=self.session(1)
        self.event("A",1,s);self.event("B",1,s+100,deck="2")
        self.con.commit();before=self.db.read_bytes()
        result=self.query(a,reference_portable_id=b)
        self.assertEqual(result["habits"],{})
        self.assertIn(b,result["new"])
        self.assertEqual(self.db.read_bytes(),before)

    def test_missing_schema_and_history_limit_no_fabricated_dormant(self):
        a=self.asset("A",added=NOW-DAY)
        self.con.commit()
        self.con.execute("DROP TABLE history_entry");self.con.commit()
        result=self.query()
        self.assertEqual(result["state"],"history_unsupported")
        self.assertIn(a,result["new"])
        self.assertEqual(result["dormant"],{})

    def test_inaccessible_paths_are_only_metadata_until_display_validation(self):
        a=self.asset("A",added=NOW-DAY)
        Path(a).unlink()
        result=self.query()
        # Local metadata context remains; final verified_live_matches MUST
        # require safe_stat actual file availability, never display directly.
        self.assertIn(a,result["new"])


    def test_resident_cache_all_refs_and_dynamic_session_repeats(self):
        a=self.asset("A");b=self.asset("B",added=NOW-DAY);c=self.asset("C")
        s=self.session(1,40)
        self.event("A",1,s,deck="1");self.event("B",1,s+60,deck="2")
        self.event("C",1,s+200,deck="1");self.event("A",1,s+250,deck="2")
        live=self.session(2,0,active=True)
        mem=CategoryMemory()
        first=self.query(a,memory=mem,index_identity="generation-1",current_session_id=2)
        self.assertEqual(first["habits"][b]["count"],1)
        self.assertEqual(mem.build_count,1)
        self.assertFalse(first["cache_hit"])
        # A different confirmed deck/reference reuses all historical links.
        second=self.query(c,memory=mem,index_identity="generation-1",current_session_id=2)
        self.assertEqual(second["habits"][a]["count"],1)
        self.assertTrue(second["cache_hit"])
        self.assertEqual(mem.build_count,1)
        # Add a closed session play while performing. Only dynamic session
        # query should change, not the completed-history summary.
        self.event("B",2,live-240,duration=120)
        self.con.execute("UPDATE asset SET dj_play_count=dj_play_count+1 WHERE id=?",(self.assets["B"][0],))
        filtered=self.query(a,memory=mem,index_identity="generation-1",current_session_id=2)
        self.assertTrue(filtered["cache_hit"])
        self.assertEqual(mem.build_count,1)
        self.assertIn(b,filtered["current_session_played"])
        self.assertNotIn(b,filtered["habits"]);self.assertNotIn(b,filtered["new"])
        allowed=self.query(a,memory=mem,index_identity="generation-1",current_session_id=2,avoid_repeats=False)
        self.assertIn(b,allowed["habits"]);self.assertIn(b,allowed["new"])
        self.assertTrue(allowed["cache_hit"])
        # Current-played track is no longer dormant regardless of toggle.
        self.assertNotIn(b,allowed["dormant"])

    def test_cache_invalidates_index_asset_date_and_completed_session(self):
        a=self.asset("A");b=self.asset("B")
        s=self.session(1)
        self.event("A",1,s);self.event("B",1,s+60,deck="2")
        mem=CategoryMemory()
        self.assertFalse(self.query(a,memory=mem,index_identity="i1")["cache_hit"])
        self.assertTrue(self.query(a,memory=mem,index_identity="i1")["cache_hit"])
        # Valid changed Serato added date invalidates even if path list same.
        self.con.execute("UPDATE asset SET time_added=? WHERE id=?",(NOW-DAY,self.assets["B"][0]))
        added=self.query(a,memory=mem,index_identity="i1")
        self.assertFalse(added["cache_hit"]);self.assertIn(b,added["new"])
        self.assertFalse(self.query(a,memory=mem,index_identity="i2")["cache_hit"])
        s2=self.session(2,35)
        self.event("A",2,s2);self.event("B",2,s2+60,deck="2")
        closed=self.query(a,memory=mem,index_identity="i2")
        self.assertFalse(closed["cache_hit"])
        self.assertEqual(closed["habits"][b]["count"],2)
        self.assertEqual(mem.build_count,4)

    def test_warm_query_does_not_scan_full_history(self):
        a=self.asset("A");b=self.asset("B")
        s=self.session(1);self.event("A",1,s);self.event("B",1,s+60,deck="2")
        mem=CategoryMemory();self.query(a,memory=mem,index_identity="i1")
        from shadyflow.serato import connect
        queries=[]
        def trace_connect(db):
            conn=connect(db);conn.set_trace_callback(queries.append);return conn
        with patch("shadyflow.history_categories.connect",side_effect=trace_connect):
            self.assertTrue(self.query(b,memory=mem,index_identity="i1")["cache_hit"])
        self.assertFalse(any("FROM history_entry h JOIN history_session" in q for q in queries))
        self.assertFalse(any("SELECT count(*) FROM (SELECT id FROM history_entry" in q for q in queries))


    def test_other_open_sessions_not_attributed_to_verified_current(self):
        a=self.asset("A");b=self.asset("B");c=self.asset("C")
        old=self.session(1,60)
        self.event("A",1,old,deck="1");self.event("B",1,old+60,deck="2")
        orphan=self.session(2,5,active=True)
        self.event("C",2,orphan)
        live=self.session(3,0,active=True)
        self.event("B",3,live-240,duration=120)
        mem=CategoryMemory()
        verified=self.query(a,memory=mem,index_identity="i1",current_session_id=3)
        self.assertTrue(verified["current_session_verified"])
        self.assertEqual(verified["current_session_played"],{b})
        self.assertNotIn(c,verified["current_session_played"])
        unverified=self.query(a,memory=mem,index_identity="i1")
        self.assertFalse(unverified["current_session_verified"])
        self.assertEqual(unverified["current_session_played"],set())
        # Open session evidence is never treated as historic or dormant.
        self.assertNotIn(b,unverified["dormant"])


    def test_cold_generation_budget_exceeds_old_2_5_second_cutoff(self):
        a=self.asset("A");b=self.asset("B",added=NOW-DAY)
        s=self.session(1);self.event("A",1,s);self.event("B",1,s+60,deck="2")
        mem=CategoryMemory();clock=[100.]
        build=mem._build_history
        def cold_build(*args,**kwargs):
            clock[0]+=3.
            return build(*args,**kwargs)
        # On a cold database, advancing past the previous 2.5 s limit must
        # still permit a complete bounded first-generation result.
        with patch("shadyflow.history_categories.time.monotonic",side_effect=lambda:clock[0]), \
             patch.object(mem,"_build_history",side_effect=cold_build):
            result=self.query(a,memory=mem,index_identity="cold")
            self.assertEqual(result["state"],"ready")
            self.assertEqual(result["habits"][b]["count"],1)
            self.assertEqual(mem.build_count,1)

    def test_interrupted_history_keeps_only_complete_date_metadata_and_reuses_it(self):
        a=self.asset("A");b=self.asset("B",added=NOW-DAY)
        s=self.session(1);self.event("A",1,s);self.event("B",1,s+60,deck="2")
        mem=CategoryMemory()
        with patch.object(mem,"_build_history",side_effect=TimeoutError):
            partial=self.query(a,memory=mem,index_identity="cold")
        self.assertEqual(partial["state"],"deadline")
        self.assertEqual(set(partial["new"]),{b})
        self.assertEqual(partial["habits"],{})
        self.assertEqual(partial["dormant"],{})
        self.assertEqual(mem.build_count,0)
        self.assertEqual(mem.metadata_build_count,1)
        # Retry the complete history independently; no re-read of asset rows.
        with patch.object(mem,"_build_metadata",side_effect=AssertionError("asset metadata already verified")):
            done=self.query(a,memory=mem,index_identity="cold")
        self.assertEqual(done["state"],"ready")
        self.assertEqual(done["habits"][b]["count"],1)
        self.assertEqual(mem.build_count,1)
        self.assertEqual(mem.metadata_build_count,1)

    def test_explicit_deadline_stays_hard(self):
        self.asset("A")
        r=self.query(deadline_seconds=0)
        self.assertEqual(r["state"],"deadline")
        self.assertEqual(r["new"],{})
