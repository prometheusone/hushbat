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

Dictation for macOS that runs on your own Mac. Hold a shortcut, speak, let go: the text is put where your cursor is. No account, no cloud, no audio kept.

This is the open-source dictation core of [Hushbat](https://hushbat.com): a small app you build yourself, a command-line tool, and the two Swift packages both are made of.

<p align="center">
  <a href="#the-app"><b>App</b></a> ·
  <a href="#the-command-line-tool"><b>Command line</b></a> ·
  <a href="#which-model"><b>Models</b></a> ·
  <a href="App/README.md#tips"><b>Tips</b></a> ·
  <a href="App/README.md#when-something-does-not-work"><b>Troubleshooting</b></a> ·
  <a href="docs/faq.md"><b>Questions</b></a> ·
  <a href="docs/architecture.md"><b>How it works</b></a>
</p>

## Pick your way in

| You want to | Start here | What it takes |
|---|---|---|
| Dictate into any app with a shortcut | [The app](#the-app) | One build command, two permissions, one model download. |
| Turn recordings into text, or script dictation | [The command-line tool](#the-command-line-tool) | One command per recording. No permissions for files. |
| Put dictation into your own Mac app | [The packages](#use-it-in-your-own-app) | Two Swift packages, and the example app to copy from. |
| See what listens on your Mac | [How it works](docs/architecture.md) | The code that opens the microphone, watches the keyboard and touches the clipboard. |

Everything here needs an Apple silicon Mac, macOS 14 or later, Xcode 26 or later, and 8 GB of memory or more.

There is nothing to download here; you build from this source. Meetings, notes, memory and agent tools: download [Hushbat](https://hushbat.com).

## The app

<p align="center"><img src="docs/assets/app.png" alt="The Hushbat Open window: permissions, the three speech models, the shortcut and the microphone" width="62%"></p>

**1. Build and open it.** The first build takes a few minutes.

```bash
git clone https://github.com/prometheusone/hushbat.git
cd hushbat
App/build.sh --open
```

**2. Allow two things** in the window that opens: the microphone, and Accessibility. Accessibility is how the app sees the shortcut and checks the text field before it pastes.

**3. Download one speech model.** English: Nemotron, 626 MB. Any other language: Whisper, 1.64 GB. Nothing is downloaded before you press Download.

**4. Dictate.** Click into a text field, hold **⌃⌥ Space**, speak, let go.

<p align="center"><img src="docs/assets/app-panel.png" alt="The panel while listening: a waveform and the text so far" width="52%"></p>

Worth knowing from the first minute:

- **Escape** throws a dictation away.
- **A skipped paste is not lost.** If you typed or clicked after letting go, if the field changed, or in a password field, nothing is pasted. The text waits under **Copy Last Dictation** in the menu bar.
- **Another language at Nemotron's speed.** Tick Parakeet Ultra. While you speak you see Nemotron's English guess; what is pasted is Parakeet Ultra's text, in 25 European languages.
- **Long thoughts.** Switch the shortcut to "Press to start and stop", or turn on the middle mouse button and double-click it. A dictation ends by itself after five minutes.
- **Your clipboard is put back** after the paste, and Return is never pressed for you.

The app stays small on purpose: no text cleanup, no history, no snippets, no meetings. [The app guide](App/README.md) has the first run in detail, [tips](App/README.md#tips), [what to do when something does not work](App/README.md#when-something-does-not-work) and how to remove it.

## The command-line tool

```bash
git clone https://github.com/prometheusone/hushbat.git
cd hushbat

swift run hushbat doctor                      # what this Mac can run, and what to install
swift run hushbat install streaming --yes     # 626 MB, English, the fastest of the three

say -v Samantha -o hello.aiff "This is a local dictation test. Please review the project notes tomorrow."
swift run hushbat transcribe hello.aiff --engine streaming
```

<p align="center"><img src="docs/assets/terminal.png" alt="Output of hushbat transcribe with the streaming model and with Whisper" width="92%"></p>

That is real output. The speed depends on your Mac; the last line of each run is your own measurement. Nothing is downloaded until you run `install` with `--yes`, and nothing leaves your Mac when you transcribe.

| Command | What it does |
|---|---|
| `hushbat doctor` | Says what this Mac can run and which model to install for your language. |
| `hushbat models` | Lists the three models, their size and whether they are installed. |
| `hushbat install <model> --yes` | Downloads one model and checks every file against its hash. |
| `hushbat verify` | Checks the installed files against their hashes again. |
| `hushbat transcribe <file>` | Writes the text of a recording. `--times` adds start and end times. |
| `hushbat listen` | Dictates from the microphone into the terminal; Return finishes. |
| `hushbat microphones` | Lists the microphones this Mac offers. |

A few things people do with it:

```bash
swift run hushbat install whisper --yes               # any language, written as spoken
swift run hushbat transcribe interview.m4a --times    # text with the time of each stretch of speech
swift run hushbat listen | pbcopy                     # speak, press Return, paste anywhere
```

[The command-line guide](docs/cli.md) has recipes for a folder of recordings, a fixed language, scripts and a faster build, and [Which model should I use?](docs/models.md) has the full model guide.

## What a dictation does

<p align="center"><img src="docs/assets/dictation-flow.png" alt="Hold a key, speak, let go, and the text is pasted after the destination is checked" width="100%"></p>

The app does all of this. The command-line tool does the first half: the microphone and the recognition. [How it fits together](docs/architecture.md) walks through one dictation, check by check.

## Which model

| Model | Install name | Download | Languages | Use it for |
|---|---|---|---|---|
| Nemotron streaming 0.6B | `streaming` | 626 MB | English | Live text while you speak. The fastest. |
| Whisper large-v3-turbo | `whisper` | 1.64 GB | About 100, detected | Any language, written as spoken, never translated. |
| Parakeet Ultra | `final` | 632 MB | 25 European | A second pass that writes the final text after you let go. |

Rule of thumb, which is also what `hushbat doctor` applies: English on a Mac with less than 16 GB, start with `streaming`. Any other language, or 16 GB and more, start with `whisper`. Below 8 GB the engines have not been validated.

Models are not in this repository. Each file is downloaded from a pinned revision on Hugging Face and checked against a recorded SHA-256 before it is used. Read [THIRD-PARTY.md](THIRD-PARTY.md) first: the streaming model is under a licence that is not open source. Details, sizes and trade-offs are in [docs/models.md](docs/models.md).

## Privacy, in facts

- **Network.** One place in this repository opens a connection: the model download from Hugging Face, when you press Download or run `install --yes`. Loading and recognition read only the model folder.
- **Audio.** It stays in memory during a dictation and is dropped after it. No recording file is written.
- **Text.** The app keeps the last dictation in memory until a new one replaces it or until you quit. The command-line tool prints to your terminal. Neither writes your words to disk.
- **On disk.** The model files, and the app's settings: which model, which shortcut, which microphone.
- **Not in this code.** No account, no analytics, no update check.

## Use it in your own app

The quickest start is the example app: [`App/Sources/AppModel.swift`](App/Sources/AppModel.swift) is the whole host side in one file, from the shortcut to the paste. [What a host app must provide](docs/architecture.md#what-a-host-app-must-provide) lists the permissions, the helper and the threading rules.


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

## Guides

| Guide | What is in it |
|---|---|
| [The app](App/README.md) | First run, tips, troubleshooting, what it keeps, how to remove it. |
| [The command-line tool](docs/cli.md) | Every command and option, recipes, reading the output. |
| [Which model should I use?](docs/models.md) | The three models, how to pick, how to measure your own Mac. |
| [Questions](docs/faq.md) | Languages, privacy, licences, Hushbat Open and Hushbat. |
| [How it fits together](docs/architecture.md) | One dictation, check by check, and what a host app must provide. |
| [What is open and what is not](docs/open-and-app.md) | Where this repository ends and Hushbat begins. |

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
- **Fast live text is English only.** Whisper shows other languages about a second behind your voice. Parakeet Ultra writes them when you finish.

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
