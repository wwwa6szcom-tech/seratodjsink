"""Deterministic, offline tests for content-based recommendation.

No neural checkpoint, external service, music files or graphical display required.
The bundled real model is verified separately by Flow/main.py --self-test --with-ai.
"""
from __future__ import annotations
import io
import json
from contextlib import nullcontext
from pathlib import Path
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import patch, Mock
import numpy as np
from shadyflow.core import (Track, Store, UNKNOWN, pack_embedding, unpack_embedding,
                            same_audio_model, audio_similarity, recommend)
from shadyflow.audio import analyze_ai, analyze, model_fingerprint, LocalGenreModel

def song(name,vec=None,model="ast-v1:test",**overrides):
    t=Track("/fake/"+name+".mp3",title=name,bpm=110,key="8A",genre="Hip-Hop",energy=.6)
    if vec is not None: t.audio_embedding,t.embedding_model=pack_embedding(vec),model
    for k,v in overrides.items():setattr(t,k,v)
    return t

class ContentRecommendationTests(TestCase):
    def test_quantization_validation(self):
        self.assertEqual(pack_embedding([0,0]),"")
        self.assertEqual(pack_embedding([1,float("nan")]),"")
        self.assertIsNone(unpack_embedding("bad!"))
        a=unpack_embedding(pack_embedding([3,-4,2]))
        b=unpack_embedding(pack_embedding([30,-40,20]))
        self.assertAlmostEqual(audio_similarity(a,b),1.)
        self.assertLessEqual(len(pack_embedding([1]*768)),1024)
        self.assertIsNone(audio_similarity(a,unpack_embedding(pack_embedding([1,0]))))

    @patch("shadyflow.core.os.path.isfile",return_value=True)
    def test_audio_changes_ranking_without_history(self,_):
        current=song("ref",[1,0,0])
        far=song("A-far",[0,1,0])
        close=song("Z-close",[1,.01,0])
        wrong_tempo=song("Wrong tempo",[1,0,0],bpm=143)
        matches=recommend(current,[far,close,wrong_tempo])
        self.assertEqual([m.track.title for m in matches],["Z-close","A-far"])
        self.assertGreater(matches[0].ai_similarity,.99)
        self.assertEqual(matches[1].ai_similarity,0.)
        self.assertIn("AI 音频相似度",matches[0].reason)
        self.assertNotIn("Wrong tempo",[m.track.title for m in matches])
        rules=recommend(current,[far,close],use_ai=False)
        self.assertEqual([m.track.title for m in rules],["A-far","Z-close"])
        self.assertIsNone(rules[0].ai_similarity)
        self.assertIn("规则推荐",rules[0].reason)
        self.assertEqual([m.track.title for m in recommend(current,[far,close],played=[close.path])],["A-far"])

    @patch("shadyflow.core.os.path.isfile",return_value=True)
    def test_unindexed_and_incompatible_model_fallback(self,_):
        ref=song("ref",[1,0,0])
        old=song("A-legacy")
        mismatch=song("B-other-model",[1,0,0],model="different")
        corrupt=song("C-corrupt",audio_embedding="broken",embedding_model=ref.embedding_model)
        for m in recommend(ref,[old,mismatch,corrupt]):
            self.assertEqual(m.score,100)
            self.assertIsNone(m.ai_similarity)
            self.assertIn("规则",m.reason)
        self.assertFalse(same_audio_model(corrupt,ref.embedding_model))

    @patch("shadyflow.core.os.path.isfile",return_value=True)
    def test_unknown_tags_can_use_ai_but_not_bypass_known_tempo(self,_):
        ref=song("ref",[1,0],bpm=0,key="",genre=UNKNOWN)
        candidate=song("novel",[1,.1],bpm=0,key="",genre=UNKNOWN)
        matches=recommend(ref,[candidate])
        self.assertEqual(len(matches),1)
        self.assertIn("BPM 未知",matches[0].reason)
        self.assertGreater(matches[0].ai_similarity,.9)

    def test_cache_compatible_with_old_reader_and_writer(self):
        p="/example.mp3"
        legacy={"schema":1,"tracks":[{"path":p,"title":"Legacy","genre":"Trap"}]}
        store=Store("/fake-cache")
        with patch.object(Path,"exists",return_value=True),patch.object(Path,"read_text",return_value=json.dumps(legacy)):
            old=store.load()[p]
        self.assertEqual(old.audio_embedding,"")
        track=song("New",[1,.2,0],path=p)
        class MemoryFile(io.StringIO):
            name="/fake-cache/temp"
            def __exit__(self,*args): return False
            def fileno(self): return 9
        mem=MemoryFile()
        with patch.object(Path,"mkdir"), patch.object(Path,"unlink"), \
             patch("shadyflow.core.os.fsync"),patch("shadyflow.core.os.replace"), \
             patch("shadyflow.core.tempfile.NamedTemporaryFile",return_value=mem):
            store.save({p:track})
        saved=mem.getvalue()
        payload=json.loads(saved)
        self.assertEqual(payload["schema"],1)
        self.assertNotIn("audio_embedding",payload["tracks"][0])
        self.assertEqual(payload["audio_ai"][p][1],track.audio_embedding)
        with patch.object(Path,"exists",return_value=True),patch.object(Path,"read_text",return_value=saved):
            loaded=store.load()[p]
        self.assertEqual(loaded,track)

    def test_model_identity_uses_actual_local_bytes(self):
        files={"config.json":b'config',"preprocessor_config.json":b'prep',"model.safetensors":b'weights1'}
        def fake_open(p,*args,**kwargs):return io.BytesIO(files[p.name])
        with patch.object(Path,"glob",return_value=[Path("/mock/model.safetensors")]), \
             patch.object(Path,"is_file",return_value=True),patch.object(Path,"open",fake_open):
            first=model_fingerprint("/mock")
            self.assertEqual(first,model_fingerprint("/other-folder"))
            files["model.safetensors"]=b'weights2'
            self.assertNotEqual(first,model_fingerprint("/mock"))

class AudioModelIntegrationTests(TestCase):
    def test_known_manual_genre_gets_embedding_and_cache_reuse(self):
        track=song("manual",genre="R&B",manual_genre=True,bpm_source="Manual",key_source="Manual")
        model=SimpleNamespace(identity="ast-v1:m",analyze_content=Mock(return_value=("Trap",.9,pack_embedding([1,2,3]))))
        updated=analyze_ai(track,model,duration=90.)
        self.assertEqual(updated.genre,"R&B")
        self.assertEqual(updated.bpm_source,"Manual")
        self.assertTrue(same_audio_model(updated,model.identity))
        model.analyze_content.assert_called_once()
        self.assertEqual(analyze_ai(updated,model,duration=90.),updated)
        model.analyze_content.assert_called_once()

    def test_new_tagged_track_uses_content_model(self):
        model=SimpleNamespace(identity="ast-v1:m",analyze_content=Mock(return_value=("Trap",.8,pack_embedding([1,2,3]))))
        st=SimpleNamespace(st_mtime_ns=111,st_size=222)
        with patch.object(Path,"stat",return_value=st), \
             patch("shadyflow.audio.metadata",return_value=({"genre":"R&B","bpm":"110","key":"8A"},120.)), \
             patch("shadyflow.audio.decode",return_value=np.ones(100)),patch("shadyflow.audio.features",return_value=(110,"8A",.6)):
            t=analyze("/tmp/virtual.mp3",model=model)
        self.assertEqual(t.genre,"R&B")
        self.assertTrue(same_audio_model(t,model.identity))
        self.assertEqual(t.error,"")
        model.analyze_content.assert_called_once()

    def test_model_failure_preserves_existing_tags_and_old_vector_identity(self):
        t=song("legacy",[1,0],genre="R&B",model="old")
        model=SimpleNamespace(identity="new",analyze_content=Mock(side_effect=RuntimeError("inference unavailable")))
        out=analyze_ai(t,model,duration=10.)
        self.assertEqual(out.genre,t.genre)
        self.assertEqual(out.audio_embedding,t.audio_embedding)
        self.assertEqual(out.embedding_model,"old")
        self.assertIn("inference unavailable",out.ai_error)
        self.assertEqual(out.error,"")

    def test_ast_forward_uses_learned_tokens_and_two_bounded_audio_excerpts(self):
        # A fake tensor/model verifies the integration path and API shape, not
        # the quality of a pretrained AST checkpoint.
        class Tensor:
            def __init__(self,a): self.a=np.asarray(a)
            def __getitem__(self,item): return Tensor(self.a[item])
            def mean(self,dim): return Tensor(self.a.mean(axis=dim))
            def detach(self): return self
            def cpu(self): return self
            def float(self): return self
            def numpy(self): return self.a.astype(np.float32)
            def tolist(self): return self.a.tolist()
        class FakeTorch:
            def inference_mode(self): return nullcontext()
            def sigmoid(self,t): return Tensor(1/(1+np.exp(-t.a)))
        class FakeAST:
            config=SimpleNamespace(id2label={0:"Hip-Hop",1:"Trap"})
            def __init__(self):self.calls=[]
            def __call__(self,**kwargs):
                self.calls.append(kwargs)
                self_test=kwargs.get("output_hidden_states") and kwargs.get("return_dict")
                if not self_test:raise AssertionError("AST hidden states were not requested")
                return SimpleNamespace(logits=Tensor([[2.,-2.]]),
                    hidden_states=[Tensor([[[2.,0,1.],[0,2.,1.],[9.,9.,9.]]])])
        m=LocalGenreModel.__new__(LocalGenreModel)
        m.model=FakeAST();m.torch=FakeTorch();m.extractor=Mock(return_value={"input_values":object()})
        with patch("shadyflow.audio.decode",return_value=np.ones(160000,dtype=np.float32)) as decoder:
            genre,prob,encoded=m.analyze_content("/fake.mp3",100.)
        self.assertEqual(genre,"Hip-Hop")
        self.assertGreater(prob,.8)
        self.assertEqual(len(m.model.calls),2)
        self.assertEqual(len(decoder.call_args_list),2)
        self.assertAlmostEqual(decoder.call_args_list[0].args[-1],25.)
        self.assertAlmostEqual(decoder.call_args_list[1].args[-1],55.)
        expected=unpack_embedding(pack_embedding([1.,1.,1.]))
        self.assertGreater(audio_similarity(expected,unpack_embedding(encoded)),.99)

class RecommendationWindowTests(TestCase):
    @patch("shadyflow.core.os.path.isfile",return_value=True)
    def test_existing_gui_entrypoint_exposes_ai_and_rule_modes(self,_):
        from shadyflow.gui import App
        ref=song("ref",[1,0,0])
        candidate=song("next",[1,0,0])
        app=App.__new__(App);app.lang="en"
        app.current=ref.path;app.tracks={ref.path:ref,candidate.path:candidate}
        app.reclist=Mock();app.reclist.get_children.return_value=[];app.reclist.insert.return_value="row"
        app.rec_detail=Mock();app.mode=Mock();app.mode.get.return_value="Smooth"
        app.tolerance=Mock();app.tolerance.get.return_value="8"
        app.double=Mock();app.double.get.return_value=True;app.played=set()
        app.hide_played=Mock();app.hide_played.get.return_value=True
        app.ai_rank=Mock();app.ai_rank.get.return_value=True
        app.draw_popup=Mock()
        app.refresh_rec()
        self.assertEqual(app.reclist.insert.call_args.kwargs["values"][1],"AI")
        self.assertIn("AI 音频相似度",app.recrows["row"].reason)
        app.ai_rank.get.return_value=False
        app.refresh_rec()
        self.assertEqual(app.reclist.insert.call_args.kwargs["values"][1],"Rules")

    def test_overlay_compact_expand_returns_without_focus_changes(self):
        from shadyflow.gui import App
        app=App.__new__(App);app.popup=Mock();app.popup_compact=True
        app.draw_popup=Mock()
        app.resize_popup()
        self.assertFalse(app.popup_compact)
        app.popup.geometry.assert_called_with("510x440")
        app.resize_popup()
        self.assertTrue(app.popup_compact)
        app.popup.geometry.assert_called_with("380x172")
        self.assertEqual(app.draw_popup.call_count,2)
