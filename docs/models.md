# Which model should I use?

The engine runs three speech models. You install only the ones you want. This page says what each is for, what it costs in disk and waiting time, and how to pick.

If you only want the answer for your Mac, run:

```bash
swift run hushbat doctor
```

It reads your Mac's chip and memory and your system language, and prints the suggestion from the same rule the packages use (`LocalModelPreset.recommended`).

## The three models

| | Nemotron streaming | Whisper large-v3-turbo | Parakeet Ultra |
|---|---|---|---|
| Install name | `streaming` | `whisper` | `final` |
| Download | 626 MB | 1.64 GB | 632 MB |
| Languages | English | About 100, detected from the audio | 25 European |
| Role | Live text while you speak | Live text, or a whole recording | Final text after you let go |
| Live updates | Audio is read in 560 ms chunks; the text so far is reported about every 40 ms | At most once per second of new audio | None; one pass over the whole clip |
| Punctuation | Light; often no final full stop | Full | Full |
| Runs on | CPU and Neural Engine | Core ML, as WhisperKit chooses | Core ML |
| Licence | NVIDIA Open Model License | MIT | CC BY 4.0 |
| Source | [FluidInference/nemotron-speech-streaming-en-0.6b-coreml](https://huggingface.co/FluidInference/nemotron-speech-streaming-en-0.6b-coreml) | [argmaxinc/whisperkit-coreml](https://huggingface.co/argmaxinc/whisperkit-coreml) | [FluidInference/parakeet-ultra-coreml](https://huggingface.co/FluidInference/parakeet-ultra-coreml) |

Parakeet Ultra's languages: Bulgarian, Croatian, Czech, Danish, Dutch, English, Estonian, Finnish, French, German, Greek, Hungarian, Italian, Latvian, Lithuanian, Maltese, Polish, Portuguese, Romanian, Russian, Slovak, Slovenian, Spanish, Swedish and Ukrainian.

The NVIDIA Open Model License is not an open-source licence. Read it before you install `streaming`. Licence details are in [THIRD-PARTY.md](../THIRD-PARTY.md).

## How to pick

In the app, the first two are the radio buttons in the model list and Parakeet Ultra is the tick box below them. On the command line they are `--engine` and `--final-text`.

**You speak English and want the fastest live text.** Install `streaming`. It is the smallest download and the quickest to answer. Its text is plain: little punctuation.

**You speak English and want clean final text.** Install `streaming` and `final`. You see Nemotron's live text while you talk; when you let go, Parakeet Ultra reads the whole clip once and writes the text that is kept. In code this is `FinalTextModel.parakeetUltra`; on the command line it is `--final-text`.

**You speak another language, or several.** Install `whisper`. It detects the language and writes it as spoken. It never translates. It is the slowest of the three to answer, and its live text updates about once a second.

**You speak one of Parakeet Ultra's 25 languages and want speed.** Install `streaming` and `final`. In your own app, add `whisper` if you want the language named for you; the command-line tool does not name the language in this mode. Nemotron's live text will be wrong for anything but English, because it only knows English, but the final text comes from Parakeet Ultra.

**Your Mac has 8 GB.** Prefer `streaming` for English. The rule in the code suggests Whisper on a small Mac only when you do not speak English, so that you are never steered to an English-only model you cannot use.

### The rule the code applies

`LocalModelPreset.recommended(for:language:)` returns one of three presets, or nothing:

| Your Mac | Language | Preset | Models |
|---|---|---|---|
| Not Apple silicon, no Metal, or less than 8 GB | any | none | The engines have not been validated there. |
| 8 GB up to 16 GB | English | `lightweight` | `streaming` |
| 8 GB up to 16 GB | other, or unknown | `balanced` | `whisper` |
| 16 GB and more | any | `balanced` | `whisper` |

A third preset, `expanded`, is never suggested by itself. It is all three: `streaming` for live text, `final` for the kept text and `whisper` for other languages.

Memory figures are a capacity estimate, not a promise about speed. Heat and memory pressure change what a Mac can do from one hour to the next.

## Measure your own Mac

Every `transcribe` run ends with a line like this:

```
4.5 s of audio in 0.22 s (21x real time), Nemotron
```

That is the recognition time for the file you gave it, with the models already loaded. Above the transcript, the `models ready in ...` line is the loading time. The first load after a download or a restart is the slow one: Core ML prepares the model for your chip. Later loads are much quicker.

`hushbat listen` ends with the same kind of line for the microphone: how long you spoke and how soon after Return the text was there.

Compare the engines on a recording of your own voice:

```bash
swift run hushbat transcribe me.m4a --engine streaming
swift run hushbat transcribe me.m4a --engine streaming --final-text
swift run hushbat transcribe me.m4a
```

Add `--times` to see where each stretch of speech starts and ends, and `--language nl` to skip detection.

Two things the numbers do not tell you. A file is not a microphone: live dictation also waits for you to finish speaking. And one recording does not measure accuracy on your accent, your room or your vocabulary. Try several.

## Installing, checking and removing

```bash
swift run hushbat models                    # what is installed
swift run hushbat install final --yes       # download one model
swift run hushbat verify                    # read every installed file and check its hash
```

- **Where they go.** `~/Library/Application Support/LocalFlow/Models`, in `streaming/`, `speech/` (Whisper) and `final/`. Use `--models <folder>` for another place, such as an external drive. The Hushbat app uses the same default folder, so a model installed by either is found by both.
- **What is downloaded.** Only the files listed in [`models.json`](../Sources/HushbatDictationKit/Resources/models.json): each has a URL on `huggingface.co` pinned to one revision, a size and a SHA-256.
- **How it is checked.** `install` hashes what is already there, downloads only what is missing or wrong, and keeps a file only when its hash matches. It refuses to start when the disk has less room than the files still to download plus 128 MiB.
- **Before every load.** `SpeechRecognition.load` checks the hashes again and loads from that folder only. It never downloads. A missing or damaged file makes that engine unavailable, with a message naming the file, and the other engine still loads. `load` throws only when no engine can be used. Run `install` again to replace the file.
- **Removing a model.** Delete its folder. Nothing else refers to it.

## What the engine does with them

- **`load(store:only:finalTextModel:includeLanguageModel:)`** loads what you ask for. With `only: .nemotron` it still loads Whisper next to Nemotron when Whisper is installed, so that the language can be detected; pass `includeLanguageModel: false` for an English-only setup. Parakeet Ultra loads only with the streaming engine and `finalTextModel: .parakeetUltra`.
- **`transcribeLive(_:using:onUpdate:)`** reads a `LiveAudioBuffer` while it fills and reports the text as it grows. The buffer holds five minutes of 16 kHz mono audio.
- **`transcribeFinal(_:)`** is Parakeet Ultra's single pass over a finished clip.
- **`DictationText.choose`** decides which text a dictation keeps: Parakeet Ultra's when it ran and wrote something, else the live recognizer's last text, else the text shown while listening. An empty last pass does not throw away words you already saw.
- **`transcribe(audio:)`** is Whisper on a whole file, with the language detected. Silence returns an empty string instead of an invented word.
- **`detectSpokenLanguage(_:)`** asks Whisper which language the first 30 seconds are in.
- **`transcribeTimed(samples:using:language:)`** returns each stretch of speech with its start, its end and, where the model reports them, the start of each word or token.

One model is loaded per engine and each load is independent: a broken Whisper folder does not stop Nemotron from working.

## Models of your own

The packaged manifest lists these three speech models and nothing else. An app that keeps other models in the same folder can put them through the same checks: define a `ModelStore.Component` with a folder of its own, list its files as `ModelStore.ModelFile` with a pinned `huggingface.co` URL, a size and a SHA-256, and create the store with `ModelStore(root:adding:components:)`. A store that was not given a component has no files for it, so `verify` and `install` fail for it instead of passing empty.
