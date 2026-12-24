# Mac Hub roadmap

What has changed and what comes next. Ticked items are in the version named above them.

Missing something? [Open an issue](https://github.com/DXXN-Alyousuf/MacHub/issues/new).

## Bug fixes (1.4.1)

- [x] Dictation history and vocabulary survive a restart
- [x] The microphone always stops when a dictation ends or is cancelled
- [x] No 20-second wait when Ollama is not installed
- [x] `.gz` archives extract without damage
- [x] A mistake in `wheels.json` no longer loses your wheels

## Smaller improvements (1.4.2)

- [x] Messages about permissions say "Mac Hub", not "Spoke"
- [x] A QR scan blocked by a missing permission no longer turns the next scrolling capture into a QR scan, and QR scans only need Screen Recording
- [x] "To Desktop" leaves a file alone when it is already on the Desktop
- [x] The 5-minute timer and Pomodoro no longer cancel each other
- [x] Renaming a wheel keeps it included in other wheels
- [x] One Settings page shows which permissions are allowed and which are missing
- [x] Cancelling a dictation and starting again at once works
- [x] Tests that save files and read them back

## New in 2.0 (beta)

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
