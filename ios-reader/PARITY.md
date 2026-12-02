# Apple port status

The Apple port covers the Android reader and audiobook app, with Cat Café and
the online Gutenberg/Wikisource book sources excluded by request. The local
sample, Files imports, and two-book private GitHub catalogue are available in
the source.

| Area | In the Apple source | What remains to verify or match |
| --- | --- | --- |
| Library | EPUB, FolioBook, audio and folder import, covers, search, grids and list, shelves, bulk selection, status, history, file associations and original sample | Physical Files-provider testing and shared annotations across distinct recordings |
| Reader | Readium rendering, saved position, contents, search, page/scroll appearance, tap zones, keyboard navigation inherited from Readium, current-resource page counts, dictionary and explicit translation | Whole-book page counts prepared in advance and physical rendering accuracy; volume buttons retain the system behavior |
| Annotations | Bookmarks, highlights, notes, saved passages, notebook with automatic bullets, timestamps, search, undo and text export | Selection and keyboard behavior on iPhone and iPad |
| Guided reading | Moving window, word groups, rendered lines where the EPUB exposes usable geometry, paragraph focus, WPM/CPS, timed practice with reflection, illustration pauses, independent progress and navigation | Physical layout and pacing |
| Audiobooks | Saved cursor, Apple Now Playing and AirPlay integration, skip controls, rates, chapter selection, M4B chapters, sleep timer, listening history, folder refresh and split | Lock-screen, Bluetooth, playback speed and AirPlay testing; the Apple build keeps local copies, and format support follows AVFoundation |
| Studio snapshots | Edition and revision detection, checksum validation, guarded replacement and position mapping | Device round trips with successive incomplete and complete Studio editions |
| Offline voices | Apple speech plus Kokoro, Supertonic, Pico and Plapre 3 source paths, existing signed-catalogue identities, sample previews, offline model installation, voice choice and local timing test | Apple build and per-model audio/device memory checks; Android lookahead buffering, background transfer resume, and equivalent cold-start behavior |
| Backups | Apple full and metadata ZIP exports, merge restore, Android EPUB backup import, persisted per-book state | Device round trips. Android's library backups contain EPUBs and reading state. The apps have no shared format for audiobook positions or listening history. |
| Private downloads | Private GitHub release access via a Keychain token, approved files checked by size and SHA-256, offline import | Download and playback on a physical iPhone |
| Updates | Apple release checks and links to the matching GitHub release | A published, signed or sideloaded Apple release |

The Windows checks use the Swift compiler in Docker for the platform-independent
code. They cover six local FolioBook manifests, passage timing, Studio snapshot
mapping, Nero chapter metadata, reader tap zones, and 20 shared Pico/Plapre 3
tokenizer fixtures. The Android NDK Clang compiler also checks both bindings to
the shared Pico inference code. These checks do not build the Apple frameworks
or produce an IPA. The macOS workflow and physical iOS/iPadOS checks are
required before calling the Apple version ready.
