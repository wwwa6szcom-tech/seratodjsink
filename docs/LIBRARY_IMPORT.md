# Direct Serato music library import (0.3.5)

Import the actual Serato 4 library list from the read-only SQLite asset table
(including WAL entries while Serato runs). When no modern database is present,
read legacy _Serato_ database V2 / Subcrates in known locations. Never recursively
walk music folders or scan disks. Play history is not a source of tracks.
Observed 4.0 asset columns include portable_id, file_name, name, artist, bpm,
key, genre, file_size, is_missing, type and location_id. Only audio records
not marked missing are included. Absolute paths and local Users/... references
are accepted within authorized music roots; unanchored external-relative
references remain unresolved rather than guessing a disk. Legacy volume crates
may anchor their own volume. No music file is opened or stat'ed during metadata
sync. Authorization is still required for actual file access.

The helper merges title, artist, BPM, key and genre into the existing schema-1
index, preserving manual edits and older caches. A separate active snapshot
limits native live ranking/analysis to authorized, nonmissing current DB rows.
Metadata-only rows can be recommended immediately by rules without AST.
A cached embedding is only used in delivered results after its file fingerprint
is verified; changed cached analyzed files are rejected until reanalysis.
The native live worker ranks the metadata first, verifies the reference and
up to 128 highest ranked files, excludes symlink/changed/missing candidates,
then reranks verified candidates. This bounds filesystem work during performance.
For very large numbers of missing top-ranked choices the result can be shorter
than 16. Actual filesystem availability is verified on demand, not promised
by the DB count.

CLI (one JSON dictionary):
- `--library-import status`: current approved DB-indexed and AI-cached counts.
- `--library-import inspect`: read-only known-source discovery, suggested_roots
  does not constitute authorization.
- `--library-import authorize --root PATH --root OTHER`: replace authorized roots.
- `--library-import sync`: direct DB metadata index, no folder traversal.
- `--library-import analyze --limit 25`: local optional AST/feature analysis,
  checks file paths and fingerprints before use; batches 1–100, saves every five
  and at completion. No music is uploaded/downloaded/played.

count indicates authorized active metadata entries, not verified
physical files. audio_count is cached vector count, pending verification on use.
offline_count reports DB missing flags; unresolved_count includes unanchored or
unauthorized locations; unauthorized_count indicates older cached rows outside
approved roots. A missing/unreadable database preserves the previous snapshot
and reports a source error rather than silently producing a partial list.

Synthetic real-schema fixture: 25,320 local audio rows plus 5,549 unanchored
external rows, 25,320 imported with no directory walk or per-song examination.
Cloud test took ~4.8 seconds initially and ~3.6 seconds unchanged refresh,
not a measured target Mac runtime. Actual Mac import must be verified.

Do not run the legacy Tk library writer simultaneously with the native helper.
The native helper serializes mutations and atomically replaces its cache;
no Serato DB or music file writes.

## 0.3.5 physical file verification
Metadata sync publishes the list immediately. A separate, lower-priority, read-only
`--library-import verify` process checks the exact authorized indexed paths only when Serato is not running, without
reading audio contents or walking folders. It returns available_count, verified_count
and file_unavailable_count separately from Serato's own is_missing rows and unresolved
volume-relative paths. A failed check means currently unavailable, not necessarily
deleted. Recommendation candidates always recheck their actual path. Mount/unmount
events coalesce a new metadata refresh and physical verification if a task is busy.
