import os
import tempfile
import unittest
from pathlib import Path
from shadyflow.core import Track, Store, pack_embedding
from shadyflow.live import response_for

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
    def test_actual_bpm(self):
        self.save(self.track('a.mp3','Song','Artist',100), self.track('b.mp3','Match','Next',120))
        r=response_for(self.store,'Song','Artist',bpm=120)
        self.assertEqual(r['reference']['bpm'],120)
        self.assertEqual(r['matches'][0]['title'],'Match')
    def test_status_no_guess(self):
        self.assertEqual(response_for(self.store,status_only=True)['state'],'empty')
        self.assertEqual(response_for(self.store,'Song','Artist')['matches'],[])

if __name__=='__main__': unittest.main()
