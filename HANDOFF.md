# Handoff: Mac Hub 2.2.0-beta.2 and 2.1.3

Written 2026-12-30, about 15:45 UTC. Repository: https://github.com/DXXN-Alyousuf/MacHub

Only notes for whoever goes on with this; the app doesn't use the file. Delete it before 2.2 goes into `main`.

## Goal

Get two versions out:

- **2.2.0-beta.2**, a pre-release: everything in 2.2, plus SVG to STL and the "Update to Beta" button.
- **2.1.3**, the stable version: 2.1.2 plus only the "Update to Beta" button.

The user asked for both versions, for SVG to STL "for the 2.2 update", and then to "Prepare beta.2". Both are prepared. Neither is published.

## Where things stand

| What | State |
|---|---|
| `main` | `576afa9`, version 2.1.3. Brought in with the user's go-ahead |
| `claude/2.1.3-beta-button` | `f83571f`, same content as `main` |
| `claude/gallant-brown-r8kj8x` | version 2.2.0-beta.2, pushed. The last change to the code is `8c05997`, to the workflow `c1fa897`; after that only this file |
| Release v2.2.0-beta.1 | Published, only its `.dmg`, no `.sig` |
| Release v2.1.3 | Doesn't exist, no tag |
| Release v2.2.0-beta.2 | Doesn't exist, no tag |
| Latest stable | v2.1.2, with `.dmg` and `.sig` |

On the user's Mac, `~/MacHub-2.1.3/dist` holds four files, built and signed there on 2026-12-30: `MacHub-2.1.3.dmg`, `MacHub-2.2.0-beta.1.dmg`, and a `.sig` for each. The terminal output showed "Signed" for both.

## Done in this stretch

- **2.1.3 into `main`** as one commit.
- **SVG to STL** (`8c05997`). The drawing is rendered at 2048 pixels, its outlines are traced and cut into triangles, and the result is a closed plate.
  - 3 mm thick. Size from the file if it is in mm, cm, Q, in, pt or pc; otherwise the longer side is 100 mm.
  - A one-colour background is left out, and so are soft shadows. Colours are ignored: on a transparent background, a white shape on a black one cuts no hole.
  - Very detailed drawings stop with a clear message.
- **Publish step** (`c1fa897`): if a release already has its DMG, GitHub's build no longer replaces it. The signature fits only the DMG it was made for.

## Checked

- `8c05997`: 192 of 192 tests passed on macOS 26 (job 163357424732), including `drawingsBecomeSolid` and `everySolidIsClosed`.
- On Linux: over 2,000 random pictures gave closed solids; 15 real drawings, rendered with Chromium, had the right shape.
- `c1fa897` changes only the workflow. Its publish step was tried with a stand-in for `gh`: no release, an empty release, a release with a signed DMG.
- 2.1.3: 123 of 123 tests passed on macOS 15. On macOS 26 all but one wheel test passed; that test was corrected, and its new run on macOS 26 was cancelled for lack of a machine.

## Not checked

- The release build (`./build.sh`) of beta.2. GitHub cancelled it twice (runs 52777430525 and 52780639220) because no Mac was free within 15 minutes.
- SVG to STL by hand in the app, and in a slicer.
- The "Update to Beta" button, clicked for real.

## Next steps

1. Build and sign beta.2 on the user's Mac:

   ```bash
   git clone --depth 1 --branch claude/gallant-brown-r8kj8x https://github.com/DXXN-Alyousuf/MacHub ~/MacHub-2.2 &&
   cd ~/MacHub-2.2 && ./build.sh &&
   security find-generic-password -s "Mac Hub update key" -w | swift Resources/sign-update.swift dist/MacHub-2.2.0-beta.2.dmg &&
   open dist
   ```

   The first build also compiles FFmpeg, so it takes longer than 2.1.3 did.
2. Install it from the DMG and convert one SVG to STL.
3. Publish **v2.2.0-beta.2**: target `claude/gallant-brown-r8kj8x`, pre-release, with the `.dmg` and the `.dmg.sig` attached before publishing.
4. Publish **v2.1.3**: target `main`, latest, not a pre-release, with `MacHub-2.1.3.dmg` and `MacHub-2.1.3.dmg.sig` from `~/MacHub-2.1.3/dist` attached before publishing.
5. Check both releases: files there, `.sig` is 88 bytes, v2.2.0-beta.2 on the head of `claude/gallant-brown-r8kj8x`, v2.1.3 on `576afa9`, v2.1.3 marked latest.
6. Click "Update to Beta" in 2.1.3. It should install beta.2.

The user was last given a text to paste into a Claude Code session on their Mac that does steps 1, 3 and 4 with `gh`. Whether they used it is unknown.

## Decisions

- 2.1.3 carries only the button, as the user asked.
- The update key stays in the Mac's Keychain, not on GitHub: whoever got into the GitHub account could otherwise send an update to every user.
- beta.2 is best built on the user's Mac, because it has to be signed there anyway and GitHub's Macs are scarce.
- The beta.1 signature can be skipped once beta.2 is out: the button takes the newest beta.
- 3 mm and 100 mm were my choice; the user hasn't commented on them.

## Gotchas

- **Publish 2.1.3 only with both files attached.** 2.1.2 offers any newer stable release, even one without files.
- An unsigned beta is not installed by the button; it opens the release page instead.
- A tag `v*-beta.*` starts the workflow on GitHub. It tests, builds and then rewrites the release text; a DMG that is already there stays. The beta.1 tag still has the old workflow: don't re-run its run 52731606765, it would replace the DMG.
- `sign-update.swift` must be run from the repository folder; it compares the key with the one in `Updater.swift`. Never print the key.
- `build.sh` stops if a "Mac Hub" disk image is mounted.
- A push to the 2.2 branch before publishing moves what the beta.2 tag will point to. Harmless for notes; a change to the code needs a new build and signature.
- The cloud session could push branches, but not create tags or releases, re-run workflows or download artifacts. It was set up to push to `claude/gallant-brown-r8kj8x`; the user allowed the 2.1.3 branch and `main` for 2.1.3. The Mac's "NineHub" folder was listed as not available to it.
- Tests run with `swift test --no-parallel`; in parallel they wait for each other.

## Key files

- `Sources/MacHub/Formats/Solid.swift`: picture to outlines to closed solid; reads the size from the SVG
- `Sources/MacHub/Formats/Mesh.swift`: reads and writes STL, 3MF, GLB, OBJ
- `Sources/MacHub/Spoke/Converter.swift`: `svgToSTL`, `solidThickness`, `solidSide`, list of targets for each kind of file
- `Sources/MacHub/Files/FileDesk.swift`, `FileDeskView.swift`: the file window and its STL hint
- `Sources/MacHub/UpdateCheck.swift`, `Updater.swift`: finding, checking and installing updates; `updateToBeta()`
- `Tests/MacHubTests/FormatsTests.swift`, `UpdateCheckTests.swift`
- `.github/workflows/build.yml` (2.2 branch only), `build.sh`, `Resources/sign-update.swift`
- `ROADMAP.md`: shown in the app as What's New; its first version section must fit the version in `Resources/Info.plist`

## Open questions

- Have beta.2 and 2.1.3 been published in the meantime?
- Is 3 mm the right thickness, or should it be a setting?
- When does 2.2 go into `main`? Not discussed yet.
