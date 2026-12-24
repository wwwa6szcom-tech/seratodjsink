# Local genre/style recognition

DJ NB uses evidence already present in the local library and the packaged
Audio Spectrogram Transformer (AST). Metadata labels and manual classifications
are preserved. A specific named Edit/Remix can refine a broad genre tag.
An exact genre-named parent folder can provide a low-confidence hint when
no better evidence exists. Artist names, arbitrary song titles, generic
"Club Mix" labels and undocumented crate membership are not genre proof.

Supported metadata labels include Hip-Hop, Commercial Hip-Hop, Trap, Drill,
Boom Bap, G-Funk, R&B, Afrobeats, Afro House, Amapiano, Dancehall, Jersey Club,
Baltimore Club, Brazilian/Baile Funk, Latin Trap, Reggaeton, Latin and others.
Compound labels such as Baile Funk are not misinterpreted as generic disco/funk.

The offline AST classifies at most two bounded excerpts from authorized
music already on disk and derives its existing cached embedding. The generic
AudioSet model is **not** a specialist DJ genre classifier. Only exact
supported model class names can be mapped to broad genres. Generic instrument
or sound classifications do not become genres; unsupported/faint/ambiguous
genre evidence abstains. The model score is not a calibrated correctness
probability, and scene-level labels such as Amapiano/Jersey/Baile Funk cannot
be invented from a broad "Electronic music" output. Explicit metadata is
never overridden with a contradictory model guess. The audio_style side table
uses the existing schema-1 cache and model fingerprint, preserving old readers.
Each track with a valid result (including abstention) marks style-v1 complete,
so it does not continually re-run. Older cached audio embeddings missing
style-v1 are backfilled once during idle offline preparation.

The default combined, smooth and energy-direction modes prioritize genre
compatibility in addition to BPM/pitch, harmony, cached audio and energy.
Known distant styles are left for the explicit Cross-style exploration
mode, never promoted by history alone. Uncertain style receives a capped
score when a reference has known genre. The full DJ tempo/harmonic guardrails,
physical file verification and 24-result cap remain in place; fewer results
are preferable to clearly incompatible filler.

UI/API evidence: genre, genre_tags, genre_source, genre_confidence
(high/medium/low/unknown), genre_model_score (model score if displayed genre
is model-derived); audio_style_checked, audio_style_genre and audio_style_score
independently show cached AST evidence. Library report style_checked_count
and style_pending_count track completed offline analyses, including honest
abstentions; not the number of accurately recognized scene-level genres.
Nothing is downloaded, uploaded, or decoded while performing.
