# DJ NB bundled runtime notices

DJ NB source code is MIT. Bundled third-party components retain their own licenses. FFmpeg and FFprobe are independent command line programs, compiled from FFmpeg 7.1.6 using the included build recipe, without GPL/nonfree components or external codec libraries. They are LGPL-2.1-or-later; the corresponding unmodified source archive and build recipe are included in the DMG's Third-Party-Source folder. See https://ffmpeg.org/legal.html and the included license files.

The Flow helper uses CPython (PSF license), Tcl/Tk (Tcl/Tk license), NumPy (BSD), PyInstaller (GPL with bootloader exception), and related runtime dependencies; package notices are collected in the helper's ThirdParty directory. The optional full build uses PyTorch, Transformers and MIT/ast-finetuned-audioset-10-10-0.4593 (BSD-3-Clause according to its model card); model card and available notices are included. For component license details see each included notice and upstream distribution.

No Serato binaries, artwork or music are included. Apple ad-hoc signing is not Apple Developer ID notarization.
