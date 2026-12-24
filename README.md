<p align="center">
  <img src="Design/Logo/renders/mac-hub-app-icon.png" width="128" alt="Mac Hub icon">
</p>

<h1 align="center">Mac Hub</h1>

<p align="center">
  One small menu-bar app for file actions, dictation, scrolling screenshots and a cleaner clipboard.<br>
  Version 1.4.2 · macOS 14 or later · Apple silicon · Apache-2.0
</p>

<p align="center">
  <a href="../../releases/latest"><b>Download the latest release</b></a>
</p>

<p align="center">
  <img src="docs/images/wheel-actions.png" width="300" alt="The Actions wheel for a dragged file">
  <img src="docs/images/wheel-tools.png" width="300" alt="The Tools wheel, which needs no file">
</p>

## What it does

- **Wheels.** Drag files in Finder and hold ⌘: a wheel of actions opens at the pointer. Drop the files on an action to convert, compress, AirDrop, move, remove an image background and more.
- **Tools wheels.** With nothing selected, the same wheel holds a timer, colour picker, calculator, keep awake, camera mirror, screenshot, emoji, your apps and system actions.
- **File conversion.** Images, PDFs, documents, spreadsheets, 3D models, audio, video, subtitles and archives, using what macOS already has. Results are saved beside the original and never overwrite it.
- **Shelf.** Hold a dragged file at the screen edge and a shelf slides in. Collect files there, then drag them out together.
- **Dictation.** Hold a shortcut, speak, let go: the text is pasted into the app you are using. Speech recognition runs on your Mac.
- **Scrolling capture.** Select an area; Mac Hub scrolls it and joins the frames into one long image.
- **QR reader.** Select a QR code on screen to copy its text. Web links also open.
- **Clean links.** Tracking parameters are removed from links you copy.
- **Clean paste.** Text copied from a terminal loses its stray codes, borders and broken line wraps.

## Install

1. Download `MacHub-1.4.2.dmg` from [Releases](../../releases/latest).
2. Open it and drag **Mac Hub** to **Applications**.
3. Open Mac Hub. macOS blocks it the first time, because the app is not notarized by Apple.
4. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.

Mac Hub has no Dock icon. Look for it in the menu bar.

If you would rather not run an app that is not notarized, [build it from source](#build-from-source).

### Permissions

macOS asks for Accessibility at first launch and for the others when a feature first needs them. Settings → Permissions shows which ones are allowed and which are missing.

| Permission | Needed for |
|---|---|
| Accessibility | Pasting dictated or cleaned text, scrolling captures |
| Screen Recording | Scrolling captures and QR codes |
| Microphone | Dictation |
| Automation (Finder) | Opening the wheel for the files selected in Finder, emptying the Trash, ejecting disks |
| Camera | The Mirror tool only |

### Dictation setup

Open **Settings → Dictation** and download a speech model. They range from about 330 MB to 730 MB.

Dictation can also tidy grammar and punctuation with a local AI model. This is optional and needs [Ollama](https://ollama.com):

```bash
ollama pull llama3.2:3b
```

Without Ollama, dictation still works with a lighter clean-up.

## Shortcuts

| Shortcut | Action |
|---|---|
| Drag files + hold ⌘ | Open the file wheel |
| ⌃⌥Space | Open the wheel for the Finder selection, or the Tools wheels if nothing is selected |
| ⌥Space (hold) | Dictate |
| ⌃⌥S | Scrolling capture (Return stops it) |
| ⌃⌥Q | Read a QR code |
| ⌃⌥U | Clean links on the clipboard |
| ⌃⌘P | Paste cleaned text |
| ⌃⌥⌘P | Paste as one line |

In an open wheel, ⌘1, ⌘2 and so on switch wheels, ⌥1–9 runs an action and Esc closes it.

Every keyboard shortcut can be changed or removed: click it in Settings to record another, or ✕ to remove it.

## Settings

- **Wheels:** add, remove and reorder wheels and actions, and choose icons and colours. An action can also open an app or link, copy a text snippet, or run a shell command or a macOS Shortcut.
- **Menu Bar:** choose which lines the menu shows, and their icons.
- **Clipboard:** links and terminal text are cleaned automatically as you copy. Both are on by default and switch off here or in the menu. Passwords, files, pictures and styled text are left alone.

Wheels are stored in `~/Library/Application Support/Spoke/wheels.json`, which you can also edit by hand.

## Privacy

- No account, no analytics and no API keys.
- Audio, text and files stay on your Mac. Mac Hub goes online only to download a speech model you choose. The optional AI clean-up talks to Ollama on your own Mac.
- Dictation history and vocabulary are kept in `~/Library/Application Support/Quill/data.json`.
- Actions such as AirDrop, Mail, links and shell commands do whatever you set them to do.

## Build from source

You need an Apple silicon Mac and Xcode 26 or later (Swift 6.2).

```bash
swift test     # all tests
./build.sh     # build/Mac Hub.app and dist/MacHub-<version>.dmg
```

The first build downloads [FluidAudio](https://github.com/FluidInference/FluidAudio), the only dependency. The app is signed ad hoc, so no Apple developer account is needed.

| Folder | Contents |
|---|---|
| `Sources/MacHub` | The app: wheels and shelf (`Spoke`), dictation (`Quill`), screen capture (`ScrollShot`), clipboard |
| `Sources/MacHubCore` | Speech, transcript and text cleaning code without the interface |
| `Tests` | Tests for text and link cleaning, saved files, wheels and tools |
| `Resources` | Icons, link rules and licences |
| `Design` | Logo sources |

The folder names come from the three separate apps that Mac Hub replaced. If you used Spoke, Quill or ScrollShot, quit them first or their shortcuts clash. Your settings are copied over on first launch.

## Roadmap

[ROADMAP.md](ROADMAP.md) lists what is planned and what each version changed.

## Feedback

Found a problem or have an idea? [Open an issue](../../issues/new). For a problem, please include:

- your macOS version and the Mac Hub version (Settings → General)
- what you did, what you expected and what happened

Issues are public, so leave out anything private. Pull requests are welcome; please run `swift test` first.

## Licence and credits

Mac Hub is open source under the [Apache License 2.0](LICENSE). It includes work from:

- [BetterWispr](https://github.com/opennookorg/betterwispr) by Kartik Labhshetwar, Apache-2.0: the base of the dictation feature
- [OpenPaste](https://github.com/retention-corp/openpaste) by Retention Corp, MIT: text cleaning
- [ClearURLs rules](https://gitlab.com/ClearURLs/rules), LGPL-3.0-or-later: link cleaning
- [FluidAudio](https://github.com/FluidInference/FluidAudio), Apache-2.0: on-device speech recognition

Details and licence texts are in [Resources/Licenses](Resources/Licenses).
