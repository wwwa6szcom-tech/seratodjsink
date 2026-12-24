# Native skin diagnosis — verified behavior, not an initialization claim

A controlled offstage before/after/restore observation showed that a prepared
third-party skin creates separate local image files and changes active Qt UI
cache references, while the installed Serato app bundle metadata and main
executable hash remained unchanged. The matching relevant active cache hashes
returned to their pre-operation values after the user's official restoration;
leftover images alone did not create active references. No third-party code
or seed file is copied into DJ NB.

Qt 6.3's cache holds compiled UI code, not an ordinary image. This does not
prove a supported stock theme hook or justify patching executables or validation.
DJ NB only performs read-only reference diagnostics and independently renders
user-provided PNGs for already verified, active prepared references, with
backup/restore. First-run native initialization, original accent changes,
independent platters, and platter text/pointer colors remain unverified.
The diagnostics distinguish active cache references from leftover PNG files;
the repair button does not bootstrap a stock install or overwrite foreign changes.


Public Qt 6.3.2 references:
- [Qt QML Disk Cache](https://github.com/qt/qtdeclarative/blob/v6.3.2/src/qml/doc/src/qmldiskcache.qdoc)
- [Qt executable compilation unit loader](https://github.com/qt/qtdeclarative/blob/v6.3.2/src/qml/jsruntime/qv4executablecompilationunit.cpp)
- [Qt resource system, host-side resource registration](https://github.com/qt/qtbase/blob/v6.3.2/src/corelib/io/qresource.cpp)
