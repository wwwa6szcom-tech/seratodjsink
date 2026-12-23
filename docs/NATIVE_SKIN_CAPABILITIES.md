# DJ NB native skin capability boundary

This adapter does **not** patch or prepare Serato DJ Pro. Its only native write
targets are PNG files that were already installed and referenced in the
previously verified, prepared **IceBlue-SDJ-400** layout. The baseline is
Serato DJ Pro 4.0.0 on macOS. No other versions have been verified for native
writes; detection on 4.0.1 and later reports their version but refuses native
writes. Even on 4.0.0, a stock/non-prepared install must be reported as not
supported. Future version support requires separately validating that version's
layout and isolating/versioning its backup manifest; version number similarity
alone is insufficient.

The capability flags in the single-line JSON response distinguish preview
features from supported native edits:

| Flag | Meaning |
| --- | --- |
| `version`, `version_verified` | The observed installed Serato version and whether it is the 4.0.0 baseline. This is **not** a prepared-layout guarantee. |
| `prepared` | Exact existing external image references and valid assets detected; no known conflicting file changes. |
| `background`, `background_width`, `background_height` | Existing external background asset and its current PNG dimensions. Require `prepared` as well. |
| `background_regions_baked` | A single already-composited PNG can replace the existing wallpaper. Renderer cropping and exact upper/lower-region mapping still require in-app testing. |
| `region_opacity_native` | False: there is no validated independent native region-opacity control. Preview strengths may be pre-baked into one continuous source image. |
| `platter`, `platter_experimental` | A single shared prepared platter asset; replacing it remains experimental and is not independently writable left/right artwork. Require `prepared` as well. |
| `independent_platters`, `native_theme_color` | False; independently selectable artwork or theme accent are preview-only, not verified native writes. |
| `has_backup`, `backup_complete`, `backup_scope` | A stored first-use snapshot of those already prepared PNGs exists; complete means all detected, unambiguous assets are snapshotted. Scope is `prepared_assets`, never factory stock. |
| `factory_stock_backup` | False. The first saved bytes predate DJ NB edits but may themselves originate from the already prepared layout. |
| `pending` | A durable journal was interrupted. Inspect is read-only; the next write attempt safely recovers if all hashes/references remain known and apps are closed. |

CLI contract (bundled helper's `--native-skin` arguments):

* `inspect` (read only)
* `apply --background /absolute/path.png` or `apply --platter /absolute/path.png`
* `apply-theme --background /absolute/path.png --platter /absolute/path.png`
  (one or both options, at least one)
* `restore` or `restore --background` / `restore --platter`

Source artwork must be normalized PNG. The backend automatically stores exact
original bytes for every detected unambiguous prepared asset **before** the
first replacement. A multi-asset operation uses a durable journal and verifies
before/after hashes. Writes are atomic at the individual file level; if any
member fails, all known members are rolled back. An interrupted group is
recovered on the next write if all targets match known before/after hashes.
External changes, missing/changed references, unsafe path types, running
Serato/SSkin or unsupported versions block a write. The original backups are
retained after restore. If external changes or loss of the prepared reference
prevent recovery, the adapter must report that it cannot safely overwrite
those files rather than force a restore.

No code in this path modifies Serato's executable, app bundle, QML cache,
license, music library, track metadata, track DJ colour labels, key, cue points,
or playback. This scope deliberately avoids claiming global native colour
changes or a full factory-restoration capability that have not been validated.
Fixture tests do not prove how the live renderer places an image: confirm
that visually on the actual user Mac with Serato closed for apply/restore.
