# Folio for iPhone and iPad

Folio targets iOS and iPadOS 17 and later. Import local EPUBs, FolioBooks,
individual audiobooks, and audiobook folders from Files. The reader uses
Readium Swift and the original EPUB bytes. Recorded narration follows the
FolioBook's sentence cues, and the player restores its position paused.
Studio snapshot updates verify edition identity and keep saved positions when
they can be mapped to the revised audio. M4B chapter navigation uses Apple media
metadata with a Nero chapter-list fallback.

The source includes library views, shelves, filters and history, reading
appearance and navigation controls, search, bookmarks, highlights, notebooks,
listening sessions, timed and chapter sleep, backups, Apple speech and guided
reading. Voice packs reuse Folio's existing download catalogue and checksums.
The Apple target shares the Pico and Plapre 3 native inference core with Android
and uses sherpa-onnx for Kokoro and Supertonic. See [port status](PARITY.md) for
what has been checked and what still differs from Android.

## Build the device preview

On macOS with Xcode and XcodeGen, run from the Folio repository root:

```sh
bash ios-reader/build-preview.sh
```

The script runs the compiled data-format, chapter, navigation and tokenizer
checks, builds the arm64 device app,
and packages an unsigned `Folio-iOS-preview.ipa` and SHA-256 file under
`ios-reader/build/artifacts/`. The GitHub Actions workflow runs the same script
and attaches both files to its run. XcodeGen can also generate
`ios-reader/Folio.xcodeproj` for direct use in Xcode.

## Install for personal testing

Download and unzip the **Folio-iOS-preview** Actions artifact on the Windows PC.
Connect the iPhone by USB, open the IPA in Sideloadly, and sign and install it
with your own Apple Account. Enable Developer Mode on the phone as prompted.
Keep the same bundle identifier and account when updating the test build.
With a free Apple Account, Sideloadly can refresh the seven-day signing while
the PC is running and can reach the iPhone.

[Sideloadly setup](https://sideloadly.io/) ·
[Sideloadly FAQ](https://sideloadly.io/faq) ·
[Apple Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device/)

## Download a private FolioBook

Open **Add to library → Private downloads** in Folio. Create a fine-grained
GitHub access token with access to only `TyranitarTar/Folio-Internal-Books` and
the read-only **Contents** permission, then connect with that token in Folio.
Folio keeps the token in the device Keychain. Tap **Download** to verify and
import a book for offline use. The private catalogue offers the two approved
FolioBook packages, and local Files imports are available from the same menu.

[GitHub token setup](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens)

## First device check

1. Copy your existing `.foliobook` to Files and import it in Folio. Turn off
   network access and verify that the book and its narration remain available.
2. Play across a few passage boundaries and seek backward. Verify that Folio
   highlights the corresponding text in the original EPUB and follows the
   new position. Verify both a chapter MP3 package and a single-file M4B.
3. Check lock-screen play and pause, listening with the screen off, and the
   AirPlay picker with a receiver on the same network.
4. Pause, close Folio, and reopen the same book. Check the saved track and
   time, and confirm the player stays paused until Play is tapped.
5. Import an ordinary EPUB, then add a bookmark, highlight, and notebook entry.
   Export a backup and restore it into a clean test installation.
6. Exercise Apple speech and guided reading. Download and exercise each
   installed offline voice, check resume, and test background playback.

Private books and recordings stay in Files and the local library. The source
and hosted CI include Folio's original sample and synthetic test cases. The
optional local manifest checks can use a user's exports without publishing them.
