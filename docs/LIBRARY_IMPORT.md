# Local music library import (0.3.2)

The native app may discover metadata from the known Serato 4 Library/master.sqlite
asset table and legacy _Serato_ database V2 / Subcrates on Music or mounted
external volumes. No history plays are used to discover tracks. The sources
are read-only. Unknown schemas, unreadable files and missing/offline media
are not silently turned into tracks. Relative paths are resolved only against
known volume roots, with ambiguous matches rejected.

The user picks one or more actual music directories or external drives once.
The app stores the authorized absolute roots locally. No drive-wide automatic
search is performed outside these explicit roots; symlink targets are excluded.
On refresh the helper merges Serato metadata (title, artist, BPM, Key, genre)
and supported audio filenames under the selected folders into the existing
schema-1 index, preserving cached analysis for unchanged files, user genre
edits, and offline records. Files discovered only by folder scan have filename
titles until their tags are analyzed; they are not presented as AI-analyzed.
If the audio file is replaced, old embeddings are invalidated on refresh.
The metadata count and audio-model count are separate.

CLI calls, each returning one JSON dictionary:
- `--library-import status`: existing counts and authorized roots.
- `--library-import inspect`: read-only known-source discovery; suggested_roots
  is a list of proposed paths, not granted access.
- `--library-import authorize --root PATH --root OTHER`: replaces the root
  list; no index scan (empty list revokes import authorization).
- `--library-import sync`: metadata-only incremental index of approved
  locations; changed_count, serato_count, unresolved_count, source_errors.
- `--library-import analyze --limit 25`: optional resumable local AST and feature
  analysis; analyzed_count and analysis_errors. Limits are 1–100. Saves every
  five tracks and at batch completion. Re-run before the show rather than
  during live playback. Requires the packaged offline model.

available_count is the number of existing cached files within authorized roots;
offline_count includes previously indexed approved paths now inaccessible;
unauthorized_count preserves pre-existing cached records outside current roots
without new analysis. unresolved_count counts unresolved references in currently
readable known sources; it does not estimate inaccessible libraries or
streaming-only titles. serato_count is unique path references seen, not a promise
of file availability. Existing cached local paths may still be used by legacy
recommendation readers; this authorization only governs new imports and analysis.

Do not open the legacy Tk library-preparation writer while a native import
or analysis batch is active. The native CLI serializes its mutation commands
and atomically replaces the library JSON for concurrent read-only readers.
No music data is uploaded, downloaded or played. Actual Serato 4 schema and
macOS folder authorization prompts must be verified on the target Mac.
