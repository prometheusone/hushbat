# Questions

## Using it

**Is it free?**
Yes. The code is open source and there is nothing to pay for or sign up to. The three speech models are free to download; each has its own licence, listed in [THIRD-PARTY.md](../THIRD-PARTY.md).

**Why is there no download?**
Hushbat Open is source code with an example app you build yourself, in one command. A signed app with an installer and updates is what [Hushbat](https://hushbat.com) is.

**Does it work without internet?**
Yes, once a model is on your Mac. The download is the only time the network is used.

**Which Macs?**
Apple silicon, macOS 14 or later, 8 GB of memory or more. Intel Macs are not supported; the speech engines were validated on Apple silicon only. `swift run hushbat doctor` tells you what your Mac can run.

**Which languages?**
English with Nemotron. About 100 languages with Whisper, which detects the language by itself. 25 European languages with Parakeet Ultra for the final text. The text is written in the language you speak and is never translated. [Which model should I use?](models.md)

**Does it add punctuation?**
The models do. Whisper and Parakeet Ultra write full punctuation. Nemotron writes plain text, often without a final full stop. Nothing rewrites the text afterwards: what the model writes is what you get.

**Can I say "new line" or "comma"?**
No. There are no spoken commands.

**Can I teach it names or my own words?**
No. A personal dictionary is part of Hushbat.

**How long can one dictation be?**
Five minutes. For longer recordings, record a file and use `hushbat transcribe` with Whisper.

**Can I use another shortcut?**
The app offers three: ⌃⌥ Space, ⌃⇧ Space and ⌥⇧ Space, as hold-to-talk or press-to-toggle, plus the middle mouse button. The packages accept most keys together with Control, Option or Command, the function keys F1 to F20, and the middle or an extra mouse button.

**Does it work in every app?**
It pastes into text fields that an app shows to macOS Accessibility. Where it cannot check the field, it does not paste, and the text waits in the menu bar for you to paste yourself. In Terminal and iTerm the text is pasted but cannot be confirmed, so the app asks you to look.

**Why did it not paste?**
Because something changed between letting go and the paste, or the field could not be checked. The panel names the reason. [When something does not work](../App/README.md#when-something-does-not-work) lists them.

**Does it touch my clipboard?**
The paste goes through the clipboard, and what you had copied is put back right after. If you copy something new in between, your new copy is kept.

## Privacy

**Is anything sent anywhere?**
No audio and no text. The only connection this code opens is the model download you start yourself.

**Is audio saved?**
No. It is held in memory while you dictate and dropped afterwards. No recording file is written.

**Is my text saved?**
No. The app holds the last dictation in memory, so you can copy it again, until a new dictation replaces it or until you quit.

**Why does it need Accessibility?**
For two things: to see the shortcut while another app is in front, and to check the text field before pasting, so text never lands in the wrong place or in a password field. [How it fits together](architecture.md#paste-safety-check-by-check) lists every check.

**How can I check all this?**
Read the code. Microphone: [`AudioCapture.swift`](../Sources/HushbatDictationKit/AudioCapture.swift). Keyboard: [`GlobalShortcut.swift`](../Sources/HushbatDictationKit/GlobalShortcut.swift). Paste and clipboard: [`TextInsertion.swift`](../Sources/HushbatDictationKit/TextInsertion.swift). Network: [`ModelStore.swift`](../Sources/HushbatDictationKit/ModelStore.swift), the only file that downloads.

## Hushbat Open and Hushbat

**What is the difference?**
Hushbat Open is dictation: speech in, text out, pasted safely. Hushbat is the commercial Mac app built on the same dictation code, with meetings, notes, memory and agent tools on top. [What is open and what is not](open-and-app.md) has the table.

**Can I run both?**
Yes. They are separate apps and share the downloaded models. Give them different shortcuts.

**Do fixes here reach Hushbat?**
Yes. Hushbat dictates with these packages.

## Building on it

**Can I use the packages in my own app, also a commercial one?**
Yes. The packages are Apache-2.0. Start from [`App/Sources/AppModel.swift`](../App/Sources/AppModel.swift) and [What a host app must provide](architecture.md#what-a-host-app-must-provide).

**Can I ship the example app under my own name?**
Yes, under the GPL-3.0: your version stays open source too. It needs its own name, icon and bundle identifier; see [TRADEMARK.md](../TRADEMARK.md).

**Why two licences?**
The packages are Apache-2.0, so they fit into any app, also a closed one. The example app is GPL-3.0, so a copy that is passed on stays open source.

**Is the API stable?**
Not yet. There is no tagged release, so depend on a commit.

**Can I add a model of my own?**
Yes: `ModelStore(root:adding:components:)` puts your files through the same download and hash checks. See [Models of your own](models.md#models-of-your-own).

**Where do I ask something else?**
[Start a Discussion](https://github.com/prometheusone/hushbat/discussions), or write to [dev@hushbat.com](mailto:dev@hushbat.com).
