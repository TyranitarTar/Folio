# Folio 0.20.0 — Cat Café 0.4

The centre Café tab opens the Camille and Miso project from
`game/house-expansion/cat-cafe-0.4/godot`. The original standalone zip is
preserved. Android uses the project with handheld orientation set to 6 so
the player can remain in portrait. The previous pack remains at its original
path and is accessible from More → Miso’s room.

Run `python game/house-expansion/cat-cafe-0.4/build.py` from android-reader
with Godot 4.7.2. The build checks all ten packed stories to completion and
free play. Copy the resulting dist/miso-home.pck from that project to
app/src/main/assets/cafe-engine/cafe04.pck. Do not overwrite the classic pack.
After assembling the signed release, validate_release_v020.py checks version,
signing continuity, archive integrity and both packs, then exports the APK.

The new stories use the supplied English text, choose randomly with possible
repeats and reset on each visit. Story endings pause at 15 fps. Free mode and
Moments are available from the end screen. Android keeps the Café silent so
audiobook playback continues. The prior saves stay in the classic room.
