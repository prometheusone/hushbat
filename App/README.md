# Hushbat Open, the app

A small menu-bar app around the two packages in this repository. Hold a shortcut, speak, let go: the text is put where your cursor is. It does dictation and nothing else.

It is an example you build yourself. There is no download, no installer and no update channel.

Meetings, notes, memory and agent tools: download [Hushbat](https://hushbat.com).

**On this page:** [Build it](#build-it) · [First run](#first-run) · [Dictate](#dictate) · [Tips](#tips) · [When something does not work](#when-something-does-not-work) · [What it keeps](#what-it-keeps) · [Remove it](#remove-it) · [How it is built](#how-it-is-built)

## Build it

You need an Apple silicon Mac with 8 GB of memory or more, macOS 14 or later and Xcode 26 or later.

```bash
git clone https://github.com/prometheusone/hushbat.git
cd hushbat
App/build.sh --open
```

The first build takes a few minutes; later ones are much quicker. The app lands in `build/Hushbat Open.app`. Move it to Applications if you want to keep it.

It has no Dock icon. Look for the waveform in the menu bar. Opening the app again shows its window.

## First run

<p align="center"><img src="../docs/assets/app-setup.png" alt="The window on a first run: two permissions to allow and a model that is downloading" width="62%"></p>

The window lists what is still missing, in this order. The pill at the top right names the next step.

1. **Microphone.** Press Allow; macOS asks once. The microphone is open only while you dictate.
2. **Accessibility.** Press Open Settings and switch Hushbat Open on. macOS needs it for two things: seeing the shortcut, and checking the text field before anything is pasted.
3. **A speech model.** Press Download and confirm. Nothing is downloaded before that, and every file is checked against a pinned SHA-256.

| Model | Size | Pick it when |
|---|---|---|
| Nemotron · live English | 626 MB | You dictate in English and want the text to appear while you speak. |
| Whisper large-v3-turbo · multilingual | 1.64 GB | You dictate in another language, or in several. |
| Parakeet Ultra · final text | 632 MB | Optional, together with Nemotron: the whole text is written again when you finish, in 25 European languages and with full punctuation. |

When the pill says **Ready**, close the window. The app keeps running in the menu bar.

Models are shared with the `hushbat` command-line tool and with Hushbat: all three use `~/Library/Application Support/LocalFlow/Models`, so a model is downloaded once. [Which model should I use?](../docs/models.md) has the details.

## Dictate

<p align="center"><img src="../docs/assets/app-panel.png" alt="The panel while listening: a waveform and the text so far" width="52%"></p>

1. Click into the text field you want the words in.
2. Hold **⌃⌥ Space** and speak. A panel near the bottom of the screen shows the microphone level and the text so far.
3. Let go. The panel says "Writing", and the text is pasted.

**Escape** throws the dictation away at any point.

The text is pasted into the field that had focus when you let go, and only if that field can still be trusted:

- If you typed or clicked after letting go, nothing is pasted. Scrolling is fine.
- If the field, its text or the cursor changed in the meantime, nothing is pasted.
- Into a password field, nothing is pasted.
- If no field had focus, the window you started in is brought back and the text goes there.

When a paste is skipped, the panel says why, and the text waits under **Copy Last Dictation** in the menu bar. Your own clipboard is put back after every paste. Return is never pressed for you.

<p align="center"><img src="../docs/assets/app-panel-notice.png" alt="The panel after a skipped paste: Not pasted, with the reason and where the text waits" width="52%"></p>

## Tips

**Getting good text**

- **Match the model to the language.** Nemotron only knows English. For anything else use Whisper, or Nemotron with Parakeet Ultra.
- **Another language, without Whisper's delay.** Tick Parakeet Ultra. While you speak, the panel shows Nemotron's English guess, which will look wrong. What is pasted is Parakeet Ultra's text.
- **Want full punctuation in English?** Nemotron writes plain text, often without a final full stop. Parakeet Ultra and Whisper write full punctuation.
- **Pick the microphone yourself** if you use a headset or an audio interface. "System default" follows whatever macOS is set to, which changes when you plug something in.
- **Watch the waveform.** Flat bars while you speak mean the wrong microphone or a muted one.

**Working faster**

- **Short notes:** hold to talk. **Long thoughts:** set the shortcut to "Press to start and stop".
- **Hands on the mouse?** Turn on the middle mouse button. Hold it to talk, or double-click it to keep listening and click once more to finish. It is off by default because apps then lose their own middle click.
- **Hands off after letting go.** A key press or a click before the text lands skips the paste; the text then waits under Copy Last Dictation.
- **Changed your mind?** Escape, also while the panel says "Writing", as long as the text has not been pasted yet.
- **Need it twice?** Copy Last Dictation in the menu bar has the last text until a new dictation replaces it.
- **Start at login:** add the app under System Settings, General, Login Items.

**Good to know**

- A dictation ends by itself after five minutes. That text is not pasted; it waits in the menu bar for you to read first.
- The first load after a download or a restart takes longest, because Core ML prepares the model for your chip.
- Three shortcuts are offered: ⌃⌥ Space, ⌃⇧ Space and ⌥⇧ Space. Pick one that no other app uses.
- Hushbat Open has its own bundle identifier, `com.hushbat.open`, and can be installed next to Hushbat. If both use the same shortcut, only one of them hears it; the window warns you.

## When something does not work

| What you see | Why | What to do |
|---|---|---|
| The shortcut does nothing, in every app | Accessibility is not allowed, or it was allowed for an older build | Open the window from the menu bar and look at the pill. After a rebuild, run `tccutil reset Accessibility com.hushbat.open`, open the app and allow it again. |
| The shortcut does nothing, but only sometimes | An app holds secure input. macOS then hides every key press from other apps, so the keyboard shortcut cannot start | Click out of the password field. In Terminal or iTerm, turn off Secure Keyboard Entry. The middle mouse button can still start a dictation meanwhile; where it cannot, the panel says which app holds secure input. |
| The shortcut starts Hushbat instead, or the other way round | Both apps listen for the same keys | Choose another shortcut in one of them, or quit one. |
| The panel says "Loading the speech model" | The model is still loading, after a launch or after you changed the model | Wait for the pill to say Ready. |
| "No speech" | The wrong microphone, or its level is down | Pick the microphone in the window and check the input level under System Settings, Sound. |
| Nonsense in the panel while you speak | You are not speaking English, and Nemotron only knows English | Switch to Whisper, or tick Parakeet Ultra and judge the pasted text, not the panel. |
| "Not pasted" | You typed or clicked, the field changed, it is a password field, or the app does not show its text field to Accessibility | Use Copy Last Dictation in the menu bar and paste it yourself. |
| "Check the text" in Terminal or iTerm | A terminal cannot confirm that the text arrived | Look at the prompt before you dictate again. This notice is normal there. |
| A banner about a clipboard that could not be put back | Restoring what you had copied failed, and nothing is pasted until that is settled | Press Restore, or Discard if you no longer need it. |
| A download stops or fails | The connection dropped, or the disk is full (the files plus 128 MiB must fit) | Press Download or Repair again. Only missing or damaged files are fetched. |
| "The speech model did not load", with a file name | That file does not match its hash | Press Repair on that model. |
| "Recording stopped at the five-minute limit" | A dictation ends there | The text waits under Copy Last Dictation. |
| The window is gone | The app lives in the menu bar | Click the waveform icon and choose Open Hushbat Open, or open the app again. |
| The build fails | Xcode is older than 26, or the Mac is not Apple silicon | Check `xcodebuild -version`. The full log is in `build/HushbatOpen-build.log`. |

Still stuck? [Open an issue](https://github.com/prometheusone/hushbat/issues/new/choose) and name the app you were dictating into: many bugs appear with one app or one microphone only.

## What it keeps

| | |
|---|---|
| Audio | In memory while you dictate, then dropped. No recording file is written. |
| Text | The last dictation, in memory, until a new one replaces it or until you quit. |
| Settings | Recognizer, the Parakeet Ultra tick, shortcut and hold or toggle, mouse button and microphone, in the app's preferences. |
| Models | The files you downloaded, in the model folder. |
| Network | Used only when you press Download, to fetch the files from Hugging Face. |

## What it does not do

No text cleanup by a language model, no history, no snippets, no writing styles, no personal dictionary, no spoken commands, no meetings, no notes, no account. Those are in Hushbat, and requests for them are out of scope here.

## Remove it

Quit Hushbat Open from the menu bar, then:

```bash
defaults delete com.hushbat.open                     # the settings
tccutil reset Accessibility com.hushbat.open         # the permissions
tccutil reset Microphone com.hushbat.open
```

Move the app to the Trash. The models are in `~/Library/Application Support/LocalFlow/Models`; delete that folder only if you use neither the command-line tool nor Hushbat.

## Permissions and rebuilds

macOS ties the Accessibility permission to the app's signature. `App/build.sh` signs for this Mac only, so after a rebuild the old permission no longer counts, although System Settings still shows the switch as on. Reset it with `tccutil reset Accessibility com.hushbat.open` and allow the app again.

To keep the permission across rebuilds, sign with a certificate from your keychain. A free Apple Development certificate is enough:

```bash
security find-identity -v -p codesigning                       # the names you can use
HUSHBAT_OPEN_SIGNING_IDENTITY="Apple Development: you@example.com (TEAMID)" App/build.sh --open
```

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

Where to look when you build an app of your own:

| You want to | Look at |
|---|---|
| Start and stop on a shortcut | `AppModel.start`, `press`, `release` |
| Record and show live text | `AppModel.run`, up to `transcribeLive` |
| Paste safely | `AppModel.release` freezes the destination; `run` calls `TextInsertion.insert` |
| Cancel cleanly | `AppModel.cancel` and the last lines of `run` |
| Install and verify models | `AppModel.install`, `verify`, `reload` |
| Ask for permissions | `AppModel.refreshPermissions`, `requestMicrophone`, `requestAccessibility` |

`AppModel.run` is the sequence from [How it fits together](../docs/architecture.md), in about a hundred lines.

Change the window or the panel and see it without granting permissions:

```bash
HUSHBAT_OPEN_SNAPSHOTS=/tmp/hushbat-open swift test --filter snapshots
```

That renders the window and the panel to PNG files with sample state.

## Licence

The files under `App/` are licensed under the GNU General Public License, version 3 ([LICENSE](LICENSE)). The packages they build on stay Apache-2.0. A build you distribute needs its own name, icon and bundle identifier; see [TRADEMARK.md](../TRADEMARK.md).
