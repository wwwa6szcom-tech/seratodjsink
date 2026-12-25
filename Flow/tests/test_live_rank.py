"""Music-first native ranking regression fixtures; no music data generated."""
from __future__ import annotations
from dataclasses import replace
from unittest import TestCase
from shadyflow.core import Track, UNKNOWN, pack_embedding
from shadyflow.live_rank import rank_live, verified_live_matches, MAX_VERIFY_FILES

def song(title, artist="Other", bpm=112., key="8A", genre="Hip-Hop", energy=.6,
         embedding=(1.,0.,0.), model="ast-test", filename=None, **overrides):
    t=Track("/fixture/"+(filename or title)+".mp3",title=title,artist=artist,
            bpm=bpm,key=key,genre=genre,energy=energy,mtime=1,size=12,
            audio_embedding=pack_embedding(embedding) if embedding else "",
            embedding_model=model if embedding else "")
    for name,value in overrides.items():setattr(t,name,value)
    return t

def recommendations(ref,candidates,**kw):
    return verified_live_matches(rank_live(ref,candidates,**kw),lambda t:True)

class LiveRankingTests(TestCase):
    def test_recent_recommendations_yield_to_new_similarly_compatible_recordings(self):
        reference=song("Reference","DJ")
        recent=song("A familiar","Old artist")
        alternate=song("A familiar (Club Edit)","Old artist",filename="alternate")
        novel=song("Z novel","New artist",bpm=113)
        ranked=rank_live(reference,[recent,alternate,novel],expanded=True)
        result=verified_live_matches(ranked,lambda t:True,limit=3,expanded=True,recent_recommendations=[recent])
        self.assertEqual(result[0].track.title,novel.title)
        self.assertEqual(len(result),2)
        self.assertIn("近期已推荐",result[1].reason)
        self.assertEqual(result[1].score, next(m.score for m,_ in ranked if m.track.path==result[1].track.path))
        only=verified_live_matches(rank_live(reference,[recent]),lambda t:True,recent_recommendations=[recent])
        self.assertEqual(only[0].track.title,recent.title)

    def test_compatible_groove_wins_over_key_bpm_only(self):
        ref=song("Ref","Original",bpm=112)
        # Harmonic same-key exact tempo, but different groove.
        clash=song("Exact BPM rock",bpm=112,genre="Rock",embedding=(0,.8,.6))
        good=song("Adjacent groove",bpm=113,key="9A",genre="R&B",embedding=(1,.06,0))
        no_ai=song("Rules only",bpm=112,embedding=None)
        result=recommendations(ref,[clash,good,no_ai])
        self.assertEqual(result[0].track.title,"Adjacent groove")
        self.assertTrue(all(m.ai_similarity is None for m in result if m.track.title=="Rules only"))
        self.assertTrue(all("未比对音频" in m.reason for m in result if m.track.title=="Rules only"))

    def test_directional_history_breaks_unknown_style_tie_but_not_known_clash(self):
        ref=song("Reference","DJ",genre=UNKNOWN,bpm=80,embedding=None,energy=None)
        first=song("AAA alphabetical","A",genre=UNKNOWN,bpm=80,embedding=None,energy=None)
        familiar=song("ZZZ proven transition","Z",genre=UNKNOWN,bpm=80,embedding=None,energy=None)
        result=recommendations(ref,[first,familiar],transition_counts={familiar.path:21})
        self.assertEqual(result[0].track.title,familiar.title)
        self.assertIn("实际相邻接歌 21 次",result[0].reason)
        self.assertIn("风格待确认",result[0].reason)
        hiphop=song("Reference","DJ",genre="Hip-Hop",bpm=80,embedding=None)
        clash=song("Rock","B",genre="Rock",bpm=80,embedding=None)
        self.assertFalse(recommendations(hiphop,[clash],transition_counts={clash.path:50}))

    def test_wrong_key_high_embedding_cannot_beat_compatible(self):
        ref=song("Ref", "Song A")
        bad=song("Same tempo clash",key="2A",embedding=(1,0,0))
        good=song("Adjacent Key",bpm=113,key="9A",embedding=(.94,.25,.1))
        matches=recommendations(ref,[bad,good])
        self.assertEqual(matches[0].track.title,"Adjacent Key")
        bad_match=next(m for m in matches if m.track.title==bad.title)
        self.assertLessEqual(bad_match.score,58)
        self.assertIn("非标准和声衔接",bad_match.reason)

    def test_direct_beat_preferred_and_percent_gate(self):
        ref=song("Ref","A",bpm=70)
        direct=song("Direct",bpm=70.5)
        half=song("Double tagged",bpm=140)
        implausible=song("8bpm is too fast at low tempo",bpm=78)
        cross=song("Unrelated double","R",bpm=140,genre="Rock",embedding=None)
        matches=recommendations(ref,[half,implausible,direct,cross])
        self.assertEqual(matches[0].track.title,"Direct")
        self.assertEqual(matches[0].speed,"原速")
        doubled=next(m for m in matches if m.track.title=="Double tagged")
        self.assertEqual(doubled.speed,"半拍")
        self.assertIn("确认半/双拍律动",doubled.reason)
        self.assertNotIn(implausible.title,[m.track.title for m in matches])
        self.assertGreater(matches[0].score,doubled.score)
        self.assertNotIn(cross.title,[m.track.title for m in matches[:2]])
    
    def test_primary_genre_takes_precedence_over_single_alt_tag(self):
        ref=song("Ref","A",genre="Afrobeats")
        compatible=song("Related style",genre="Amapiano",embedding=(1,.02,0))
        collision=song("Unrelated with loose tag",genre="Rock",genre_tags=["Afrobeats"],embedding=(1,.02,0))
        self.assertEqual(recommendations(ref,[collision,compatible])[0].track.title,compatible.title)

    def test_energy_mode_changes_target_not_merely_bpm(self):
        ref=song("Ref","A",energy=.45)
        lighter=song("Lighter",energy=.31)
        higher=song("Higher",energy=.59)
        steady=song("Steady",energy=.45)
        self.assertEqual(recommendations(ref,[higher,lighter,steady],mode="升能")[0].track.title,"Higher")
        self.assertEqual(recommendations(ref,[higher,lighter,steady],mode="降能")[0].track.title,"Lighter")
        self.assertEqual(recommendations(ref,[higher,lighter,steady],mode="平稳")[0].track.title,"Steady")

    def test_metadata_only_never_pretends_to_have_audio_similarity(self):
        ref=song("Ref","A")
        stale=song("Unverified vector",mtime=0,size=0)
        model=song("Other model",model="different")
        unknown=song("Missing timing",bpm=0,key="",genre=UNKNOWN,energy=-1)
        matched=song("Complete")
        result=recommendations(ref,[stale,model,unknown,matched])
        self.assertEqual(result[0].track.title,"Complete")
        for m in result:
            if m.track.title in ("Unverified vector","Other model"):
                self.assertIsNone(m.ai_similarity)
                self.assertIn("规则推荐",m.reason)
            if m.track.title=="Missing timing":self.assertLessEqual(m.score,43)
        self.assertNotIn("Missing timing",[m.track.title for m in result[:2]])

    def test_skip_current_versions_and_dedup_candidates(self):
        ref=song("Night Drive (Extended Mix)","DJ A / Singer")
        copies=[song("Night Drive - Clean","DJ A",filename="refcopy1"),
                song("Night Drive (Radio Edit)","Singer",filename="refcopy2")]
        a=song("New Cut (Clean)","First DJ",filename="a")
        b=song("New Cut (Dirty)","First DJ",filename="b")
        c=song("New Cut","Different DJ",filename="c")
        result=recommendations(ref,copies+[a,b,c])
        names=[m.track.title for m in result]
        self.assertNotIn(copies[0].title,names)
        self.assertNotIn(copies[1].title,names)
        self.assertEqual(len(result),2)
        self.assertEqual(sum(m.track.artist=="First DJ" for m in result),1)

    def test_more_candidates_and_missing_best_copy(self):
        ref=song("Ref","A")
        a=song("Alternate (Clean)","DJ",filename="a")
        b=song("Alternate (Dirty)","DJ",filename="b")
        many=[song(f"Missing {i:03}","DJ") for i in range(150)]
        available=song("Zed",filename="available")
        present={b.path,available.path}
        seen=[]
        def verify(track):
            seen.append(track.path)
            return track.path in present
        result=verified_live_matches(rank_live(ref,[a,b,*many,available]),verify)
        self.assertIn(b.path,[m.track.path for m in result])
        self.assertIn(available.path,[m.track.path for m in result])
        self.assertLessEqual(len(seen),MAX_VERIFY_FILES)

    def test_different_artists_near_tie_not_low_quality_forced(self):
        ref=song("Ref","A")
        copies=[song(f"A Track {i}","Same DJ") for i in range(4)]
        novelty=song("B New","Different DJ",bpm=112.3)
        bad=song("Bad Stretch","Another",bpm=119,genre="Rock",key="3A")
        result=recommendations(ref,[*copies,novelty,bad])
        titles=[m.track.title for m in result]
        self.assertLess(titles.index("B New"),3)
        self.assertNotEqual(titles[0],"Bad Stretch")

    def test_all_missing_budget(self):
        ranked=rank_live(song("Ref","A"),[song(f"Candidate {i}","DJ") for i in range(800)])
        calls=[]
        result=verified_live_matches(ranked,lambda t:calls.append(t.path) or False)
        self.assertEqual(result,[])
        self.assertEqual(len(calls),MAX_VERIFY_FILES)


    def test_clustered_offline_top_scores_do_not_starve_candidates(self):
        ref=song("Ref","A")
        inaccessible=[song(f"Top {i:04}",f"Top DJ{i}") for i in range(1000)]
        available=[song(f"Near {i:03}",f"Near DJ{i}",bpm=113) for i in range(30)]
        paths={t.path for t in available}
        calls=[]
        result=verified_live_matches(rank_live(ref,[*inaccessible,*available]),lambda t:calls.append(t.path) or t.path in paths)
        self.assertEqual(len(result),24)
        self.assertTrue(all(m.track.path in paths for m in result))
        self.assertLessEqual(len(calls),MAX_VERIFY_FILES)

    def test_explicit_edit_style_only_when_genre_missing(self):
        ref=song("Ref","A",genre="Amapiano")
        explicit=song("Known Label (Amapiano Edit)",genre=UNKNOWN,embedding=None)
        incidental=song("Amapiano Night",genre=UNKNOWN,embedding=None)
        result=recommendations(ref,[incidental,explicit])
        self.assertEqual(result[0].track.title,explicit.title)
        self.assertIn("显式 Edit 标签",result[0].reason)
        other=next(m for m in result if m.track.title==incidental.title)
        self.assertIn("风格待确认",other.reason)


    def test_expanded_keeps_best_first_and_marks_broader_transitions(self):
        ref=song("Reference","Ref",bpm=100)
        strict=song("Exact",bpm=100,key="8A")
        broad=song("Tempo transition",bpm=114,key="8A")
        distant=song("Genre bridge",bpm=101,key="8A",genre="Rock")
        extreme=song("Too distant",bpm=155,key="3A",genre="Rock",embedding=None)
        ranked=rank_live(ref,[broad,distant,strict,extreme],expanded=True)
        result=verified_live_matches(ranked,lambda t:True,limit=72,expanded=True)
        names=[m.track.title for m in result]
        self.assertEqual(names[0],"Exact")
        for title in ("Tempo transition",):
            m=next(m for m in result if m.track.title==title)
            self.assertTrue(m.reason.startswith("拓展推荐"))
            self.assertLessEqual(m.score,39)
        self.assertNotIn("Too distant",names)
        self.assertNotIn("Genre bridge",names)
        explicit=rank_live(ref,[distant],expanded=True,mode="跨风格")
        self.assertTrue(explicit)

    def test_expanded_does_not_discard_secondary_choices_after_eight_good(self):
        ref=song("Reference","Ref",bpm=100)
        strict=[song(f"Strong {i}",artist=f"Artist {i}",bpm=100) for i in range(12)]
        broad=[song(f"Broader {i}",artist=f"Other {i}",bpm=114) for i in range(75)]
        result=verified_live_matches(rank_live(ref,strict+broad,expanded=True),lambda t:True,limit=72,expanded=True)
        self.assertEqual(len(result),72)
        self.assertTrue(all(not m.reason.startswith("拓展推荐") for m in result[:12]))
        self.assertTrue(all(m.reason.startswith("拓展推荐") for m in result[12:]))


    def test_genre_disagreement_not_overridden_by_bpm_and_similar_embedding(self):
        ref=song("Reference", "DJ", genre="House", bpm=100)
        wrong=song("Breakbeat", genre="Drum & Bass", bpm=100, genre_tags=["House"])
        correct=song("Similar house", genre="Afro House", bpm=101)
        result=verified_live_matches(rank_live(ref,[wrong,correct],expanded=True),lambda t:True,limit=72,expanded=True)
        self.assertEqual([m.track.title for m in result],["Similar house"])
