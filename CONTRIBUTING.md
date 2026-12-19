# Contributing to Hushbat Open

Thanks for helping. This is a small project with one maintainer and a few hours a week, so the rules are narrow on purpose.

## Scope

Hushbat Open is dictation: speech in, text out, pasted safely.

In scope:

- Starting and stopping a dictation (shortcut, middle mouse, hands-free).
- Microphones and audio devices.
- Speech recognition and languages.
- Pasting: the right window, the clipboard, secure input, app-specific behaviour.
- Model installation and hardware support.

Out of scope here: meetings, speakers, summaries, project memory, agent access, text cleanup by a language model, snippets and notes. Those are part of the Hushbat app, a commercial product, and are not developed in this repository.

## Your code is also used in the Hushbat app

The Hushbat app is built on the packages in this repository. A fix you contribute here ships in that commercial app too. Contributions are accepted under Apache-2.0, as section 5 of the licence states, and nothing more is asked of you. The example app under `App/` is the exception: it is GPL-3.0, changes to it are accepted under GPL-3.0, and its scope is fixed in [App/README.md](App/README.md). If that is not acceptable to you, please do not contribute.

## Bugs

Open an issue with the bug form. The Mac model, the macOS version and the app you were dictating into matter most: many bugs appear with one app or one audio device only.

## Ideas and feature requests

Start a Discussion. Issues are for work that has been accepted. An idea that fits the scope gets turned into an issue by the maintainer.

## Pull requests

- Link the accepted issue your change resolves. A pull request without one may be closed without review.
- Keep it to one change. No drive-by refactors or reformatting.
- Add or update a test when you change a decision in `HushbatDictationCore`.
- Describe how you checked it on a real Mac. Compiling and synthetic audio do not prove microphone, shortcut or paste behaviour.
- Sign off every commit (`git commit -s`). The sign-off certifies the [Developer Certificate of Origin](https://developercertificate.org/): you wrote the change or have the right to submit it.

## Rules the code must keep

- Recognition runs on the Mac. No audio or text leaves it. The network is used only when the person installs a model.
- Never paste into a destination that changed after the dictation finished, and never take focus away from an app the person chose.
- Never overwrite a clipboard the person changed, and never press Return in another app.
- Never learn or store anything without an explicit action by the person.

## Build and test

```bash
swift build
swift test
swift run hushbat help
```

[docs/architecture.md](docs/architecture.md) explains how the parts fit together. Read it before changing a paste or lifecycle rule.

## Support and contact

Support is the issue tracker and Discussions. Replies come in batches, usually weekly. For anything that does not fit there, write to dev@hushbat.com.
