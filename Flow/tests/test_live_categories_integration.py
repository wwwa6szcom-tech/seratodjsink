import json, sqlite3, tempfile, time, unittest
from unittest.mock import patch
from pathlib import Path
from shadyflow.core import Store,Track
from shadyflow.library_import import Importer,atomic_json,path_signature
from shadyflow.live import response_for,parse_args,run

class CategoryIntegrationTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup)
        self.root=Path(self.tmp.name).resolve()
        self.music=self.root/"music";self.music.mkdir()
        self.store=Store(self.root/"cache")
        self.db=self.root/"master.sqlite"
        self.now=int(time.time())
        self.tracks={}
        for name in ("Reference","Habit Remix","Already Used","Recently Added","Dormant",
                     "Missing New","Unknown"):
            path=self.music/(name+".mp3")
            if name!="Missing New":path.touch()
            self.tracks[name]=Track(str(path),name,"Fixture Artist",100,"8A","House",mtime=0,size=0)
        self.store.save({t.path:t for t in self.tracks.values()})
        imp=Importer(self.store);imp.authorize([str(self.music)])
        paths=sorted(t.path for t in self.tracks.values())
        atomic_json(imp.snapshot,dict(paths=paths,signature=path_signature(paths),missing=0,unresolved=0))
        ids={n:i for i,n in enumerate(self.tracks,1)}
        with sqlite3.connect(self.db) as con:
            con.executescript("""
            CREATE TABLE asset(id INTEGER PRIMARY KEY,portable_id TEXT,time_added INTEGER,dj_play_count INTEGER,type TEXT,is_missing INTEGER);
            CREATE TABLE history_session(id INTEGER PRIMARY KEY,start_time INTEGER,end_time INTEGER);
            CREATE TABLE history_entry(id INTEGER PRIMARY KEY,session_id INTEGER,asset_id INTEGER,portable_id TEXT,deck TEXT,played INTEGER,start_time INTEGER,end_time INTEGER);
            CREATE INDEX history_entry__asset_id ON history_entry(asset_id);
            CREATE INDEX history_entry__session_id ON history_entry(session_id);
            """)
            con.executemany("INSERT INTO asset VALUES(?,?,?,?,?,?)",[(ids[n],t.path,self.now-(5 if n in ("Recently Added","Missing New") else 100)*86400,0 if n=="Unknown" else 10,"audio",0) for n,t in self.tracks.items()])
            rows=[];eid=0
            for session,days in ((1,100),(2,60),(3,0)):
                start=self.now-days*86400-1500
                con.execute("INSERT INTO history_session VALUES(?,?,?)",(session,start,-1 if session==3 else start+1000))
                ordered=[("Reference",1,start+10,start+100),("Habit Remix",2,start+70,start+180),("Dormant",1,start+150,start+250)] if session!=3 else [
                    ("Already Used",2,start+10,start+200),("Reference",1,start+100,-1)]
                for name,deck,begin,end in ordered:
                    eid+=1;rows.append((eid,session,ids[name],self.tracks[name].path,str(deck),1,begin,end))
            con.executemany("INSERT INTO history_entry VALUES(?,?,?,?,?,?,?,?)",rows)
    def test_single_result_has_four_verified_categories(self):
        r=response_for(self.store,"Reference","Fixture Artist",history_db=self.db,
                       reference_portable_id=self.tracks["Reference"].path,current_session_id=3)
        self.assertEqual(r["state"],"ready")
        self.assertEqual(r["history_state"],"ready")
        self.assertEqual(r["session_played_count"],1)
        self.assertEqual(r["habits"][0]["title"],"Habit Remix")
        self.assertEqual(r["habits"][0]["history_count"],2)
        self.assertEqual([m["title"] for m in r["new_tracks"]],["Recently Added"])
        self.assertTrue(any(m["title"]=="Dormant" and m["play_count"]==10 for m in r["dormant"]))
        for category in ("matches","habits","new_tracks","dormant"):
            self.assertNotIn("Already Used",[m["title"] for m in r[category]])
            self.assertNotIn("Missing New",[m["title"] for m in r[category]])
            self.assertTrue(all("path" not in m for m in r[category]))
            # Artwork paths exist only for authorized, positively verified
            # recommendations; never expose missing/unapproved tracks.
            self.assertTrue(all(Path(m["artwork_file"]).is_file() and Path(m["artwork_file"]).parent==self.music
                                for m in r[category]))
        self.assertEqual(r["reference"]["artwork_file"],self.tracks["Reference"].path)
    def test_fast_pass_excludes_recorded_session_and_skips_global_history(self):
        with patch("shadyflow.live.category_context",side_effect=AssertionError("fast pass must skip history join")):
            r=response_for(self.store,"Reference","Fixture Artist",history_db=self.db,
                reference_portable_id=self.tracks["Reference"].path,current_session_id=3,use_history=False)
        self.assertEqual(r["state"],"ready")
        self.assertNotIn("Already Used",[m["title"] for m in r["matches"]])
        self.assertEqual(r["habits"],[])

    def test_toggle_cli_parser(self):
        args=parse_args(["--title=Reference","--artist=Fixture Artist","--include-played","--current-session-id=3"])
        self.assertTrue(args.include_played)
        self.assertEqual(args.current_session_id,3)
    def test_current_session_repeat_toggle_preserves_exact_evidence(self):
        r=response_for(self.store,"Reference","Fixture Artist",history_db=self.db,
                       reference_portable_id=self.tracks["Reference"].path,current_session_id=3,include_played=True)
        self.assertIn("Already Used",[m["title"] for m in r["matches"]])
        self.assertNotIn("Already Used",[m["title"] for m in r["dormant"]])
    def test_empty_deck_prewarm_reuses_metadata_summary(self):
        from shadyflow.live_server import SnapshotProvider
        provider=SnapshotProvider(self.store)
        r=response_for(self.store,status_only=True,prepare_categories=True,
                       snapshot_provider=provider,history_db=self.db,current_session_id=3)
        self.assertEqual(r["history_state"],"ready")
        self.assertEqual(r["matches"],[])
        self.assertEqual(provider.category_memory.build_count,1)
        r=response_for(self.store,"Reference","Fixture Artist",history_db=self.db,
                       reference_portable_id=self.tracks["Reference"].path,current_session_id=3,snapshot_provider=provider)
        self.assertEqual(provider.category_memory.build_count,1)
        self.assertEqual(r["habits"][0]["history_count"],2)
    def test_browse_new_and_dormant_without_reference(self):
        r=response_for(self.store,status_only=True,browse_categories=True,history_db=self.db,current_session_id=3)
        self.assertIsNone(r["reference"])
        self.assertEqual(r["matches"],[])
        self.assertEqual(r["habits"],[])
        self.assertEqual([m["title"] for m in r["new_tracks"]],["Recently Added"])
        self.assertTrue(any(m["title"]=="Dormant" and m["score"]==0 for m in r["dormant"]))


    def test_resident_browse_deadline_keeps_new_and_retry_reuses_asset_stage(self):
        from shadyflow.live_server import SnapshotProvider,handle_request
        from shadyflow.history_categories import CategoryMemory
        provider=SnapshotProvider(self.store)
        request=json.dumps({"id":1,"args":["--status","--browse-categories","--current-session-id=3"]})
        with patch("shadyflow.live.default_db",return_value=self.db), \
             patch.object(CategoryMemory,"_build_history",side_effect=TimeoutError):
            first=handle_request(provider,request)["result"]
        self.assertEqual(first["state"],"ready")
        self.assertEqual(first["history_state"],"deadline")
        self.assertEqual([m["title"] for m in first["new_tracks"]],["Recently Added"])
        self.assertEqual(first["habits"],[])
        self.assertEqual(first["dormant"],[])
        self.assertEqual(provider.category_memory.metadata_build_count,1)
        self.assertEqual(provider.category_memory.build_count,0)
        with patch("shadyflow.live.default_db",return_value=self.db), \
             patch.object(CategoryMemory,"_build_metadata",side_effect=AssertionError("metadata already cached")):
            second=handle_request(provider,request)["result"]
        self.assertEqual(second["history_state"],"ready")
        self.assertTrue(any(m["title"]=="Dormant" for m in second["dormant"]))
        self.assertEqual(provider.category_memory.build_count,1)
        self.assertEqual(provider.category_memory.metadata_build_count,1)

    def test_active_ai_still_returns_content_matches_without_second_history_scan_on_deadline(self):
        from shadyflow.history_categories import CategoryMemory
        with patch.object(CategoryMemory,"_build_history",side_effect=TimeoutError), \
             patch("shadyflow.live.history_counts",side_effect=AssertionError("deadline must not cause second history query")):
            r=response_for(self.store,"Reference","Fixture Artist",history_db=self.db,
                reference_portable_id=self.tracks["Reference"].path,current_session_id=3)
        self.assertEqual(r["state"],"ready")
        self.assertEqual(r["history_state"],"deadline")
        self.assertTrue(r["matches"])
        self.assertEqual([m["title"] for m in r["new_tracks"]],["Recently Added"])
        self.assertEqual(r["habits"],[])
        self.assertEqual(r["dormant"],[])


    def test_each_tab_can_return_seventy_two_verified_choices(self):
        from shadyflow.live import MAX_RECOMMENDATIONS
        tracks={t.path:t for t in self.tracks.values()}
        extra=[]
        for i in range(80):
            path=self.music/f"Expanded {i:02}.mp3"
            path.touch()
            t=Track(str(path),f"Choice {i:02}",f"Artist {i:02}",100,"8A","House")
            tracks[t.path]=t;extra.append(t.path)
        self.store.save(tracks)
        imp=Importer(self.store)
        paths=sorted(tracks)
        atomic_json(imp.snapshot,dict(paths=paths,signature=path_signature(paths),missing=0,unresolved=0))
        context=dict(state="ready",habits={p:dict(count=2,last_transition_at=self.now-5000) for p in extra},
                     new={p:dict(added_at=self.now-86400,source="serato_added") for p in extra},
                     dormant={p:dict(play_count=8,last_played_at=self.now-50*86400,days_since_played=50) for p in extra})
        with patch("shadyflow.live.category_context",return_value=context):
            r=response_for(self.store,"Reference","Fixture Artist",history_db=self.db,
                       reference_portable_id=self.tracks["Reference"].path,current_session_id=3)
            browse=response_for(self.store,status_only=True,browse_categories=True,history_db=self.db)
        for field in ("matches","habits","new_tracks","dormant"):
            self.assertEqual(len(r[field]),MAX_RECOMMENDATIONS)
        for field in ("new_tracks","dormant"):
            self.assertEqual(len(browse[field]),MAX_RECOMMENDATIONS)
