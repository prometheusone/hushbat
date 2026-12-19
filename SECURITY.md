# Security

## Reporting a problem

Please report security problems privately: open the **Security** tab of this repository and choose **Report a vulnerability**. Do not open a public issue for them.

Include the commit you built from, the macOS version, what you did and what happened. You will get a reply within seven days.

## What counts

This code listens to the microphone, watches for a global shortcut and pastes into other apps, so these matter most:

- Text pasted into an app or control other than the one that had focus when the dictation finished.
- Audio, text or clipboard contents leaving the Mac.
- A paste into an app that holds secure input.
- A model file loaded without passing its hash check.
- Clipboard contents lost or left exposed after a paste.

## Supported versions

There are no releases yet. Fixes go into `main`.
