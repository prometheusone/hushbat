# How it fits together

This page follows one dictation through the code: the gesture, the microphone, the recognizer and the paste, check by check. It describes what the code in this repository does. Where a host app has to do something, it says so.

The package needs macOS 14 and is written in Swift 6 language mode. [Which model should I use?](models.md) covers the speech models.

## The targets

Core imports only Foundation and holds state machines and decisions. Kit talks to macOS and the speech libraries. `LocalFlowClipboard` is an executable that Kit starts as a child process. The `hushbat` command-line tool sits on top of Kit and uses the model store, speech recognition, the live audio buffer and the device and preset rules. Its `listen` command also uses microphone capture. It never touches the shortcut or the paste. The `HushbatOpen` app in `App/` is the host code for all of it: shortcut, capture, recognition and paste.

```mermaid
flowchart LR
    CLI[hushbat] --> Kit
    Open[HushbatOpen] --> Kit
    Kit[HushbatDictationKit] --> Core[HushbatDictationCore]
    Kit --> WK[WhisperKit]
    Kit --> FA[FluidAudio]
    Kit --> MAC[macOS frameworks]
    Kit -. runs as child .-> Helper[LocalFlowClipboard]
    Helper --> APPKIT[AppKit]
    MAC --- L1[AppKit and ApplicationServices]
    MAC --- L2[CoreAudio and AVFoundation]
    MAC --- L3[CoreML, Metal, CryptoKit, Carbon]
```

Code: `Package.swift`, `SpeechRecognition.swift`, `TextInsertion.swift`, `AudioCapture.swift`, `DeviceProbe.swift`, `ModelStore.swift`, `LocalFlowClipboard.swift`

| Target | Main types | Purpose |
| --- | --- | --- |
| Core | `DictationLifecycle` | One session as a state machine |
| Core | `ActivationGesture`, `ActivationConfiguration` | Start rules and validated bindings |
| Core | `InsertionFallbackReason`, `FocusReturn` | Why a paste was skipped; focus return |
| Core | `SecureInput` | Secure input holder |
| Core | `LiveAudioBuffer`, `StreamingTranscript` | Locked sample store; draft text commits |
| Core | `DictationText`, `DeliveryDecision` | Which text is kept; one claim per delivery |
| Kit | `GlobalShortcut` | Event taps that drive gestures |
| Kit | `AudioCapture`, `BoundMicrophone` | Microphone selection and capture |
| Kit | `SpeechRecognition` | Loads and runs speech models |
| Kit | `FocusSnapshot`, `FocusOrigin`, `TextInsertion` | Destination checks and the paste |
| Kit | `ModelStore`, `ModelLocation`, `SpeechModelSelection` | Model files, folder, saved choice |

Code: `DictationLifecycle.swift`, `ActivationGesture.swift`, `ActivationConfiguration.swift`, `InsertionTargetPolicy.swift`, `SecureInput.swift`, `LiveAudioBuffer.swift`, `StreamingTranscript.swift`, `Transcript.swift`, `DeliveryDecision.swift`, `LocalModelPreset.swift`, `DeviceCapability.swift`, `SpokenLanguage.swift`, `MiddleMouseGesture.swift`, `HoldGesture.swift`, `TerminationDrain.swift`, `GlobalShortcut.swift`, `AudioCapture.swift`, `BoundMicrophone.swift`, `AudioInput.swift`, `SpeechRecognition.swift`, `TextInsertion.swift`, `ModelStore.swift`, `ModelLocation.swift`, `ModelPlan.swift`, `DeviceProbe.swift`

## Life of one dictation

No type here calls the others in sequence. A host app wires them together through callbacks. The example app does it in `AppModel.run` (`App/Sources/AppModel.swift`). The diagram shows the order the guards in the code allow.

```mermaid
sequenceDiagram
    participant GS as GlobalShortcut
    participant H as Host code
    participant LC as DictationLifecycle
    participant AC as AudioCapture
    participant SR as SpeechRecognition
    participant FS as FocusSnapshot
    participant TI as TextInsertion
    participant CB as InsertionClipboard
    GS->>H: onPress after secure input check
    H->>LC: start, then beginRecording
    H->>AC: start returns LiveAudioBuffer
    H->>SR: transcribeLive with buffer
    SR-->>H: onUpdate with partial text
    GS->>H: onReleaseAt
    H->>LC: stopRecording
    H->>AC: stop with atHostTime
    SR-->>H: final live text
    H->>SR: transcribeFinal, optional
    H->>H: DictationText.choose
    H->>FS: capture, may return to origin window
    H->>TI: insert text into capture
    TI->>FS: claim, validationFailure
    TI->>CB: prepare, then stage
    TI->>FS: final validation
    TI->>TI: post Command V
    TI->>FS: acknowledged, polled
    TI->>CB: restore
    TI-->>H: InsertionOutcome
    H->>LC: finish
```

Code: `GlobalShortcut.swift`, `AudioCapture.swift`, `SpeechRecognition.swift`, `Transcript.swift`, `TextInsertion.swift`, `InsertionClipboard.swift`, `DictationLifecycle.swift`

## Lifecycle states

`DictationLifecycle` is a struct. Every session state carries a `UUID`.

```mermaid
stateDiagram-v2
    [*] --> unavailable
    unavailable --> loading: beginLoading
    loading --> ready: finishLoading true
    loading --> unavailable: finishLoading false
    ready --> preparing: start
    unavailable --> preparing: start keepClip
    preparing --> recording: beginRecording
    preparing --> finishingCapture: beginFinishingCapture
    recording --> finishingCapture: beginFinishingCapture
    preparing --> transcribing: stopRecording
    recording --> transcribing: stopRecording
    finishingCapture --> transcribing: stopRecording
    transcribing --> cleaning: beginCleanup
    transcribing --> inserting: beginInsertion
    cleaning --> inserting: beginInsertion
    preparing --> cancelling: cancel
    recording --> cancelling: cancel
    finishingCapture --> cancelling: cancel
    transcribing --> cancelling: cancel
    cleaning --> cancelling: cancel
    inserting --> cancelling: cancel
    cancelling --> ready: finish (back to the starting state)
    inserting --> ready: finish (back to the starting state)
```

Guards: `beginLoading` needs `unavailable`; `finishLoading` needs `loading`; `start` needs `ready`, or `unavailable` for purpose `.keepClip`, and stores that as the return state. The others need the matching id and a shown source state, else return false. `cancel` works in the six session states and records `.discarded` or `.quitting`. `finish(id)` works from any session state with that id and restores the return state.

Two states are there for a host app. `cleaning` is an optional step between transcription and insertion, for a host that wants to process the text first; nothing in this repository enters it. `start(.keepClip)` lets a host record before any speech model is loaded.

Late results are rejected by id and state. After `cancel` the state is `cancelling(id)`, so every `begin*` and `stopRecording` call returns false. `start` returns nil until `finish(id)` runs with that id. A caller must drain cancelled work before a new session starts.

Code: `DictationLifecycle.swift`, `DeliveryDecision.swift`, `StreamingTests.swift`

## Starting a dictation: gestures

`GlobalShortcut` feeds events to `ActivationGesture`. The default is Control+Option+Space as a hold, plus mouse button 2 (middle) as `holdAndDoubleClick`. Behaviours are `hold` and `toggle`, and for mouse also `holdAndDoubleClick`. Mouse buttons must be 2 to 31.

A chord needs a key code outside 53 to 63 (Escape and modifiers) and Control, Option or Command, or an F1 to F20 key. Command alone or with Shift is refused for some key codes.

For double-click, the deadline is the press time plus `NSEvent.doubleClickInterval`; the code has no fixed number. A release before the deadline waits out the remainder. A second press at or before it latches hands-free mode; a later one finishes. In hands-free mode the next press finishes. Escape (key code 53) calls `onCancel`. Lifting a modifier first ends a held recording.

Swallowed: the gesture's own repeats, releases and drags, and a press refused for secure input with its drags and release. Events stamped `syntheticEventUserData` pass through, as does a latched key typed without its modifiers. A disabled tap cancels the owned capture. `GlobalShortcut` does not use `MiddleMouseGesture` or `HoldGesture`, only the `MiddleMouseGesture.Mode` type.

Code: `ActivationConfiguration.swift`, `ActivationGesture.swift`, `GlobalShortcut.swift`, `MiddleMouseGesture.swift`

## Paste safety, check by check

Each failure returns `.manual(reason)` with the `InsertionFallbackReason` named, and nothing is pasted.

Choosing the destination (`FocusSnapshot.capture`):

1. Accessibility not trusted: `accessibilityUnavailable`.
2. Secure input blocks the app: `secureInput`.
3. Task cancelled, or no usable app in front (the host app itself does not count): `noDestination`.
4. No interaction guard: `editorCannotBeTracked`. Input since the baseline: `interactionChanged`.
5. No focused element: `editorUnavailable`. Not a text field, text area or combo box, or disabled: `editorNotEditable`. Secure text subrole: `secureInput`. Unreadable subrole, or a text field without subrole support: `editorSecurityUnknown`. Bad selection range: `invalidSelection`. Unreadable text and no settable value or selection: `editorNotEditable`.
6. Validation runs once here. Its reasons: `accessibilityUnavailable`, `secureInput`, `applicationChanged`, `interactionChanged`, `editorChanged`, `editorNotEditable`, `textChanged`, `selectionChanged`.

Focus return: only `noDestination`, or `editorUnavailable` while the starting app is in front, with no input since, lets `FocusOrigin.bringBack` raise the remembered window (up to 20 times 50 ms). Capture then retries up to four times, 120 ms apart. Every other reason stays manual.

Terminal exception: bundle `com.googlecode.iterm2` or `com.apple.Terminal` with role `AXTextArea`. Text, selection and editability are not checked; validation requires the same focused element, still a terminal. The paste cannot be confirmed, so the outcome is `unverified(opaqueEditor)`. Text fields in those apps keep the normal checks.

Inserting (`TextInsertion.insert`):

7. Claim the destination once: `alreadyAttempted`.
8. Validate.
9. Clipboard read by the helper: `clipboardRecoveryPending`, `clipboardHelperUnavailable`, `clipboardReadTimedOut` (2 s), `clipboardTooLarge` (32 MiB), `clipboardUnreadable` (one retry), `clipboardChanged`.
10. Validate again. Build the Command+V events: `eventUnavailable`. Write the text: `clipboardChanged`, `clipboardWriteFailed`, `clipboardRestoreFailed`.
11. Final validation (reasons below), the clipboard change count (`clipboardChanged`) and cancellation (`interactionChanged`). On failure the clipboard is restored.
12. Post Command+V to the target process, with no suspension after the last check.
13. Poll up to 30 times at 40 ms for the expected text. No match gives `unverified(opaqueEditor)` or `unverified(pasteUnconfirmed)`.
14. Restore the clipboard only if its change count is still the one this transaction wrote, so a newer user copy is kept. A failed restore gives `unverified(clipboardRestoreFailed)`; the copy waits for `retryClipboardRestoration` or `dismissClipboardRecovery`.

Code: `TextInsertion.swift`, `InsertionTargetPolicy.swift`, `InsertionClipboard.swift`, `ClipboardSnapshotReader.swift`, `LocalFlowClipboard.swift`

## Secure input

`SecureInput.current()` returns `.off` unless `IsSecureEventInputEnabled()` is true. Otherwise it reads `kCGSSessionSecureInputPID` from the session dictionary. No usable holder gives `.heldElsewhere(name: nil)`. A non-regular app gives `.heldElsewhere(name:)`. A regular app gives `.heldByApp`.

`blocks(destination:)` is false for `.off`, true only for the holder for `.heldByApp`, and true for every destination for `.heldElsewhere`. A refused start calls `onSecureInputRefusal`. While any app holds it, macOS hides key presses from the tap, so only a mouse button can start.

Code: `TextInsertion.swift`, `SecureInput.swift`, `GlobalShortcut.swift`

## Audio capture

`AudioCapture` is an actor with one session at a time. `AudioInputSelection` holds an optional device UID and a one-based channel or automatic. No UID means the system default at start. A missing named device is an error.

`BoundMicrophone` opens one input-only AUHAL unit per session at the hardware rate. `LiveAudioConverter` picks a channel (the loudest when automatic) and converts to 16 kHz mono. `LiveAudioBuffer` stops at 300 seconds (4,800,000 samples).

On stop, the actor keeps 0.150 s of tail audio and waits up to 0.450 s more. The physical release time is diagnostic only.

A watchdog runs every 500 ms. A configuration change ends a recording only if the device is gone, no longer bound, silent for 3 s, or changed in rate or channel count. If it is alive, bound, running and unchanged, the notice is ignored.

Code: `AudioInput.swift`, `BoundMicrophone.swift`, `AudioCapture.swift`, `CaptureStopResult.swift`, `LiveAudioBuffer.swift`

## Speech recognition

`SpeechEngine` is `nemotron` (Streaming, English only) or `whisper`. The `SpeechRecognition` actor holds WhisperKit, `StreamingNemotronAsrManager` and an `AsrManager` for Parakeet Ultra. Each is a `LoadedModel` with a readiness state; one failing does not stop the others.

`load` verifies hashes and never downloads. Whisper is skipped when `only` is `.nemotron` and `includeLanguageModel` is false or its files are absent. Streaming is skipped when `only` is `.whisper`. Parakeet Ultra loads only for the streaming engine with the `parakeetUltra` setting. `load` throws if neither Whisper nor streaming is ready.

`transcribeLive` polls the buffer. Streaming polls every 40 ms and reports partial text. Whisper decodes at most once per second of new audio; `StreamingTranscript` commits only a repeated prefix with 0.8 s of audio after it. Both flush on release. `transcribeFinal` decodes the whole clip with Parakeet Ultra. `DictationText.choose` takes the final text, else live text, else the text shown while listening, else `noSpeech`.

`detectSpokenLanguage` asks Whisper about the first 30 seconds and returns nil without Whisper. `transcribeTimed` returns `[TimedSpeech]`: start, end, text, optional word or token pieces with start times, and a language code. Streaming reports `en`.

Code: `Transcript.swift`, `SpeechRecognition.swift`, `StreamingTranscript.swift`, `SpokenLanguage.swift`

## Model store

The manifest is `models.json` in the Kit bundle: `version` (must be 2), model name strings, and `files` with `path`, `url`, `bytes` and `sha256`. It lists the three speech models. A host app can add components and files of its own with `ModelStore(root:adding:components:)`; they pass the same checks.

A file needs a relative path with no `..` under a component folder, an https URL on `huggingface.co`, positive bytes and a 64-digit hex hash; one bad file rejects the manifest. 

`filesPresent` checks sizes only. `verify` checks size and SHA-256 and throws `RepairRequired`. `install` hashes first, checks free space (needed plus 128 MiB) and downloads only missing files. A file is kept only on HTTP 200 with a matching hash.

The default root is `LocalFlow/Models` in Application Support. `ModelLocation` stores a folder bookmark, accepts only a regular folder, and never falls back to another folder.

Code: `ModelStore.swift`, `ModelLocation.swift`, `models.json`

## What a host app must provide

- **Permissions.** Accessibility, checked with `AXIsProcessTrusted` before the taps start and at every destination check. Microphone access for capture; not requested by the code.
- **Helper.** An executable at `Contents/Helpers/LocalFlowClipboard` in the app bundle, or paste fails with `clipboardHelperUnavailable`.
- **UserDefaults.** Only `SpeechModelSelection` uses keys: `speechEngine`, `finalTextModel`, `speechPreset`.
- **Threading.** `GlobalShortcut`, `TextInsertion` and `SecureInput.current()` are `@MainActor`, and the tap uses the main run loop. `AudioCapture`, `SpeechRecognition`, `FocusSnapshot` and `FocusOrigin` are actors. The audio buffer and converter use locks. `ModelStore.verify` blocks while hashing.
- **Models.** Run `ModelStore.install` before `SpeechRecognition.load`.

Code: `GlobalShortcut.swift`, `TextInsertion.swift`, `InsertionClipboard.swift`, `ModelPlan.swift`, `AudioCapture.swift`, `SpeechRecognition.swift`, `LiveAudioBuffer.swift`, `ModelStore.swift`
