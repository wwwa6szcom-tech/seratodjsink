# Integration / verification notes

## Architecture

- `Sources/ShadyCore`, existing theme model, repository, preview and inspection: unchanged except main window integration; existing backup path retained.
- `Sources/ShadySkin/FlowLauncher.swift`: native hub opens an independent Flow child UI using a locally installed runtime; not a UI embedded in Serato.
- `Flow/shadyflow/core.py`: local cache and recommendation engine; `audio.py`: FFmpeg/NumPy and optional local AST; `serato.py`: read-only adapters; `gui.py`: desktop library, live overlay, clipboard.
- Serato data and audio inputs are never written by Flow. SQLite read-only may use SQLite-managed WAL/SHM access when present; no SQL writes are issued. Unsupported schemas fail explicitly. For a safety-first library import, close Serato first and back up the library.
- Genre metadata can be inaccurate; unknown is deliberately retained. Multiple explicit genre labels are supported, default classifier is rule-based. Optional AI is local and not required.

## Validation at integration

10 Python unittest tests passed with synthetic audio, fixture SQLite DB and temporary files (Linux, Python 3.12, FFmpeg). Python compile and shell syntax checks passed. No macOS/Swift compiler or Serato hardware was available in the integration environment. Swift/macOS workflow is supplied but not guaranteed to succeed until observed. Optional AST weights/inference were not downloaded or tested. Existing SHADY SKIN tests are preserved.

## Hardware acceptance checklist

- [ ] Compile Swift app and run XCTest on macOS 13+ (Apple Silicon and Intel).
- [ ] Install runtime with Python/Tk; launch Flow from native hub in both languages.
- [ ] Restore theme after editing without changing the Serato app.
- [ ] Import a copy of an actual Serato DJ Pro 4.x library; verify local and USB paths, BPM/key, duplicate behavior.
- [ ] Test History during an actual two/four-deck mix. Confirm delay and active track ambiguity.
- [ ] Verify overlay location, macOS full-screen Spaces, focus and clipboard in Serato search.
- [ ] Measure memory/CPU and audio stability on M1 8GB during performance.
- [ ] Validate optional AST genre labels against a manually labeled collection.
- [ ] Keep recommendations as assistance, not automated playback.

## References

- Serato official library support: https://support.serato.com/hc/en-us/articles/204022904-What-is-in-the-Serato-folder
- Serato history behavior: https://support.serato.com/hc/en-us/articles/223455687-History
- Community 4.x schema observations (not an official integration API): https://github.com/LegendT/serato-crates-sync/blob/main/docs/internals.md
- History database observation: https://www.deckcaddie.com/blog/serato-5-play-history-master-sqlite
- Optional AST model: https://huggingface.co/MIT/ast-finetuned-audioset-10-10-0.4593
