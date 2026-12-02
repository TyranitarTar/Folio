# Folio for iPhone and iPad

The first device preview opens a local version-1 FolioBook and reads its original
EPUB in Readium. The player follows the recorded passage using the bundle's
existing timing data. Import copies the book into private app storage, checks the
EPUB checksum and any supplied audio checksums, and preserves a separate listening
position for each imported package. A book opens paused at its saved position.

The app targets iOS and iPadOS 17 and later. This preview uses the same package
format as Android and Studio. The iOS app uses SwiftUI, Readium Swift and
AVFoundation. Each byte-distinct import is a separate recording in this preview,
including newer Studio snapshots. The player shows the package's audio tracks.
A single-file M4B is displayed as one track.

## Build the device preview

On macOS with Xcode and XcodeGen, run from the Folio repository root:

```sh
bash ios-reader/build-preview.sh
```

The script runs the manifest and passage checks, builds the arm64 device app,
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

Private books and recordings stay in Files and the local library. The source,
build and CI checks contain synthetic test text only.
