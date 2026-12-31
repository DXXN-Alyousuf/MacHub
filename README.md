<p align="center">
  <img src="Design/Logo/renders/mac-hub-app-icon.png" width="128" alt="Mac Hub icon">
</p>

<h1 align="center">Mac Hub</h1>

<p align="center">
  <b>Drag files, hold ⌘, and a wheel of actions opens.</b><br>
  Convert, share, shrink or move them without opening another app.
</p>

<p align="center">
  <img src="docs/images/demo.gif" width="720" alt="Animation: a photo is dragged out of a folder, ⌘ opens the wheel, the photo is dropped on JPEG, and a converted copy appears beside the original">
</p>

<p align="center">
  <a href="../../releases/latest"><b>Download Mac Hub</b></a><br>
  Free and open source · macOS 14 or later · Apple silicon · Version 2.1
</p>

Mac Hub lives in the menu bar. Besides the wheel it has dictation, a shelf for files, scrolling screenshots, text from the screen and a cleaner clipboard. There is no account and no tracking, and files and recordings stay on your Mac unless you choose otherwise.

> [!NOTE]
> macOS blocks Mac Hub the first time, because it is not notarized by Apple. [Opening it takes four steps](#install), and you can also [build it yourself](#build-from-source).

## What it does

- **Wheels.** Drag files in Finder and hold ⌘: a wheel of actions opens at the pointer. Drop the files on an action to convert, compress, AirDrop, move and more. Pictures get their own wheel: resize, make smaller, remove the location or remove the background.
- **File Editor & Viewer (beta, from 2.2).** One window to view, edit and convert files. Open it from the menu bar and drop files on it. It edits text and code, tables (CSV and Excel), photos, PDFs, sound and video. Saving writes over the file and puts the version from before in the Trash. Settings → File Editor & Viewer changes that, and more.
- **Photos without their background (beta, from 2.2).** In the same window, cut the subject out of a photo and see it before you save. Choose who stays, correct the edge with a brush, and put a colour, a blur or another picture behind it. It runs on your Mac, and the photo itself stays as it is.
- **Tools wheels.** With nothing selected, the same wheel holds a timer, auto clicker, colour picker, calculator, keep awake, camera mirror, screenshot, emoji, your apps and system actions.
- **File conversion.** Images, PDFs, documents, spreadsheets, 3D models, audio, video, subtitles and archives. From 2.2 also WebP, MP3, Opus, MKV, WebM, e-books, comics, fonts, YAML and many more, and SVG drawings become STL models for 3D printing. Everything runs on your Mac. Results are saved beside the original, or in a folder you choose for the File Editor & Viewer, and never overwrite it, and long conversions show how far they are.
- **Shelf.** Hold a dragged file at the screen edge and a shelf slides in. Collect files there, then drag them out together.
- **Dictation.** Hold a shortcut, speak, let go: the text is pasted into the app you are using. Speech recognition runs on your Mac unless you turn on OpenRouter, in over 50 languages, and you can choose the microphone. If something goes wrong, your recording is kept so you can try again.
- **Scrolling capture.** Select an area; Mac Hub scrolls it and joins the frames into one long image.
- **Text from the screen.** Select an area to copy the text in it, even from a picture or a video.
- **QR reader.** Select a QR code on screen to copy its text. Web links also open.
- **Clean links.** Tracking parameters are removed from links you copy.
- **Clean paste.** Text copied from a terminal loses its stray codes, borders and broken line wraps.

<p align="center">
  <img src="docs/images/wheel-2-actions.png" width="280" alt="The Actions wheel for a dragged file">
  <img src="docs/images/wheel-2-tools.png" width="280" alt="The Tools wheel, which needs no file">
</p>

## Install

1. Download `MacHub-2.1.2.dmg` from [Releases](../../releases/latest).
2. Open it and drag **Mac Hub** to **Applications**.
3. Open Mac Hub. macOS blocks it the first time, because the app is not notarized by Apple. Click **Done**.
4. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.

Mac Hub has no Dock icon. Look for it in the menu bar. A short guide opens the first time; Settings → General shows it again.

### Updates

Mac Hub looks for a new version once a day and turns its menu-bar icon blue when there is one. **Install and Restart** in the menu does the rest: it downloads the new version, checks its signature, replaces the app and opens it again. Nothing is installed without that click, and Mac Hub asks you to finish a running dictation, conversion or timer first. Coming from 2.0 or older, install the new version by hand once, as above.

**Update to Beta** in Settings → General → Updates gets the newest test version (from 2.1.3). After it you get every new beta, and the finished version when it is out. 2.2.0-beta.5 is the last beta of 2.2.

Version numbers will get shorter: X.X for a finished version and X.BX for a beta, instead of X.X.X. Versions that are already out keep their numbers.

### Permissions

macOS asks for a permission when a feature first needs it. The welcome guide and Settings → Permissions show which ones are allowed and which are missing.

| Permission | Needed for |
|---|---|
| Accessibility (macOS 27.0 to 27.2: Device Control and Data Access; [27.3 and later](#macos-273-and-later): System & App Protection Override) | Pasting dictated or cleaned text, scrolling captures, the auto clicker, keys alone such as ⌘⇧ (beta, from 2.2) |
| Screen Recording | Scrolling captures, QR codes, text from the screen |
| Microphone | Dictation |
| Automation (Finder) | Opening the wheel for the files selected in Finder, emptying the Trash, ejecting disks |
| Automation (System Events) | The Dark Mode tool only |
| Camera | The Mirror tool only |

#### macOS 27.3 and later

Since macOS 27.3, macOS doesn't ask about System & App Protection Override by itself, so you add Mac Hub to the list yourself. Wheels, the shelf, file conversion, QR codes and text from the screen work without it, except opening wheels with keys alone, such as ⌘⇧.

1. In Mac Hub, open **Settings → Permissions** and click **Open Settings…** beside System & App Protection Override. In System Settings it is under Privacy & Security.
2. Click **+** and choose **Mac Hub**. If the list doesn't show it, pick it in your Applications folder.
3. Click **Override System Protections** (Apple also calls it **Bypass System Protections**). With **Choose Apps**, macOS limits Mac Hub to the apps you pick, and pasting or clicking may not work.
4. Confirm each warning, click **Allow System & App Protection Override**, enter your password and click **Modify Settings**.

macOS shows the same warnings for every app with this permission, because it covers [everything such an app could do](https://support.apple.com/en-us/149699). Mac Hub uses it only to press ⌘V, scroll and click for you, and to notice when you tap modifier keys such as ⌘⇧ together, and you can [check that in the code](Sources).

### Dictation setup

Open **Settings → Dictation** and download a speech model. The Parakeet models range from about 330 MB to 730 MB and know up to 25 languages. Apple's own engine knows more than 50, including Arabic, and macOS downloads a language when you choose it. (On macOS 14 and 15 it offers fewer languages and asks for the Speech Recognition permission.)

Dictation can also tidy grammar and punctuation with a local AI model. This is optional and needs [Ollama](https://ollama.com):

```bash
ollama pull llama3.2:3b
```

Without Ollama, dictation still works with a lighter clean-up.

#### OpenRouter (optional)

With your own [OpenRouter](https://openrouter.ai) API key, an online model can recognise the speech, tidy the text, or both. Both are off until you turn them on in Settings → Dictation. If online recognition fails, the speech model on your Mac is used instead. The key is kept in the macOS Keychain; after an update, macOS may ask once whether the new version may read it.

## Shortcuts

| Shortcut | Action |
|---|---|
| Drag files + hold ⌘ | Open the file wheel |
| Drag files + hold ⇧ | Open the Convert wheel |
| Tap ⌘⇧ together (beta, from 2.2) | The same as ⌃⌥W, without another key (needs a [permission](#permissions)) |
| ⌃⌥W (⌃⌥Space before 2.2) | Open the wheel for the Finder selection, or the Tools wheels if nothing is selected. Press it again to close |
| ⌃⌥E (beta, from 2.2) | Open the Tools wheels, whatever is selected in Finder. Press it again to close |
| ⌥Space (hold) | Dictate |
| ⌃⌥S | Scrolling capture (Return stops it) |
| ⌃⌥T | Copy text from the screen |
| ⌃⌥Q | Read a QR code |
| ⌃⌥U | Clean links on the clipboard |
| ⌃⌘P | Paste cleaned text |
| ⌃⌥⌘P | Paste as one line |

In an open wheel, a click in the middle, Tab or ⌘1, ⌘2 and so on switch wheels, ⌥1–9 runs an action and Esc closes it.

Every keyboard shortcut can be changed or removed: click it in Settings to record another, or ✕ to remove it.

## Settings

Search at the top (⌘F) finds a setting or one of your wheels, also by related words such as "hotkey", and opens its page at the right place.

- **Wheels:** add, remove and reorder wheels and actions, and choose icons and colours. An action can also open an app or link, copy a text snippet, or run a shell command or a macOS Shortcut.
- **Menu Bar:** choose which lines the menu shows, and their icons.
- **Clipboard:** links and terminal text are cleaned automatically as you copy. Both are on by default and switch off here or in the menu. Passwords, files, pictures and styled text are left alone.

Wheels are stored in `~/Library/Application Support/Spoke/wheels.json`, which you can also edit by hand.

## Privacy

- No account and no analytics.
- Audio, text and files stay on your Mac, unless you turn on OpenRouter. The optional AI clean-up talks to Ollama on your own Mac.
- Mac Hub goes online only to download a speech model or language you choose, once a day to ask GitHub whether a new version is out, and to download that version when you click Install. GitHub then sees your internet address, as any website does, and nothing else about you or your Mac. You can turn the check off in Settings → General.
- If you turn on OpenRouter, your recording (for speech) or your text (for tidying) goes to OpenRouter and to the company that runs the model you choose, together with your vocabulary list and, for tidying, your Cleanup notes. Nothing is sent while both boxes are off.
- A recording that could not be recognised is kept in `~/Library/Application Support/Quill` until you retry it, for a week at most. All other recordings are deleted at once.
- Dictation history and vocabulary are kept in `~/Library/Application Support/Quill/data.json`.
- Actions such as AirDrop, Mail, links and shell commands do whatever you set them to do.

## Build from source

You need an Apple silicon Mac and Xcode 26 or later (Swift 6.2).

```bash
swift test --no-parallel     # all tests
./build.sh     # build/Mac Hub.app and dist/MacHub-<version>.dmg
```

The first `./build.sh` also downloads and builds FFmpeg, which takes a few minutes. For the conversion tests, run `tools/ffmpeg/build.sh` before `swift test --no-parallel`.

The first build downloads [FluidAudio](https://github.com/FluidInference/FluidAudio), the only dependency. The app is signed ad hoc, so no Apple developer account is needed.

Updates carry a second signature (Ed25519). `Resources/sign-update.swift` makes it, with a secret key that is not in this repository. If you publish your own version, make your own key and change `key` and the addresses in `Updater.swift` and `UpdateCheck.swift`.

| Folder | Contents |
|---|---|
| `Sources/MacHub` | The app: wheels and shelf (`Spoke`), dictation (`Quill`), screen capture (`ScrollShot`), clipboard |
| `Sources/MacHubCore` | Speech, transcript and text cleaning code without the interface |
| `Tests` | Tests for text and link cleaning, saved files, wheels and tools |
| `Resources` | Icons, link rules and licences |
| `Design` | Logo sources |

The folder names come from the three separate apps that Mac Hub replaced. If you used Spoke, Quill or ScrollShot, quit them first or their shortcuts clash. Your settings are copied over on first launch.

## Roadmap

[ROADMAP.md](ROADMAP.md) lists what is planned and what each version changed. Mac Hub shows the same list in Settings → What's New.

## Feedback

Found a problem or have an idea? [Open an issue](../../issues/new). For a problem, please include:

- your macOS version and the Mac Hub version (Settings → General)
- what you did, what you expected and what happened

Issues are public, so leave out anything private. Pull requests are welcome; please run `swift test --no-parallel` first.

## Licence and credits

Mac Hub is open source under the [Apache License 2.0](LICENSE). It includes work from:

- [BetterWispr](https://github.com/opennookorg/betterwispr) by Kartik Labhshetwar, Apache-2.0: the base of the dictation feature
- [OpenPaste](https://github.com/retention-corp/openpaste) by Retention Corp, MIT: text cleaning
- [ClearURLs rules](https://gitlab.com/ClearURLs/rules), LGPL-3.0-or-later: link cleaning
- [FluidAudio](https://github.com/FluidInference/FluidAudio), Apache-2.0: on-device speech recognition
- [FFmpeg](https://ffmpeg.org), LGPL-2.1-or-later, with LAME, Opus, Vorbis, libvpx and libwebp: sound, video and WebP conversion (from 2.2). It is a program of its own inside the app, without network code, and it runs in a sandbox

The wheel's glass look was inspired by [Quickwheel](https://github.com/robzilla1738/macOS-quickwheel).

Details and licence texts are in [Resources/Licenses](Resources/Licenses).
