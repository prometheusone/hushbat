# What is open and what is not

Hushbat Open is the dictation code in this repository. Hushbat is the commercial Mac app built on it. The app dictates with this same code and adds everything that remembers, understands or organises.

| | In this repository | In the Hushbat app |
|---|:---:|:---:|
| Hold-to-talk, middle mouse, hands-free | ✓ | ✓ |
| Microphone capture on the device you chose | ✓ | ✓ |
| Local speech recognition, live text while speaking | ✓ | ✓ |
| Recognition in the language spoken | ✓ | ✓ |
| Safe paste, clipboard kept, secure-input handling | ✓ | ✓ |
| Model installation with hash checks | ✓ | ✓ |
| Command-line tool: transcribe a file, dictate into the terminal | ✓ | |
| A dictation app with a menu-bar item, model list and live text | ✓, built from source | ✓ |
| A signed download with updates | | ✓ |
| Dictation history and statistics | | ✓ |
| Text cleanup by a local language model | | ✓ |
| Snippets, writing styles, personal dictionary | | ✓ |
| Meeting recording and transcription, speakers | | ✓ |
| Project memory with source evidence and search | | ✓ |
| Access for coding agents to the knowledge you choose | | ✓ |
| Private notes and an encrypted library | | ✓ |
| iPhone companion | | ✓ |

## What stays the same

Speech recognition runs on your Mac in both. No audio or text leaves it.

## Why the split

Dictation is where bugs depend on your Mac, your microphone and the app you are typing in. Keeping that code public lets the people who hit those bugs report and fix them, and every fix reaches the app too. The app pays for the work.
