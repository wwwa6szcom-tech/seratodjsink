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
| `diagnosis_code` | Machine-readable state: `ready`, `no_references`, `layout_missing`, `cache_missing`, `cache_unreadable`, `asset_missing`, `asset_invalid`, `reference_changed`, `foreign_modification`, `backup_invalid`, `recovery_pending`, `app_missing`, `app_invalid`, `version_unsupported` (unknown errors fail closed as `unsafe`). |
| `repair_available`, `repair_action` | Repair can make an original prepared snapshot, recover a pending transaction, or recreate absent referenced PNGs from trusted matching hashes. Action values: `snapshot`, `recover`, `recreate`, `none`. |
| `platter_width`, `platter_height` | Dimensions of the existing shared platter PNG, or null if not validated. |
| `stock_initialization_supported`, `native_platter_text_color`, `native_platter_pointer_color` | False: not verified native operations. The independent editor may preview colors, but cannot claim to change native BPM/time text, pointer, or factory theme. |
| `native_route`, `stock_initialization_reason` | Current route (`unavailable`, `prepared_assets`, or `prepared_repair`) and explicit reason stock initialization is unsupported. Even a successful prepared edit is not proof of stock initialization. |

CLI contract (bundled helper's `--native-skin` arguments):

* `inspect` (read only)
* `repair` (explicit guarded prepared-asset verification/snapshot/recovery; does not initialize stock Serato)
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

The image-only path does not modify Serato's executable, app bundle, QML cache,
license, music library, track metadata, track DJ colour labels, key, cue points,
or playback. This scope deliberately avoids claiming global native colour
changes or a full factory-restoration capability that have not been validated.
Fixture tests do not prove how the live renderer places an image: confirm
that visually on the actual user Mac with Serato closed for apply/restore.


## 0.3.1 diagnosis and repair

A stock Serato installation, or one restored to stock by another tool, can
contain no external prepared PNG references at all. The previous ambiguous
"No prepared image references" error now reports a reason and repair
eligibility. If no existing exact reference can be verified, **repair does
not modify any file**: the user can still design and export a preview but
must not be told the actual Serato interface was changed. A missing runtime
cache may be checked again after Serato is opened and quit normally; this
does not generate a DJ NB skin.

Repair requires both Serato and SSkin closed. On a verified prepared layout
it may:

1. Save first-use exact prepared original images without changing them.
2. Recover the existing DJ NB journal for an interrupted operation; every
   managed asset must still match a known hash.
3. Re-create a *missing* already referenced PNG using a previous DJ NB
   manifest with the exact same filename and hash-verified replacement or
   rollback bytes. This is an atomic create-only operation, never an overwrite.
   New applications save exact replacement bytes before their write. Older
   prepared backups can be refreshed when all currently referenced bytes
   still match their saved last hashes. If no matching blob exists, a missing
   PNG cannot be repaired. The manifest remains consistent if repair is
   interrupted while recreating several absent files.
4. Recheck the resulting prepared references and backup integrity. Existing
   foreign modifications, invalid PNGs, stale references, ambiguous shared
   platters, corrupt or missing trusted backup, and unknown versions stop
   writes rather than guessing.

This is not independent stock initialization. Official public Serato docs
describe [Library + Display settings](https://support.serato.com/hc/en-us/articles/223364427-Library-Display)
and [display modes](https://support.serato.com/hc/en-us/articles/225122768-Display-Modes),
not a user wallpaper or native accent plugin API. Qt's [disk cache documentation](https://doc.qt.io/qt-6.5/qmldiskcache.html)
describes compiler output associated with the application's source and Qt
version, not an interchangeable skin format. The [runtime style mechanism](https://doc.qt.io/qt-6.5/qtquickcontrols-styles.html)
applies to apps selecting compatible Qt Quick Controls styles; there is no
verified evidence that Serato's custom decks expose this mechanism. The
adapter therefore does not synthesize cache references, alter QML bytecode,
override imports, apply global theme colours, or distribute vendor code.

### Stock 4.0.0 independent resource route recheck

A read-only inspection on the actual stock 4.0.0 build 4.0.0.2697 showed
a valid application signature, standard Qt 6.3 framework resources, and no
standalone DJ-specific QML, SVG, RCC, theme, background, or platter resource
outside the bundled standard Qt modules. Only two other PNGs belonged to
Serato Video effects textures, not the Serato DJ interface. The stock
runtime's 174 QML cache files did not contain the previously observed external
prepared-asset marker. An old background PNG existed, but its presence did
not imply a native reference. Thus the safe prepared-image route and the
requested independent stock initialization are separate requirements.
No signed files or runtime caches were altered; no vendor assets were copied.

A verified independent implementation would require a documented or
vendor-authorized mechanism for registering a theme/resource with the stock
application (not merely writable files), plus a controlled stock test
demonstrating both native rendering and full safe restoration. On the
current evidence no such hook is established. The project therefore reports
this state honestly rather than mislabelling a preview, old prepared PNG,
or existing cache as an independently initialized skin.


## 0.3.5 local captured-state profile (hardware test pending)

The profile is separate from the image adapter. Capture a visually confirmed
stock installation with both applications closed, then prepare once with the
existing tool and visually verify the wallpaper and shared platter. Quit both
applications and explicitly capture the working local profile. Only exact
stock/prepared bytes for up to two verified active reference anchors can be
restored, on the same signed 4.0.0.2697 installation, same machine and matching
runtime identity. Each transition verifies original hashes and journals its
writes; no unknown external changes are overwritten. Ordinary unrelated cache
regeneration is not included. There is no cache import/export, seed, compiled
code manipulation or validator bypass. The profile is local, not shared in
the installer. It does not guarantee factory accent colors or fresh stock
initialization. On hardware, verify both activation and restoration, including
after normal restart; stop if validation fails.

CLI profile commands (explicit confirmation required):
`profile-capture-stock --confirmed`, `profile-capture-prepared --confirmed`,
`profile-activate --confirmed`, `profile-restore --confirmed`,
`profile-recover --confirmed`. Inspect includes the separate profile
capability flags, and matching prepared profiles isolate PNG backups.
