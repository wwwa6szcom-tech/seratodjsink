"""Real-performer-inspired synthetic metadata only. No track data or audio."""
from pathlib import Path
import sqlite3
import tempfile
from unittest import TestCase
from unittest.mock import patch

from shadyflow.core import Track,Store,UNKNOWN,classify_many
from shadyflow.genre import edition_evidence,style_payload
from shadyflow.live_rank import rank_live,verified_live_matches,make_context
from shadyflow.played_history import read_played_session
from shadyflow.live import response_for
from shadyflow.live_server import SnapshotProvider,handle_request
from shadyflow.history_categories import category_context,DAY
from shadyflow.library_import import Importer,atomic_json,path_signature

NOW=1798102266

def song(title,genre="House",bpm=128,key="8A",artist="Fixture",file=None,**kwargs):
    return Track("/fixture/"+(file or title)+".mp3",title,artist,bpm,key,genre,**kwargs)

def recommendations(ref, tracks, **kwargs):
    ranked=rank_live(ref,tracks,expanded=True,**kwargs)
    return verified_live_matches(ranked,lambda t:True,limit=72,expanded=True)

class SetRankingTests(TestCase):
    def test_scene_and_edition_labels_not_title_or_artist_guess(self):
        for label,expected in (("Afro Trap","Afro Trap"),("Moombahton","Moombahton"),("K-pop","K-pop")):
            self.assertEqual(classify_many(label),[expected])
        remixed=song("Synthetic (Afro House Remix) 120","R&B")
        self.assertEqual(style_payload(remixed)["genre"],"Afro House")
        self.assertEqual(style_payload(remixed)["genre_confidence"],"medium")
        self.assertEqual(style_payload(song("Synthetic (Remix) [Baile Funk]",UNKNOWN))["genre"],"Brazilian Funk")
        self.assertEqual(style_payload(song("Synthetic #JerseyClub (Slowed)",UNKNOWN))["genre"],"Jersey Club")
        self.assertEqual(style_payload(song("Synthetic (AcapOut)",UNKNOWN))["edition_kind"],"Acapella")
        self.assertEqual(style_payload(song("Afro Trap Night",UNKNOWN,artist="K-pop DJ"))["genre"],UNKNOWN)
        remixed.manual_genre=True
        self.assertEqual(style_payload(remixed)["genre"],"R&B")

    def test_transition_version_has_direction_not_title_number_guess(self):
        target=song("Synthetic (130-96 Transition Edit)",genre="Dancehall",bpm=96,key="8A")
        ref=song("Reference","House",bpm=130)
        direct=song("Direct candidate","House",bpm=130)
        result=recommendations(ref,[target,direct])
        self.assertEqual(result[0].track.path,direct.path)
        bridge=next(m for m in result if m.track.path==target.path)
        self.assertIn("130→96 BPM",bridge.reason)
        self.assertIn("需试听",bridge.reason)
        self.assertLessEqual(bridge.score,68)
        self.assertIsNone(edition_evidence("Just Numbers 130-96").entry_bpm)
        reversed_target=song("Synthetic (96-130 Transition Edit)",genre="House",bpm=130)
        result=recommendations(ref,[reversed_target])
        self.assertFalse(result,"exit BPM cannot stand in for the actual stated entry")

    def test_recent_style_bridge_with_no_random_unrelated_track(self):
        ref=song("Reference","K-pop",bpm=128)
        recent=[song(f"Previous {i}","Afro House",124+i) for i in range(3)]
        current_match=song("Direct","K-pop",128)
        prior_scene=song("Bridge","Afro House",128,key="2B")
        unrelated=song("Unrelated","Metal",128)
        result=recommendations(ref,[prior_scene,unrelated,current_match],recent=recent)
        self.assertEqual(result[0].track.title,"Direct")
        bridge=next(m for m in result if m.track.title=="Bridge")
        self.assertIn("最近 3 首已记录播放风格支持",bridge.reason)
        self.assertIn("桥接",bridge.reason)
        self.assertNotIn("Unrelated",[m.track.title for m in result])
        # No verified recent context: ordinary ranking stays conservative.
        self.assertNotIn("Bridge",[m.track.title for m in recommendations(ref,[prior_scene,current_match])])

    def test_unknown_current_style_uses_known_recent_context_without_inventing_genre(self):
        ref=song("Unknown reference",UNKNOWN,bpm=125)
        recent=[song(f"Known previous {i}","Jersey Club",125) for i in range(3)]
        better=song("Known style","Jersey Club",125)
        unrelated=song("Unrelated","Metal",125)
        result=recommendations(ref,[unrelated,better],recent=recent)
        self.assertEqual(result[0].track.title,better.title)
        self.assertIn("风格待确认",result[0].reason)
        self.assertIn("最近 3 首",result[0].reason)

    def test_only_verified_crate_scene_is_a_hint_not_membership(self):
        ref=song("Reference","Hip-Hop",bpm=125)
        candidate=song("Different Scene","Afro House",125)
        self.assertFalse(recommendations(ref,[candidate],crate="Private Party"))
        result=recommendations(ref,[candidate],crate="AFRO HOUSE")
        self.assertTrue(result)
        self.assertIn("不代表歌单成员",result[0].reason)
        self.assertIn("需试听",result[0].reason)

    def test_directional_habits_cannot_overpower_good_fit_with_recent_context(self):
        ref=song("Reference","House",bpm=128)
        recent=[song(f"Previous {i}","House",124+i) for i in range(3)]
        direct=song("Direct","House",bpm=128,key="8A")
        weak=song("Habit","House",bpm=134,key="2B")
        result=recommendations(ref,[weak,direct],recent=recent,transition_counts={weak.path:99})
        self.assertEqual(result[0].track.path,direct.path)

    def test_deduplicate_current_and_played_versions_without_blocking_different_artist(self):
        ref=song("Reference")
        prior=song("Track (Remix) 128",artist="A / B",file="p")
        same=song("Track (Edit)",artist="B",file="s")
        different=song("Track",artist="C",file="d")
        result=recommendations(ref,[same,different],avoid_recordings=[prior])
        self.assertEqual([m.track.path for m in result],[different.path])

class LiveContextIntegrationTests(TestCase):
    def setUp(self):
        d=tempfile.TemporaryDirectory();self.addCleanup(d.cleanup)
        self.folder=Path(d.name).resolve();self.music=self.folder/"music";self.music.mkdir()
        self.store=Store(self.folder/"index");self.db=self.folder/"master.sqlite"
        self.con=sqlite3.connect(self.db);self.addCleanup(self.con.close)
        self.con.executescript("""
            CREATE TABLE asset(id INTEGER PRIMARY KEY,portable_id TEXT,type TEXT,
                is_missing INTEGER,time_added INTEGER,dj_play_count INTEGER);
            CREATE TABLE history_session(id INTEGER PRIMARY KEY,start_time INTEGER,end_time INTEGER);
            CREATE TABLE history_entry(id INTEGER PRIMARY KEY,asset_id INTEGER,portable_id TEXT,session_id INTEGER,
                start_time INTEGER,end_time INTEGER,played INTEGER,deck INTEGER,name TEXT,bpm REAL);
            CREATE INDEX by_session ON history_entry(session_id);
            INSERT INTO history_session VALUES(1,1798101266,-1);
            """)
        self.tracks={};self.ids={}
    def add(self,name,style,bpm=128,exists=True):
        path=self.music/(name+".mp3")
        if exists:path.touch()
        t=Track(str(path),name,"Fixture",bpm,"8A",style)
        self.tracks[t.path]=t
        self.ids[t.path]=len(self.ids)+1
        self.con.execute("INSERT INTO asset VALUES(?,?,'audio',0,?,10)",(self.ids[t.path],t.path,NOW-DAY))
        return t
    def event(self,t,start,duration=60,deck=1,played=1,raw=None,sid=1):
        self.con.execute("INSERT INTO history_entry(asset_id,portable_id,session_id,start_time,end_time,played,deck,name,bpm) VALUES(?,?,?,?,?,?,?,?,?)",
            (self.ids[t.path],raw or t.path,sid,start,start+duration if duration>=0 else -1,played,deck,t.title,t.bpm))
    def save(self):
        self.con.commit();self.store.save(self.tracks)
        imp=Importer(self.store);imp.authorize([str(self.music)])
        paths=sorted(self.tracks)
        atomic_json(imp.snapshot,dict(paths=paths,signature=path_signature(paths),missing=0,unresolved=0))
    def test_fast_live_worker_style_context_only_verified_plays_and_not_open_or_offline(self):
        ref=self.add("Synthetic Reference","K-pop",120)
        a=self.add("Synthetic Played A","Afro House");b=self.add("Synthetic Played B","Afro House")
        alt=self.add("Synthetic Played B (Remix)","Afro House")
        preview=self.add("Synthetic Candidate","Metal");open_row=self.add("Synthetic Open","Metal")
        short=self.add("Synthetic Short","Rock")
        conflict=self.add("Synthetic Conflict","Metal")
        bridge=self.add("Synthetic Bridge","Afro House");gone=self.add("Synthetic Gone","K-pop",exists=False)
        normal=self.add("Synthetic Direct","K-pop")
        self.event(a,NOW-500,deck=1);self.event(b,NOW-400,deck=2)
        self.event(b,NOW-399,deck=1) # duplicated cross-deck load
        self.event(preview,NOW-350,played=0);self.event(open_row,NOW-200,duration=-1)
        self.event(short,NOW-170,duration=2)
        self.event(conflict,NOW-100,raw=preview.path)
        self.save()
        before=self.db.read_bytes()
        with patch("shadyflow.played_history.time.time",return_value=NOW),patch("shadyflow.history_categories.time.time",return_value=NOW):
            r=response_for(self.store,ref.title,ref.artist,bpm=128.3,use_history=False,
                current_session_id=1,history_db=self.db)
            self.assertEqual(r["reference"]["bpm"],128.3)
            self.assertEqual(r["set_context_count"],2)
            titles=[m["title"] for m in r["matches"]]
            self.assertIn(normal.title,titles);self.assertIn(bridge.title,titles)
            self.assertNotIn(gone.title,titles);self.assertNotIn(alt.title,titles)
            row=next(m for m in r["matches"] if m["title"]==bridge.title)
            self.assertIn("最近 2 首",row["reason"])
            full=response_for(self.store,ref.title,ref.artist,bpm=128.3,
                current_session_id=1,history_db=self.db)
            self.assertEqual(full["set_context_count"],2)
            self.assertIn(bridge.title,[m["title"] for m in full["matches"]])
            self.assertEqual(self.db.read_bytes(),before)

    def test_worker_arguments_and_recent_style_in_actual_resident_request(self):
        import json
        ref=self.add("Synthetic Reference","House",120)
        a=self.add("Synthetic Prior A","Afro House");b=self.add("Synthetic Prior B","Afro House")
        match=self.add("Synthetic Next","Afro House")
        self.event(a,NOW-500,deck=1);self.event(b,NOW-400,deck=2)
        self.save()
        provider=SnapshotProvider(self.store)
        with patch("shadyflow.live.default_db",return_value=self.db),patch("shadyflow.played_history.time.time",return_value=NOW):
            r=handle_request(provider,json.dumps({"id":1,"args":["--title="+ref.title,"--artist="+ref.artist,
                "--bpm=128.3","--current-session-id=1","--no-history","--crate=AFRO HOUSE"]}))["result"]
        self.assertEqual(r["state"],"ready")
        self.assertEqual(r["reference"]["bpm"],128.3)
        self.assertEqual(r["set_context_count"],2)
        self.assertEqual(r["crate_style_hint"],"Afro House")
        self.assertIn("歌单风格一致",r["matches"][0]["reason"])

    def test_history_dedups_same_second_and_overlap_preserves_deliberate_repeat(self):
        a=self.add("Synthetic A","House");b=self.add("Synthetic B","House")
        day=NOW-60*DAY
        self.con.execute("INSERT INTO history_session VALUES(2,?,?)",(day,day+500))
        self.event(a,day+30,sid=2,deck=1)
        self.event(a,day+30,sid=2,deck=1)
        self.event(a,day+31,sid=2,deck=2)
        self.event(b,day+70,sid=2,deck=1)
        self.event(a,day+200,sid=2,deck=2)
        self.save()
        r=category_context(self.db,b.path,self.tracks,[self.music],now=NOW)
        self.assertEqual(r["dormant"][a.path]["qualified_history_count"],2)
        self.assertEqual(r["habits"][a.path]["count"],1)

    def test_resident_warm_metadata_does_not_decode_or_stat_music(self):
        ref=self.add("Synthetic Ref","House");self.add("Synthetic Next","House")
        self.save()
        provider=SnapshotProvider(self.store);provider.load()
        with patch("shadyflow.live.safe_stat",side_effect=AssertionError("no audio stat in prewarm")):
            provider.prepare_metadata()
        self.assertEqual(provider._metadata_warm_count,2)
        self.assertIsNone(provider._metadata_warm_iterator)
