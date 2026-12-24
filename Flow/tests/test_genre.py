"""Metadata and mocked AudioSet style inference; no actual audio generated."""
import tempfile,json,unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock
from shadyflow.core import Track, Store, UNKNOWN, classify_many, pack_embedding
from shadyflow.genre import ast_label,ast_choice,style_payload,style_evidence,style_analysis_complete,STYLE_VERSION
from shadyflow.audio import analyze_ai
from shadyflow.live_rank import rank_live,verified_live_matches

def t(name,genre=UNKNOWN,**kw):
    return Track("/fixture/"+name+".mp3",title=name,bpm=112,key="8A",genre=genre,**kw)

class GenreTests(unittest.TestCase):
    def test_compound_scene_names_not_wrong_parent_style(self):
        self.assertEqual(classify_many("Baile Funk"),["Brazilian Funk"])
        self.assertEqual(classify_many("Afro House"),["Afro House"])
        self.assertIn("Commercial Hip-Hop",classify_many("Commercial Hip Hop"))
        self.assertIn("Latin Trap",classify_many("Latin Trap"))
        self.assertIn("Jersey Club",classify_many("Jersey Club"))
        self.assertIn("Reggaeton",classify_many("Reggaetón"))
    def test_no_artist_or_arbitrary_title_guess(self):
        self.assertEqual(style_payload(t("Trap Night",artist="Hip Hop Artist"))["genre"],UNKNOWN)
        self.assertEqual(style_payload(t("Song (Club Mix)"))["genre"],UNKNOWN)
        self.assertEqual(style_payload(t("Song (Baile Funk Edit)"))["genre"],"Brazilian Funk")
        self.assertEqual(style_payload(t("Song (Amapiano Edit)","Hip-Hop"))["genre_confidence"],"medium")
        self.assertEqual(style_payload(t("Song (Amapiano Edit)","Hip-Hop",manual_genre=True))["genre"],"Hip-Hop")
        self.assertEqual(style_payload(Track("/music/Baile Funk/a.mp3"))["genre_confidence"],"low")
    def test_exact_model_labels_and_abstention(self):
        self.assertEqual(ast_label("Hip hop music"),"Hip-Hop")
        self.assertEqual(ast_label("Trap"),UNKNOWN)
        self.assertEqual(ast_label("Music"),UNKNOWN)
        self.assertEqual(ast_label("Bass guitar"),UNKNOWN)
        self.assertEqual(ast_choice({"Hip-Hop":1.6,"Rock":.2},2),("Hip-Hop",.8))
        self.assertEqual(ast_choice({"Hip-Hop":1.6,"Rock":1.55},2)[0],UNKNOWN)
        self.assertEqual(ast_choice({"Hip-Hop":.6},2)[0],UNKNOWN)
    def test_model_evidence_preserves_manual_and_metadata_and_abstention(self):
        original=t("Song","R&B",genre_source="Serato")
        model=SimpleNamespace(identity="ast-local",analyze_content=Mock(return_value=("Hip-Hop",.88,pack_embedding([1,2]))))
        result=analyze_ai(original,model,60)
        self.assertEqual(result.genre,"R&B")
        self.assertEqual(result.style_model_genre,"Hip-Hop")
        self.assertTrue(style_analysis_complete(result,model.identity))
        analyze_ai(result,model,60);model.analyze_content.assert_called_once()
        unknown=t("Untitled")
        model2=SimpleNamespace(identity="ast-local",analyze_content=Mock(return_value=(UNKNOWN,.5,pack_embedding([1,2]))))
        out=analyze_ai(unknown,model2,60);self.assertEqual(out.genre,UNKNOWN)
        self.assertTrue(style_analysis_complete(out,model2.identity))
        analyze_ai(out,model2,60);model2.analyze_content.assert_called_once()
    def test_old_schema_and_new_style_cache(self):
        with tempfile.TemporaryDirectory() as d:
            store=Store(d)
            track=t("Song","Hip-Hop",genre_source="Serato",mtime=1,embedding_model="ast",audio_embedding=pack_embedding([1,2]),
                    style_analysis_version=STYLE_VERSION,style_model_genre="Hip-Hop",style_model_score=.8)
            store.save({track.path:track})
            raw=json.loads(store.file.read_text())
            self.assertNotIn("style_analysis_version",raw["tracks"][0])
            self.assertIn("audio_style",raw)
            payload=style_payload(store.load()[track.path])
            self.assertEqual(payload["audio_style_score"],.8)
            self.assertEqual(payload["audio_style_genre"],"Hip-Hop")
    def test_style_first_and_separate_exploration(self):
        ref=t("Ref","Brazilian Funk")
        same=t("Same","Brazilian Funk",artist="A")
        related=t("Related","Jersey Club",artist="B")
        clash=t("Clash","Rock",artist="C")
        unknown=t("Uncertain",artist="D")
        result=verified_live_matches(rank_live(ref,[clash,unknown,related,same]),lambda t:True)
        self.assertEqual([m.track.title for m in result][:2],["Same","Related"])
        self.assertNotIn("Clash",[m.track.title for m in result])
        x=verified_live_matches(rank_live(ref,[clash,same,related],mode="跨风格"),lambda t:True)
        self.assertIn("Clash",[m.track.title for m in x])
        self.assertTrue(all("跨风格探索" in m.reason for m in x))
if __name__=="__main__":unittest.main()
