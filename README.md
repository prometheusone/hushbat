<p align="center">
  <a href="https://hushbat.com"><img src="docs/assets/banner.png" alt="Hushbat Open. Think out loud. Keep it private." width="100%"></a>
</p>

<p align="center">
  <a href="https://github.com/prometheusone/hushbat/actions/workflows/ci.yml"><img src="https://github.com/prometheusone/hushbat/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/badge/licence-Apache--2.0-5533c1" alt="Licence: Apache-2.0">
  <img src="https://img.shields.io/badge/macOS-14%2B-281a41" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon-required-281a41" alt="Apple silicon required">
  <img src="https://img.shields.io/badge/Swift-6.2-f05138" alt="Swift 6.2">
</p>

# Hushbat Open

The open-source dictation core of [Hushbat](https://hushbat.com) for macOS: local speech recognition, a global hold-to-talk shortcut and a paste that checks where it lands. Everything runs on your Mac.

**What you get from this repository**

- **A small Mac app** you build from source: hold a shortcut, speak, and the text is put where your cursor is. Dictation only.
- **A command-line tool** that turns speech into text on your Mac, from the microphone or from a file, with three local speech models. It also tells you which model fits your Mac and your language.
- **Two Swift packages** you can put in your own app: the decisions (`HushbatDictationCore`) and the macOS side (`HushbatDictationKit`).
- **The code that listens.** What captures the microphone, watches the keyboard and touches the clipboard in Hushbat is here to read.

There is nothing to download here; the app is built from this source. Meetings, notes, memory and agent tools: download [Hushbat](https://hushbat.com).

## The app

<p align="center"><img src="docs/assets/app.png" alt="The Hushbat Open window: permissions, the three speech models, the shortcut and the microphone" width="62%"></p>

You need an Apple silicon Mac with macOS 14 or later and Xcode 26 or later. The first build takes a few minutes.

```bash
git clone https://github.com/prometheusone/hushbat.git
cd hushbat
App/build.sh --open
```

Hushbat Open sits in the menu bar. Allow the microphone and Accessibility, download one speech model, then hold **⌃⌥ Space**, speak and let go. A panel shows the text while you speak, and Escape throws it away.

<p align="center"><img src="docs/assets/app-panel.png" alt="The panel while listening: a waveform and the text so far" width="52%"></p>

The paste is skipped when the text field changed, when you typed or clicked in the meantime, and in a password field; the text then waits in the menu bar to be copied.

It is an example around the two packages and it stays small: no text cleanup, no history, no snippets, no meetings. [More about the app](App/README.md).

## The command-line tool

You need an Apple silicon Mac with macOS 14 or later and Xcode 26 or later.

```bash
git clone https://github.com/prometheusone/hushbat.git
cd hushbat

swift run hushbat doctor                      # what this Mac can run, and what to install
swift run hushbat install streaming --yes     # 626 MB, English, the fastest of the three

say -o hello.aiff "This is a local dictation test. Please review the project notes tomorrow."
swift run hushbat transcribe hello.aiff --engine streaming
```

<p align="center"><img src="docs/assets/terminal.png" alt="Output of hushbat transcribe with the streaming model and with Whisper" width="92%"></p>

That is real output. The speed depends on your Mac; the last line of each run is your own measurement. Nothing is downloaded until you run `install` with `--yes`, and nothing leaves your Mac when you transcribe.

Speaking another language? Install Whisper and drop `--engine`:

```bash
swift run hushbat install whisper --yes       # 1.64 GB, any language, written as spoken
swift run hushbat transcribe recording.m4a
```

### Dictate into the terminal

```bash
swift run hushbat listen                      # speak, then press Return
swift run hushbat listen | pbcopy             # the same, with the text on your clipboard
```

`listen` is one dictation without the shortcut and the paste: the microphone fills a buffer, the text grows on one line while you speak, and Return prints it. macOS asks once whether your terminal app may use the microphone. The audio stays in memory. The command writes no recording file. `swift run hushbat microphones` lists the inputs, and `--microphone` picks one.

For scripts, `hushbat listen --seconds 10 > words.txt 2> status.log` writes the final words to standard output. Live microphone previews appear only when standard error is a terminal. Redirected diagnostics can include the microphone name and timing. A recording limit must be finite and positive.

If the final recognizer returns only whitespace, Hushbat keeps the last usable live words. Silence produces no transcript.

`swift run hushbat help` lists every command. [Which model should I use?](docs/models.md) has the full guide.

## What a dictation does

<p align="center"><img src="docs/assets/dictation-flow.png" alt="Hold a key, speak, let go, and the text is pasted after the destination is checked" width="100%"></p>

The command-line tool shows the first half: the microphone and the recognition. The packages also hold the other half: the global shortcut and the paste. Those need an app around them, with Accessibility permission. [How it fits together](docs/architecture.md) walks through one dictation, check by check.

## Which model

| Model | Install name | Download | Languages | Use it for |
|---|---|---|---|---|
| Nemotron streaming 0.6B | `streaming` | 626 MB | English | Live text while you speak. The fastest. |
| Whisper large-v3-turbo | `whisper` | 1.64 GB | About 100, detected | Any language, written as spoken, never translated. |
| Parakeet Ultra | `final` | 632 MB | 25 European | A second pass that writes the final text after you let go. |

Rule of thumb, which is also what `hushbat doctor` applies: English on a Mac with less than 16 GB, start with `streaming`. Any other language, or 16 GB and more, start with `whisper`. Below 8 GB the engines have not been validated.

Models are not in this repository. Each file is downloaded from a pinned revision on Hugging Face and checked against a recorded SHA-256 before it is used. Read [THIRD-PARTY.md](THIRD-PARTY.md) first: the streaming model is under a licence that is not open source. Details, sizes and trade-offs are in [docs/models.md](docs/models.md).

## Use it in your own app

There is no tagged release yet, so depend on `main` or on a commit:

```swift
.package(url: "https://github.com/prometheusone/hushbat.git", branch: "main")
```

Add `HushbatDictationCore` and `HushbatDictationKit` to your target. Recognition in a few lines:

```swift
import HushbatDictationCore
import HushbatDictationKit

let store = try ModelStore()                       // the model folder and its manifest
try await store.install(component: .streaming) { fraction, _ in
    print("\(Int(fraction * 100)) %")              // an explicit, hash-checked download
}

let speech = SpeechRecognition()
try await speech.load(store: store, only: .nemotron, includeLanguageModel: false)

let buffer = LiveAudioBuffer()                     // 16 kHz mono samples, as they arrive
buffer.append(samples)
buffer.finish()

let text = try await speech.transcribeLive(buffer, using: .nemotron) { partial in
    print(partial)                                 // the text while it grows
}
```

[`Sources/hushbat/Hushbat.swift`](Sources/hushbat/Hushbat.swift) is the complete, working version of this. For the shortcut, the microphone and the paste, start with [docs/architecture.md](docs/architecture.md). If you ship what you build, give it your own name and icon; see [TRADEMARK.md](TRADEMARK.md).

## What is in here

| Target | What it does |
|---|---|
| `HushbatOpen` | The example app in `App/`: menu bar, one window, the floating panel. GPL-3.0. |
| `hushbat` | The command-line tool: `doctor`, `models`, `install`, `verify`, `transcribe`, `listen`, `microphones`. |
| `HushbatDictationCore` | Decisions, with no I/O and no dependencies. Hold-to-talk, middle-mouse and hands-free gestures. The dictation lifecycle. Where a paste may go and when it is refused. The secure-input rule. Live text assembly and which final text is kept. |
| `HushbatDictationKit` | The macOS side. Microphone capture bound to the device you chose. The global shortcut and mouse event tap. Paste with a clipboard snapshot and restore. A model store that checks every file against a recorded hash. Speech recognition with [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) and [FluidAudio](https://github.com/FluidInference/FluidAudio). |
| `LocalFlowClipboard` | A small helper process that reads the clipboard, so a slow clipboard provider cannot stall the input loop. |

```mermaid
flowchart LR
    CLI[hushbat CLI] --> Kit
    Open[Hushbat Open app] --> Kit
    App[Your app] --> Kit
    Kit[HushbatDictationKit] --> Core[HushbatDictationCore]
    Kit --> WK[WhisperKit]
    Kit --> FA[FluidAudio]
    Kit -. child process .-> Helper[LocalFlowClipboard]
```

Run `swift test` to check the shared engine and command-line behaviour. Test microphone capture, shortcuts and paste separately on a real Mac with a foreground app.

## Rules the code keeps

- **Recognition runs on the Mac.** The only network code is the model store's download, which runs when you ask to install a model.
- **A paste never chases a moved target.** Text goes to the control that has focus when you finish. If the app, the control or its text changes before the paste lands, or you type or click, the paste is skipped and the text stays with the caller.
- **Focus is moved only when nothing has it.** Then the window the dictation began in may be brought back.
- **Your clipboard is put back.** A clipboard you changed in the meantime is never overwritten. If putting it back fails, the saved contents are kept so the host app can offer them again. Return is never pressed for you.
- **Secure input is respected.** While an app holds secure input, as with a password field, dictating into that app is refused. The app is named when macOS names it.
- **No translation.** Speech is written in the language spoken.

## Hushbat, the app

> Hushbat is a commercial Mac app built on this code. It adds what is not dictation: meeting transcription, a project memory that takes you back to the exact words behind a decision, text cleanup by a local language model, snippets and notes. None of that is developed here.
>
> [What is open and what is not](docs/open-and-app.md) · [hushbat.com](https://hushbat.com)

## Known limits

- **No releases.** The app is built from source and the API can change without notice until there is a tag.
- **The command-line tool does not paste and has no shortcut.** `listen` prints the text in the terminal it runs in. The global shortcut and the checked paste are in the app.
- **The clipboard helper is expected inside the host app**, at `Contents/Helpers/LocalFlowClipboard`.
- **Old names.** LocalFlow was the project's working name. It is still in some type names, messages and the default model folder, `~/Library/Application Support/LocalFlow/Models`.
- **No speech sample for the device check.** `SpeechRecognition.benchmark` looks for `device-check.aiff` in the package resources and throws when it is missing. Use `hushbat transcribe` to measure your Mac.
- **Live text is English only.** Other languages go through Whisper, or through Parakeet Ultra for the final text.

## Get in touch

- **A bug:** [open an issue](https://github.com/prometheusone/hushbat/issues/new/choose).
- **An idea or a question:** [start a Discussion](https://github.com/prometheusone/hushbat/discussions).
- **A security problem:** report it privately; see [SECURITY.md](SECURITY.md).
- **Anything else:** [dev@hushbat.com](mailto:dev@hushbat.com).

One maintainer, a few hours a week. Replies come in batches.

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md) first. The scope is dictation, and ideas start as a Discussion.

## Licence

Code: [Apache-2.0](LICENSE), except the example app under `App/`, which is [GPL-3.0](App/LICENSE). The name Hushbat, the bat logo and the artwork in `docs/assets` are not licensed; forks need their own name and icon. See [TRADEMARK.md](TRADEMARK.md).
