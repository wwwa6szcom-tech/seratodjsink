import json, os, subprocess, sys, tempfile, unittest
from pathlib import Path
from unittest.mock import patch
from shadyflow.core import Track, Store
from shadyflow.library_import import Importer, atomic_json
from shadyflow.live import response_for
from shadyflow.live_server import SnapshotProvider, handle_request

class ResidentWorkerTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup)
        self.root=Path(self.tmp.name).resolve()
        self.store=Store(self.root/"index")
        self.tracks={}
        for n,t in enumerate(("Reference","Candidate","Another")):
            p=self.root/f"{n}.mp3";p.touch()
            self.tracks[str(p)]=Track(str(p),t,"Artist",100,"8A","House")
        self.store.save(self.tracks)
        self.provider=SnapshotProvider(self.store)
        self.request={"id":1,"args":["--title=Reference","--artist=Artist","--no-history"]}
    def ask(self):
        return handle_request(self.provider,json.dumps(self.request))["result"]
    def test_same_rank_but_one_disk_load(self):
        baseline=response_for(self.store,"Reference","Artist",use_history=False)
        with patch.object(self.store,"load",wraps=self.store.load) as load:
            self.assertEqual(self.ask(),baseline)
            self.assertEqual(self.ask(),baseline)
            self.assertEqual(load.call_count,1)
        self.assertEqual(len(baseline["matches"]),2)
    def test_modified_index_invalidates(self):
        self.assertEqual(self.ask()["count"],3)
        self.tracks.pop(next(reversed(self.tracks)))
        self.store.save(self.tracks)
        self.assertEqual(self.ask()["count"],2)
    def test_auth_and_snapshot_changes_invalidate(self):
        self.assertEqual(self.ask()["count"],3)
        imp=Importer(self.store)
        atomic_json(imp.config,{"roots":[str(self.root)]})
        atomic_json(imp.snapshot,{"paths":list(self.tracks)[:2]})
        self.assertEqual(self.ask()["count"],2)
        atomic_json(imp.config,{"roots":[]})
        self.assertEqual(self.ask()["count"],0)
    def test_music_files_are_verified_again(self):
        self.assertEqual(len(self.ask()["matches"]),2)
        Path(next(reversed(self.tracks))).unlink()
        self.assertEqual(len(self.ask()["matches"]),1)
    def test_race_never_returns_old_generation(self):
        with patch.object(self.provider,"stable",return_value=False):
            self.assertEqual(self.ask()["state"],"cache_changed")
        self.assertIsNone(self.provider.snapshot)
    def test_invalid_request_fails_closed(self):
        self.assertEqual(handle_request(self.provider,b'{"id":8,"args":["--help"]}')["result"]["state"],"cache_error")
        self.assertEqual(handle_request(self.provider,b'{"id":8,"args":["--status"]}')["result"]["count"],3)
    def test_persistent_entry_point_and_eof_shutdown(self):
        env={**os.environ,"HOME":str(self.root)}
        store=Store(self.root/"Library/Application Support/SHADY DJ/Flow")
        store.save(self.tracks)
        main=Path(__file__).resolve().parents[1]/"main.py"
        process=subprocess.Popen([sys.executable,str(main),"--live-server"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,env=env)
        try:
            for n in (1,2):
                process.stdin.write((json.dumps({**self.request,"id":n})+"\n").encode());process.stdin.flush()
                result=json.loads(process.stdout.readline())
                self.assertEqual(result["id"],n)
                self.assertEqual(result["result"]["state"],"ready")
            process.stdin.close()
            self.assertEqual(process.wait(timeout=5),0)
        finally:
            if process.poll() is None:process.kill();process.wait()
            process.stdout.close();process.stderr.close()
if __name__=="__main__":unittest.main()
