# The command-line tool

`hushbat` turns speech into text on your Mac: from a recording, or from the microphone. It uses the same speech code as the app and shares its model folder.

You need an Apple silicon Mac, macOS 14 or later and Xcode 26 or later. Run the commands from the folder you cloned.

## Start

```bash
swift run hushbat doctor                      # what this Mac can run, and what to install
swift run hushbat install streaming --yes     # 626 MB, English
swift run hushbat install whisper --yes       # 1.64 GB, any language
```

`doctor` looks at your chip, your memory and the language your Mac is set to, and names the model to start with. Add `--language nl` to ask for another language.

Nothing is downloaded without `install --yes`. [Which model should I use?](models.md) explains the three models.

## Commands

| Command | What it does |
|---|---|
| `hushbat doctor` | What this Mac can run and which models to install. |
| `hushbat models` | The three models, their size and whether they are installed. |
| `hushbat install <model> --yes` | Download one model and check every file against its hash. `<model>` is `streaming`, `whisper` or `final`. |
| `hushbat verify [<model>]` | Read the installed files and check their hashes again. |
| `hushbat transcribe <audio file>` | Write the text of a recording. |
| `hushbat listen` | Dictate from the microphone. Return finishes, Control-C throws it away. |
| `hushbat microphones` | The microphones this Mac offers. A star marks the system's input. |
| `hushbat help` | Every command and option. |

| Option | Works with | What it does |
|---|---|---|
| `--engine whisper` or `--engine streaming` | `transcribe`, `listen` | Picks the recognizer. Default: Whisper for a file, streaming for the microphone, when installed. |
| `--final-text` | `--engine streaming` | Lets Parakeet Ultra write the text after the recording ends. |
| `--language <code>` | `transcribe` with Whisper, `doctor` | `transcribe`: skips language detection (`en`, `nl`, `de`, ...). `doctor`: the language you will speak. The streaming engine ignores it. |
| `--times` | `transcribe` | Prints the start and end of each stretch of speech. |
| `--live` | `transcribe --engine streaming` | Prints the text while it grows. |
| `--microphone <name>` | `listen` | A microphone by part of its name. |
| `--seconds <n>` | `listen` | Stops by itself after this many seconds. |
| `--models <folder>` | every command | Another model folder, such as an external drive. |

## Recipes

### A recording into a text file

```bash
swift run hushbat transcribe interview.m4a > interview.txt
```

The text goes to standard output. Progress, the detected language and the timing line go to standard error, so the file holds only the words. Formats macOS reads work: m4a, wav, aiff and caf were tried.

### A folder of recordings

```bash
swift build -c release --product hushbat
for f in recordings/*.m4a; do
    .build/release/hushbat transcribe "$f" > "${f%.*}.txt"
done
```

Build once and call the binary directly. `swift run` checks the build before every run, which adds up over many files. The models are loaded again for each file; that is the larger part of the time for short recordings.

### Text with times

```bash
swift run hushbat transcribe meeting.m4a --times
```

```
[  0.02 -   3.02] The second memo is about the budget for next quarter.
```

Each line is one stretch of speech with its start and end in seconds.

### A language you already know

```bash
swift run hushbat transcribe notes.m4a --language nl
```

Whisper detects the language by itself from the start of the recording. `--language` skips that step, for the times detection gets it wrong. The text is written in the language spoken. It is never translated.

### English, as fast as possible

```bash
swift run hushbat transcribe memo.wav --engine streaming              # fastest, light punctuation
swift run hushbat transcribe memo.wav --engine streaming --final-text # Parakeet Ultra writes the text
```

The streaming engine reads at most five minutes of a file. For longer recordings use Whisper.

### Speak, then paste

```bash
swift run hushbat listen | pbcopy
```

Speak, press Return, and the text is on your clipboard. macOS asks once whether your terminal app may use the microphone. The text grows on one line while you speak. The audio stays in memory; no recording file is written.

### A named microphone

```bash
swift run hushbat microphones
swift run hushbat listen --microphone "MacBook"
```

Part of the name is enough. Without the option, the system's input is used.

### In a script

```bash
swift run hushbat listen --seconds 10 > words.txt 2> status.log
```

The final words go to standard output. The live text is shown only when standard error is a terminal, so it never lands in a log file. The log can hold the microphone's name and the timing. A limit must be a positive number.

### A test clip without a microphone

```bash
say -v Samantha -o hello.aiff "This is a local dictation test. Please review the project notes tomorrow."
swift run hushbat transcribe hello.aiff --engine streaming
```

Name the voice. Without `-v`, `say` uses your Mac's system voice, and some voices speak English in a way the recognizers do not follow.

### Models on another drive

```bash
swift run hushbat install whisper --yes --models /Volumes/Fast/Models
swift run hushbat transcribe talk.m4a --models /Volumes/Fast/Models
```

The app always uses the default folder, `~/Library/Application Support/LocalFlow/Models`.

## Reading the output

```
models ready in 0.4 s
3.3 s of audio in 0.14 s (24x real time), Nemotron
```

The first line is the loading time. The first load after a download or a restart is the slow one, because Core ML prepares the model for your chip. The second line is the recognition time for that file on your Mac.

## When something does not work

| What you see | Why | What to do |
|---|---|---|
| The text is empty for a clip you know has speech | The streaming model is English only, and it returns nothing for a voice it does not follow | Use Whisper, or add `--final-text`. |
| `No speech` from `listen`, with a loudest sample near 0 | The wrong microphone, or its level is down | Run `hushbat microphones`, pick one with `--microphone`, and check the input level in System Settings, Sound. |
| `The microphone is not allowed` | macOS has not allowed your terminal app | Allow it under System Settings, Privacy & Security, Microphone, then start the terminal again. |
| A model is "not installed" after a download that stopped | Some files are missing | Run `install <model> --yes` again. Only missing or damaged files are downloaded. |
| `verify` names a file | That file does not match its hash | Run `install <model> --yes` again. |
| The wrong language comes out | Detection got it wrong | Add `--language <code>`. |
| `the streaming buffer holds five minutes` | The streaming engine stops there | Use Whisper for the whole file. |

Still stuck? [Open an issue](https://github.com/prometheusone/hushbat/issues/new/choose) with the command you ran and the lines it printed.
