# Handoff: publish Mac Hub 2.2.0-beta.2 and 2.1.3 from the Mac

Written 2026-12-30 in a cloud session, for a session that runs on the user's Mac. Repository: https://github.com/DXXN-Alyousuf/MacHub

Only notes for that session; the app doesn't use this file. Delete it before 2.2 goes into `main`.

## Goal

Get two versions out. The code for both is finished and pushed. What is left needs the Mac: building, signing with the key in its Keychain, and publishing.

- **2.2.0-beta.2**, a pre-release: everything in 2.2, plus SVG to STL and the "Update to Beta" button.
- **2.1.3**, the stable version: 2.1.2 plus only the "Update to Beta" button.

The user asked for both versions and then to "Prepare beta.2". Publishing is public and can't be taken back quietly, so its go-ahead has to come from the user in the new session.

## Steps on the Mac

**0. Look first.** Something may have been done since this was written.

```bash
gh auth status
gh release list --repo DXXN-Alyousuf/MacHub --limit 5
ls -l ~/MacHub-2.1.3/dist ~/MacHub-2.2/dist
xcodebuild -version
ls -d "/Volumes/Mac Hub"
security find-generic-password -s "Mac Hub update key" > /dev/null && echo "key is there"
```

- `gh` missing or not signed in: that is for the user to set up. Without it, use the release pages under step 4.
- Xcode has to be 26 or newer (2.1.3 was built on this Mac, so it should be).
- `/Volumes/Mac Hub` has to be missing: `build.sh` stops while that disk image is mounted.
- The user's own project folder may be called "NineHub". Leave it alone; the steps use folders of their own.

**1. Build beta.2.** The first build also compiles FFmpeg, so it takes longer than 2.1.3 did.

```bash
git clone --depth 1 --branch claude/gallant-brown-r8kj8x https://github.com/DXXN-Alyousuf/MacHub ~/MacHub-2.2
cd ~/MacHub-2.2 && ./build.sh
```

**2. Try SVG to STL in the finished app.** Nobody has done this yet. The app can convert from the command line:

```bash
cd ~/MacHub-2.2
printf '<svg xmlns="http://www.w3.org/2000/svg" width="40mm" height="20mm" viewBox="0 0 40 20"><path fill-rule="evenodd" d="M0 0H20V20H0ZM5 5V15H15V5Z"/></svg>' > /tmp/frame.svg
"build/Mac Hub.app/Contents/MacOS/MacHub" --convert /tmp/frame.svg stl
"build/Mac Hub.app/Contents/MacOS/MacHub" --render-files /tmp/convert.png /tmp/frame.svg --convert
```

The first prints the path of the STL: a square frame, 20 × 20 × 3 mm, with a square hole. The second draws the Convert window into a picture; it should show an STL button and a hint about 3 mm. The user may also want to open one of their own drawings in a slicer.

**3. Sign.** From the repository folder, or the script can't compare the key. Never print the key.

```bash
cd ~/MacHub-2.2
security find-generic-password -s "Mac Hub update key" -w | swift Resources/sign-update.swift dist/MacHub-2.2.0-beta.2.dmg
```

It says "Signed MacHub-2.2.0-beta.2.dmg". macOS may ask the user to allow the Keychain.

**4. Publish, after the user's go-ahead.** Beta first, then 2.1.3, each with both files.

```bash
gh release create v2.2.0-beta.2 --repo DXXN-Alyousuf/MacHub --target claude/gallant-brown-r8kj8x --prerelease --title "Mac Hub 2.2.0-beta.2" \
  --notes "**A test version.** New since beta.1: SVG to STL, and an Update to Beta button in Settings → General → Updates." \
  ~/MacHub-2.2/dist/MacHub-2.2.0-beta.2.dmg ~/MacHub-2.2/dist/MacHub-2.2.0-beta.2.dmg.sig
```

```bash
gh release create v2.1.3 --repo DXXN-Alyousuf/MacHub --target main --latest --title "Mac Hub 2.1.3" \
  --notes "- **Update to Beta.** A button in Settings → General → Updates finds the newest test version and installs it." \
  ~/MacHub-2.1.3/dist/MacHub-2.1.3.dmg ~/MacHub-2.1.3/dist/MacHub-2.1.3.dmg.sig
```

Without `gh`, the user drops the same files on these pages and clicks Publish release:
[beta.2](https://github.com/DXXN-Alyousuf/MacHub/releases/new?tag=v2.2.0-beta.2&target=claude%2Fgallant-brown-r8kj8x&title=Mac%20Hub%202.2.0-beta.2&prerelease=1), [2.1.3](https://github.com/DXXN-Alyousuf/MacHub/releases/new?tag=v2.1.3&target=main&title=Mac%20Hub%202.1.3)

**5. Check.**

```bash
for t in v2.2.0-beta.2 v2.1.3; do gh release view $t --repo DXXN-Alyousuf/MacHub --json tagName,isPrerelease,isDraft,assets --jq '[.tagName, .isPrerelease, .isDraft, (.assets[] | "\(.name) \(.size)")] | join("  ")'; done
gh api repos/DXXN-Alyousuf/MacHub/releases/latest --jq .tag_name
```

Each has a `.dmg` and a `.sig` of 88 bytes, beta.2 is a pre-release, and the latest is v2.1.3.

**6. Click it.** Mac Hub 2.1.2 → Settings → General → Updates → Check Now brings 2.1.3. There, "Update to Beta" should install beta.2.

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

On the Mac, `~/MacHub-2.1.3/dist` holds four files, built and signed there on 2026-12-30: `MacHub-2.1.3.dmg`, `MacHub-2.2.0-beta.1.dmg`, and a `.sig` for each. The terminal output showed "Signed" for both.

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

## Decisions

- 2.1.3 carries only the button, as the user asked.
- The update key stays in the Mac's Keychain, not on GitHub: whoever got into the GitHub account could otherwise send an update to every user.
- beta.2 is built on the Mac, because it has to be signed there anyway and GitHub's Macs are scarce.
- The beta.1 signature can be skipped once beta.2 is out: the button takes the newest beta.
- 3 mm and 100 mm were the cloud session's choice; the user hasn't commented on them.

## Gotchas

- **Publish 2.1.3 only with both files attached.** 2.1.2 offers any newer stable release, even one without files.
- An unsigned beta is not installed by the button; it opens the release page instead.
- A tag `v*-beta.*` starts the workflow on GitHub. It tests, builds and then rewrites the release text; a DMG that is already there stays. The beta.1 tag still has the old workflow: don't re-run its run 52731606765, it would replace the DMG.
- A push to the 2.2 branch before publishing moves what the beta.2 tag will point to. Harmless for notes; a change to the code needs a new build and signature.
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

- Is 3 mm the right thickness, or should it be a setting?
- When does 2.2 go into `main`? Not discussed yet.
