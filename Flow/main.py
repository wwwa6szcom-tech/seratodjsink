"""Flow entry point. --self-test verifies packaged dependencies without a GUI."""
import sys

def self_test():
    import pathlib, tempfile, wave, tkinter
    import numpy as np
    from shadyflow.audio import executable, metadata, decode, features, bundled_model, LocalGenreModel
    # Tcl loads its bundled script library without needing the WindowServer.
    assert tkinter.Tcl().eval("info patchlevel")
    with tempfile.TemporaryDirectory() as d:
        from subprocess import run
        for cmd in ("ffmpeg", "ffprobe"):
            run([executable(cmd), "-version"], check=True, capture_output=True)
        file=pathlib.Path(d)/"smoke.wav"
        sr=22050
        y=(np.sin(2*np.pi*440*np.arange(sr*5)/sr)*10000).astype("<i2")
        with wave.open(str(file),"wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(sr); w.writeframes(y.tobytes())
        tags,duration=metadata(file)
        assert duration>=4.9
        data=decode(file,duration=5)
        assert len(data)>=sr*4
        b,k,e=features(data)
        assert e>=0
        if "--with-ai" in sys.argv:
            folder=bundled_model()
            assert folder, "Bundled AI model missing"
            model=LocalGenreModel(folder)
            _,_,embedding=model.analyze_content(file,duration)
            from shadyflow.core import unpack_embedding
            assert unpack_embedding(embedding), "Bundled AI did not produce a usable audio embedding"

if __name__=="__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--native-skin":
        from shadyflow.native_skin import main as skin_main
        sys.exit(skin_main(sys.argv[2:]))
    elif len(sys.argv) > 1 and sys.argv[1] == "--library-import":
        from shadyflow.library_import import main as library_main
        sys.exit(library_main(sys.argv[2:]))
    elif len(sys.argv) > 1 and sys.argv[1] == "--live-decks":
        from shadyflow.deck_state import main as deck_main
        sys.exit(deck_main(sys.argv[2:]))
    elif len(sys.argv) > 1 and sys.argv[1] == "--live-server":
        from shadyflow.live_server import main as server_main
        sys.exit(server_main())
    elif len(sys.argv) > 1 and sys.argv[1] == "--live-recommend":
        from shadyflow.live import main as live_main
        sys.exit(live_main(sys.argv[2:]))
    elif "--self-test" in sys.argv:
        self_test()
    else:
        from shadyflow.gui import main
        main()
