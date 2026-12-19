# Hushbat Open, the app

A small menu-bar app around the two packages in this repository. Hold a shortcut, speak, let go: the text is put where your cursor is. It does dictation and nothing else.

It is an example you build yourself. There is no download, no installer and no update channel.

Meetings, notes, memory and agent tools: download [Hushbat](https://hushbat.com).

## Build it

You need an Apple silicon Mac with macOS 14 or later and Xcode 26 or later.

```bash
git clone https://github.com/prometheusone/hushbat.git
cd hushbat
App/build.sh --open
```

The first build takes a few minutes. The app lands in `build/Hushbat Open.app`; move it to Applications if you want to keep it.

## First run

The window lists what is still missing, in this order.

1. **Microphone.** macOS asks once. The microphone is open only while you dictate.
2. **Accessibility.** macOS needs it for two things: seeing the shortcut, and checking the text field before anything is pasted.
3. **A speech model.** Nothing is downloaded until you press Download and confirm. Every file is checked against a pinned SHA-256.

| Model | Size | Use it when |
|---|---|---|
| Nemotron · live English | 626 MB | You dictate in English and want the text to appear while you speak. |
| Whisper large-v3-turbo · multilingual | 1.64 GB | You dictate in another language. |
| Parakeet Ultra · final text | 632 MB | Optional, with Nemotron: the whole text is written again when you finish, in 25 European languages. |

[Which model should I use?](../docs/models.md) has the details. Models are shared with the `hushbat` command-line tool: both use `~/Library/Application Support/LocalFlow/Models`.

## Dictate

- Hold **⌃⌥ Space**, speak, and let go. You can pick another shortcut, or press once to start and once to stop.
- A panel near the bottom of the screen shows the microphone level and the text so far.
- **Escape** throws the dictation away.
- The text is pasted into the field that had focus when you let go. If that field changed, if you typed or clicked in the meantime, or if it is a password field, nothing is pasted. The text then waits under **Copy Last Dictation** in the menu bar.
- Your clipboard is put back after the paste. Return is never pressed for you.

## What it keeps

Settings, in the app's preferences. No audio. No text: the last dictation stays in memory until the next one or until you quit.

## What it does not do

No text cleanup by a language model, no history, no snippets, no writing styles, no personal dictionary, no meetings, no notes, no account. Those are in Hushbat, and requests for them are out of scope here.

## Good to know

- **Permissions and rebuilds.** macOS ties the Accessibility permission to the app's signature. `App/build.sh` signs for this Mac only, so after a rebuild you remove the app under Privacy & Security, Accessibility and add it again. Set `HUSHBAT_OPEN_SIGNING_IDENTITY` to a certificate from your keychain to keep the permission across rebuilds.
- **Next to Hushbat.** The app has its own bundle identifier, `com.hushbat.open`, and can be installed beside Hushbat. If both use the same shortcut, only one of them hears it.
- **Secure input.** While an app holds secure input, as with a password field, macOS hides key presses from every other app. The shortcut then does nothing until that app lets go.

## How it is built

Six files in `App/Sources`:

| File | What it holds |
|---|---|
| `HushbatOpen.swift` | Entry point, menu-bar item, the window. |
| `AppModel.swift` | The host code: permissions, model install and load, and one dictation from the shortcut to the paste. |
| `Readiness.swift` | What is still missing, and the small state types the views show. |
| `Settings.swift` | What is remembered between launches. |
| `MainView.swift` | The window. |
| `OverlayPanel.swift` | The floating panel. It never takes focus and ignores the pointer. |

`AppModel.run` is the sequence from [How it fits together](../docs/architecture.md), in about a hundred lines. Start there if you are putting the packages into an app of your own.

## Licence

The files under `App/` are licensed under the GNU General Public License, version 3 ([LICENSE](LICENSE)). The packages they build on stay Apache-2.0. A build you distribute needs its own name, icon and bundle identifier; see [TRADEMARK.md](../TRADEMARK.md).
