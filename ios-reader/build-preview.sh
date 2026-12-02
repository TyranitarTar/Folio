#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
mkdir -p build
xcodegen generate --spec project.yml

xcrun swiftc Sources/FolioBook.swift Sources/SnapshotTrackMapping.swift Sources/NeroChapters.swift Sources/PicoTokenizer.swift Sources/ReaderTapZones.swift \
    Checks/ManifestCheck.swift -o build/manifest-check
FOLIO_TOKEN_FIXTURES="$PWD/../app/src/test/resources" build/manifest-check "$@"

xcodebuild -project Folio.xcodeproj -scheme Folio -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$PWD/build/DerivedData" \
    CODE_SIGNING_ALLOWED=NO build

app="$PWD/build/DerivedData/Build/Products/Release-iphoneos/Folio.app"
test -f "$app/Info.plist"
test -x "$app/Folio"
xcrun lipo "$app/Folio" -verify_arch arm64

stage=$(mktemp -d "$PWD/build/ipa.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
mkdir -p "$stage/Payload" build/artifacts
ditto "$app" "$stage/Payload/Folio.app"
ditto -c -k --norsrc --keepParent "$stage/Payload" "$stage/Folio-iOS-preview.ipa"
unzip -tq "$stage/Folio-iOS-preview.ipa"
mv "$stage/Folio-iOS-preview.ipa" build/artifacts/
(
    cd build/artifacts
    shasum -a 256 Folio-iOS-preview.ipa > Folio-iOS-preview.ipa.sha256
)
