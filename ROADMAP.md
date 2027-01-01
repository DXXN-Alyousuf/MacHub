# Mac Hub: releases and roadmap

What comes next and what each version changed. Mac Hub shows the same list in Settings → What's New.

Missing something? [Open an issue](https://github.com/DXXN-Alyousuf/MacHub/issues/new).

## Planned

- [ ] **Clipboard history.** The last things you copied, one click away. Passwords are left out.
- [ ] **Share wheels.** Send a wheel to a friend as one file, and open theirs with a double-click.
- [ ] **Photo backgrounds: many photos at once.** The same background for a whole batch.
- [ ] **Photo backgrounds: trim the edges.** Crop the photo to its subject.
- [ ] **File Editor: make a file fit.** Choose a size, such as 10 MB, and get the best picture or video that fits it.
- [ ] **File Editor: collages, frames and watermarks.**
- [ ] **More formats.** Kindle books (MOBI, AZW3), e-mails (EML, MSG), PowerPoint to PDF, and drawings (DXF).

## 3.0

- [x] **File Editor & Viewer.** One window to view, edit and convert files. It is in the menu bar, on the Tools and Actions wheels, and in Finder under Open With. Drop a file on View, Edit or Convert:
  - text, code, Markdown and RTF: find and replace, check JSON, YAML, TOML and XML for mistakes, tidy up JSON
  - tables: CSV, TSV and the cells of Excel files; formulas, colours and charts stay
  - photos: crop, turn, straighten, light and colour, filters, draw and write, black out parts, find faces and text to hide
  - PDFs: move, turn, delete and add pages, highlight, draw, write, sign, fill in forms, and black out words so that they are really gone
  - sound and video: cut, change the speed, silence, save a frame
  - Save writes over the file and puts the version from before in the Trash; Save a Copy leaves it alone
  - a file that holds more than Mac Hub can keep, such as layers, comments or headers, is never written over: your changes go into a copy
- [x] **Many more formats.** The converter now has its own tools inside the app, which make the download bigger:
  - WebP, MP3, OGG, Opus, WMA, AC3, MKV, WebM, AVI, WMV, MPG and more, to read and to write
  - e-books (EPUB, FB2), comics (CBZ, CBR), fonts, YAML, TOML, OpenDocument, old Excel files, 3MF and GLB models, 7z and more archives
  - SVG to STL: a drawing becomes a plate 3 mm thick, ready for a 3D printer
- [x] **Open a wheel the way you like.** A wheel can have any number of key combinations to hold while you drag. ⇧ and a drag goes straight to Convert. ⌘⇧ tapped together opens the wheel without a drag; other keys can be chosen in Settings
- [x] **Remove the background of a photo** in the File Editor & Viewer, and see the cut-out before you save it. Background Editor on the Tools and Images wheels goes straight there:
  - choose which people or things stay when there are several
  - erase and bring back parts with a brush
  - put a colour, a blur or another picture behind the subject
  - crop, turn, adjust and draw on the same photo
  - save, copy or drag the result out; the original stays as it is
- [x] "Remove Background" keeps photos from a phone the right way up
- [x] The shortcut that opens a wheel closes it too, and so does the menu for the Tools wheels
- [x] **A shortcut for the Tools wheels.** ⌃⌥E opens them, also when files are selected in Finder
- [x] ⌃⌥W opens the wheel. The old ⌃⌥Space never arrived on Macs with two keyboard languages, because macOS switches the language with it. Where ⌃⌥Space works, an update keeps it, and keys that you chose yourself stay too
- [x] **Wheels have their own page in Settings**, with their keys, size and wheels.json. Settings warns about a shortcut that macOS uses itself
- [x] **Settings for the File Editor & Viewer.** Files can open in Edit, and Save can always make a copy. Choose a folder for converted files, the size of STL models, the text size, and what is behind a cut-out at first
- [x] **Search in Settings.** Type what you look for, such as "startup" or "hotkey", and click the result: its page opens at that setting. ⌘F goes to the search. The pages are in groups now
- [x] The permission for pasting, scrolling and clicking has the name your macOS version uses, with steps for macOS 27.3
- [x] Without that permission, scrolling captures and clean paste say so and point to Settings → Permissions
- [x] **Shorter version numbers.** The first number is the version of the app, and the second is for bug fixes and very small features. 4.B1 and 4.B2 would be betas of 4.0

## 2.1.3

- [x] **Update to Beta.** A button in Settings → General → Updates finds the newest test version and installs it. When it has to be installed by hand, it opens its page

## 2.1.2

- [x] The menu-bar icon turns blue when a new version is out

## 2.1.1

- [x] The install window shows how to open Mac Hub when macOS blocks it the first time

## 2.1

- [x] **Updates that install themselves.** One click in the menu or in Settings downloads the new version, checks that it really comes from Mac Hub, replaces the app and opens it again. Your settings and permissions stay. A running dictation, conversion or timer comes first.

## 2.0

- [x] **Faster and lighter.** Give memory back after dictation and other heavy work, and make dictation start and finish sooner.
- [x] **Update alert.** Look for a new version once a day and tell people, with a link in the menu and a dot on the menu-bar icon.
- [x] **OpenRouter for dictation.** Use your own OpenRouter API key in dictation. You choose what it does: tidy the text, recognise the speech, or both. The key is kept in the macOS Keychain.
- [x] **Onboarding screen.** A first-launch guide to what the app does, the permissions it needs and the speech model.
- [x] **New wheel look.** A dark-glass pie. The glass look comes from [Quickwheel](https://github.com/robzilla1738/macOS-quickwheel) (MIT):
  - slices around a small round middle, instead of circles on a ring
  - icons only; the middle shows the name of the slice you point at
  - the chosen slice fills with the accent colour and slides out
  - dots in the middle show which wheel is open
  - short spring animations, switched off with Reduce Motion
- [x] **Copy text from the screen.** Select an area and get its text on the clipboard.
- [x] **Microphone picker.** Choose the microphone for dictation in Settings.
- [x] **Image tools on the wheel.** Resize, compress and remove location data.
- [x] **More dictation languages.** Offer Apple's on-device speech engine beside Parakeet.
- [x] **Conversion progress.** Long conversions show how far they are, and video to GIF says when it keeps only the first 10 seconds.
- [x] **Auto clicker.** A tool on the Tools wheel: choose the speed and the number of clicks. Esc or moving the mouse stops it, and it uses nothing while it is off.
- [x] **One look.** Settings, the welcome guide, the shelf, the messages and the calculator share the wheel's glass look, in light and dark mode.
- [x] **What's New.** This list, inside Mac Hub.
- [x] **Easier to install.** The disk image shows where to drag the app.

## 1.4.2

- [x] Messages about permissions say "Mac Hub", not "Spoke"
- [x] A QR scan blocked by a missing permission no longer turns the next scrolling capture into a QR scan, and QR scans only need Screen Recording
- [x] "To Desktop" leaves a file alone when it is already on the Desktop
- [x] The 5-minute timer and Pomodoro no longer cancel each other
- [x] Renaming a wheel keeps it included in other wheels
- [x] One Settings page shows which permissions are allowed and which are missing
- [x] Cancelling a dictation and starting again at once works
- [x] Tests that save files and read them back

## 1.4.1

- [x] Dictation history and vocabulary survive a restart
- [x] The microphone always stops when a dictation ends or is cancelled
- [x] No 20-second wait when Ollama is not installed
- [x] `.gz` archives extract without damage
- [x] A mistake in `wheels.json` no longer loses your wheels

## 1.4

The first version on GitHub.

- [x] Every shortcut can be changed or removed in Settings

## 1.0 to 1.3

- [x] Spoke, Quill and ScrollShot became one app
- [x] Tracking codes are removed from copied links, and text from a terminal is tidied, by itself if you like
- [x] One Settings window, and a menu that you can arrange
