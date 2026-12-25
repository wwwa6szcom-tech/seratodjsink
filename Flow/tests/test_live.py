import os
import sqlite3
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from shadyflow.core import Track, Store, pack_embedding
from shadyflow.live import response_for, history_counts, HISTORY_ROWS
from shadyflow.serato import resolve_path

class LiveBridgeTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup)
        self.root=Path(self.tmp.name)
        self.store=Store(self.root/'index')
    def track(self,file,title,artist,bpm=112,key="8A",embedding=None,energy=.5):
        p=self.root/file; p.write_bytes(b"placeholder"); info=p.stat()
        return Track(str(p),title,artist,bpm,key,"House",mtime=info.st_mtime_ns,size=info.st_size,
                     energy=energy,audio_embedding=pack_embedding(embedding) if embedding else "",
                     embedding_model="model-a" if embedding else "")
    def save(self,*tracks):
        self.store.save({t.path:t for t in tracks})
    def test_exact_and_audio(self):
        ref=self.track('a.mp3',' Night Signal ','Ethan Vale',embedding=[1,0])
        match=self.track('b.mp3','Low Lights','Mira Vex',embedding=[1,0])
        rules=self.track('c.mp3','Other','Alien')
        self.save(ref,match,rules)
        r=response_for(self.store,'night signal','ethan vale')
        self.assertEqual(r['state'],'ready')
        self.assertEqual(r['matches'][0]['title'],'Low Lights')
        self.assertEqual(r['matches'][0]['audio_similarity'],1.0)
        self.assertEqual(r['reference']['artist'],'Ethan Vale')
        self.assertEqual(r['audio_count'],2)
        self.assertNotIn('path',r['matches'][0])
        self.assertIsNone(r['matches'][0]['artwork_file']) # no folder authorization
    def test_switch_reference_prioritizes_unseen_candidates_via_worker_ids(self):
        from shadyflow.live import parse_args, run
        a=self.track("ref-a.mp3","Deck A","Artist A",embedding=[1,0])
        b=self.track("ref-b.mp3","Deck B","Artist B",embedding=[1,0])
        old=[self.track(f"old{i}.mp3",f"A old {i:03}",f"Old {i}",embedding=[1,0]) for i in range(80)]
        new=[self.track(f"new{i}.mp3",f"Z new {i:03}",f"New {i}",embedding=[1,0]) for i in range(80)]
        self.save(a,b,*old,*new)
        first=response_for(self.store,"Deck A","Artist A",use_history=False)
        self.assertEqual(len(first["matches"]),72)
        exposed={row["id"] for row in first["matches"]}
        args=parse_args(["--title=Deck B","--artist=Artist B","--no-history",
                         "--recent-recommendations="+",".join(sorted(exposed))])
        second=run(args,store=self.store)
        self.assertEqual(second["state"],"ready")
        self.assertLessEqual(len(exposed & {row["id"] for row in second["matches"][:12]}),1)
        self.assertEqual(len(second["matches"]),72)
        self.assertNotIn("Deck B",[row["title"] for row in second["matches"]])

    def test_reject_missing_artist_or_ambiguous(self):
        self.save(self.track('a.mp3','Song','Artist'), self.track('b.mp3','Song','Artist'))
        self.assertEqual(response_for(self.store,'Song','')['state'],'identity_unverified')
        self.assertEqual(response_for(self.store,'Song','Artist')['state'],'ambiguous')
        self.assertEqual(response_for(self.store,'Song','Not Artist')['state'],'not_indexed')
    def test_reject_updated_file(self):
        ref=self.track('a.mp3','Song','Artist')
        self.save(ref)
        Path(ref.path).write_bytes(b"changed")
        self.assertEqual(response_for(self.store,'Song','Artist')['state'],'stale_reference')
    def test_metadata_reference_and_bounded_checks(self):
        from dataclasses import replace
        ref=replace(self.track('a.mp3','Song','Artist'),mtime=0,size=0)
        candidate=replace(self.track('b.mp3','Match','Next'),mtime=0,size=0)
        missing=[Track(str(self.root/f"missing{i}.mp3"),f"Z{i}","Next",112,"8A","House") for i in range(300)]
        self.save(ref,candidate,*missing)
        from shadyflow.library_import import safe_stat
        with patch("shadyflow.live.safe_stat",wraps=safe_stat) as check:
            r=response_for(self.store,"Song","Artist",use_history=False)
            self.assertLessEqual(check.call_count,385)
        self.assertEqual(r["state"],"ready")
        self.assertEqual(r["matches"][0]["title"],"Match")
        self.assertIsNone(r["matches"][0]["audio_similarity"])
    def test_exact_portable_id_disambiguates(self):
        a=self.track('a.mp3','Song','Artist')
        b=self.track('b.mp3','Song','Artist')
        self.save(a,b)
        self.assertEqual(response_for(self.store,'Song','Artist')['state'],'ambiguous')
        r=response_for(self.store,'Song','Artist',reference_portable_id=a.path,use_history=False)
        self.assertEqual(r["state"],"no_candidates")
        self.assertEqual(r["reference"]["title"],"Song")
        self.assertEqual(response_for(self.store,'Other','Artist',reference_portable_id=a.path)["state"],"identity_unverified")
    def test_exact_portable_id_with_missing_artist(self):
        a=self.track('a.mp3','Untaged Cut','')
        b=self.track('b.mp3','Next','Artist')
        self.save(a,b)
        self.assertEqual(response_for(self.store,'Untaged Cut','',use_history=False)['state'],'identity_unverified')
        r=response_for(self.store,'Untaged Cut','',reference_portable_id=a.path,use_history=False)
        self.assertEqual(r['state'],'ready')

    def test_current_open_and_immediate_eject_not_historical_preference(self):
        ref=self.track('open.mp3','Loaded','Artist')
        db=self.root/'open_session.sqlite'
        with sqlite3.connect(db) as con:
            con.execute("CREATE TABLE history_entry(id INTEGER PRIMARY KEY,portable_id TEXT,played INTEGER,start_time INTEGER,end_time INTEGER)")
            con.executemany("INSERT INTO history_entry VALUES(?,?,?,?,?)",[(1,ref.path,1,100,-1),(2,ref.path,1,200,201),(3,ref.path,1,300,350)])
        self.assertEqual(history_counts(db,[ref.path]),{ref.path:1})

    def test_actual_bpm(self):
        self.save(self.track('a.mp3','Song','Artist',100), self.track('b.mp3','Match','Next',120))
        r=response_for(self.store,'Song','Artist',bpm=120)
        self.assertEqual(r['reference']['bpm'],120)
        self.assertEqual(r['matches'][0]['title'],'Match')
    def history(self, tracks, events):
        db=self.root/'master.sqlite'
        with sqlite3.connect(db) as con:
            con.execute("CREATE TABLE asset(id INTEGER PRIMARY KEY, portable_id TEXT)")
            con.executemany("INSERT INTO asset VALUES(?,?)",enumerate((t.path for t in tracks),1))
            con.execute("CREATE TABLE history_entry(id INTEGER PRIMARY KEY, asset_id INT, played INT)")
            con.executemany("INSERT INTO history_entry(asset_id,played) VALUES(?,?)",events)
        return db

    def test_history_only_nudges_musically_compatible_matches(self):
        ref=self.track('a.mp3','Song','Artist',embedding=[1,0])
        strong=self.track('b.mp3','Never Played','New Artist',embedding=[1,0])
        near=self.track('c.mp3','Frequent','Other Artist',bpm=113,embedding=[1,0])
        weak=self.track('d.mp3','Poor Match','Other Artist',bpm=120,key="3B",embedding=[0,1])
        outside=self.track('e.mp3','Wrong Tempo','Other Artist',bpm=130,embedding=[1,0])
        self.save(ref,strong,near,weak,outside)
        db=self.history([ref,strong,near,weak,outside],[(3,1),(4,1),(5,1)]*12+[(2,0)])
        before=db.read_bytes()
        plain=response_for(self.store,'Song','Artist',use_history=False,history_db=db)
        aided=response_for(self.store,'Song','Artist',history_db=db)
        p={m['title']:m for m in plain['matches']}
        a={m['title']:m for m in aided['matches']}
        self.assertEqual(aided['matches'][0]['title'],'Never Played')
        self.assertEqual(a['Never Played']['score'],p['Never Played']['score'])
        for title in ("Poor Match","Wrong Tempo"):
            self.assertTrue(p[title]["reason"].startswith("拓展推荐"))
            self.assertLessEqual(a[title]["score"],39)
            self.assertEqual(a[title]["score"],p[title]["score"])
            self.assertNotIn("历史播放偏好",a[title]["reason"])
        self.assertGreater(a['Frequent']['score'],p['Frequent']['score'])
        self.assertLessEqual(a['Frequent']['score']-p['Frequent']['score'],3)
        self.assertIn("历史播放偏好",a['Frequent']['reason'])
        self.assertNotIn("历史播放偏好",a['Never Played']['reason'])
        self.assertEqual(before,db.read_bytes())

    def test_history_never_supplies_playing_reference(self):
        ref=self.track('a.mp3','Played Song','Artist')
        self.save(ref)
        db=self.history([ref],[(1,1)])
        with patch("shadyflow.live.history_counts",side_effect=AssertionError("must not consult history")):
            self.assertEqual(response_for(self.store,history_db=db)['state'],'identity_unverified')
            self.assertEqual(response_for(self.store,'Missing','Artist',history_db=db)['state'],'not_indexed')
            self.assertEqual(response_for(self.store,status_only=True,history_db=db)['state'],'ready')

    def test_history_query_bounded_and_explicit_played_flag_required(self):
        a=self.track('a.mp3','Old','A')
        b=self.track('b.mp3','Recent','B')
        c=self.track('c.mp3','Never','C')
        db=self.history([a,b,c],[(1,1)]+[(2,1)]*HISTORY_ROWS+[(3,0)])
        with patch("shadyflow.live.resolve_path",wraps=resolve_path) as resolver:
            self.assertEqual(history_counts(db,[a.path,b.path,c.path]),{b.path:3})
            self.assertEqual(resolver.call_count,1)
        with sqlite3.connect(db) as con:
            con.execute("DROP TABLE history_entry")
            con.execute("CREATE TABLE history_entry(id INTEGER PRIMARY KEY, asset_id INT)")
            con.execute("INSERT INTO history_entry(asset_id) VALUES(1)")
        self.assertEqual(history_counts(db,[a.path]),{})
        self.assertEqual(history_counts(self.root/'absent.sqlite',[a.path]),{})

    def test_history_reads_direct_path_but_not_names(self):
        ref=self.track('a.mp3','Song','Artist')
        db=self.root/'direct.sqlite'
        with sqlite3.connect(db) as con:
            con.execute("CREATE TABLE history_entry(id INTEGER PRIMARY KEY,path TEXT,title TEXT,artist TEXT,is_played INT)")
            con.executemany("INSERT INTO history_entry(path,title,artist,is_played) VALUES(?,?,?,?)",
                            [(ref.path,'Song','Artist',1),('', 'Song','Artist',1), (ref.path,'Song','Artist',0)])
        self.assertEqual(history_counts(db,[ref.path]),{ref.path:1})

    def test_ellipsized_ocr_requires_explicit_opt_in_and_unique_prefix(self):
        ref=self.track('ref.mp3','Coup du marteau','Tam Sir/Team Paiya/Ste Milano/Renard')
        alt=self.track('alt.mp3','Another Song','Tam Sir/Team Paiya/Ste Milano/Band')
        nxt=self.track('next.mp3','Next','Other')
        self.save(ref,alt,nxt)
        for marker in ("…","..."):
            args=(self.store,'Coup du marteau','Tam Sir/Team Paiya'+marker)
            self.assertEqual(response_for(*args,use_history=False)['state'],'not_indexed')
            r=response_for(*args,use_history=False,allow_ellipsized_ocr=True)
            self.assertEqual(r['state'],'ready')
            self.assertEqual(r['reference']['artist'],ref.artist)
        self.assertEqual(response_for(self.store,'Coup du marteau','Tam Sir/Team Paiya',
                         allow_ellipsized_ocr=True)['state'],'not_indexed')
        self.assertEqual(response_for(self.store,'Coup du marteau','Tam…',
                         allow_ellipsized_ocr=True)['state'],'identity_unverified')
        self.assertEqual(response_for(self.store,'Coup du…','Tam Sir/Team Paiya…',
                         allow_ellipsized_ocr=True)['state'],'identity_unverified')
        duplicate=self.track('dup.mp3','Coup du marteau','Tam Sir/Team Paiya/Ste Milano/Other')
        self.save(ref,alt,duplicate,nxt)
        # Even a temporarily offline duplicate prevents choosing the wrong cut.
        Path(duplicate.path).unlink()
        self.assertEqual(response_for(self.store,'Coup du marteau','Tam Sir/Team Paiya…',
                         allow_ellipsized_ocr=True)['state'],'ambiguous')

    def test_title_ellipsis_only_when_exact_artist(self):
        ref=self.track('ref.mp3','Long Enough Title - Remix','Exact Artist')
        alt=self.track('alt.mp3','Long Enough Title - Original','Different Artist')
        self.save(ref,alt)
        r=response_for(self.store,'Long Enough Title…','Exact Artist',use_history=False,allow_ellipsized_ocr=True)
        self.assertEqual(r['state'],'ready')
        self.assertEqual(r['reference']['title'],ref.title)
        self.assertEqual(response_for(self.store,'Long Enough Title…','Artist',
                         allow_ellipsized_ocr=True)['state'],'not_indexed')

    def test_status_no_guess(self):
        self.assertEqual(response_for(self.store,status_only=True)['state'],'empty')
        self.assertEqual(response_for(self.store,'Song','Artist')['matches'],[])

if __name__=='__main__': unittest.main()
