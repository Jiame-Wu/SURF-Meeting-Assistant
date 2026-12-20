# SURF Meeting Assistant

SURF turns English meeting audio into live captions and drafts answers from documents the user selects. It keeps the spoken answer separate from the supporting notes so the user can check a claim before speaking. The application never speaks on the user's behalf.

**macOS** · SwiftUI, ScreenCaptureKit, PDFKit &nbsp; | &nbsp; **Windows** · Electron, Web Audio, PDF.js

## A question from the offline demo

> **Does the smoothing filter improve accuracy?**
>
> We only tested how much the readings fluctuate. In a short bench test, a five-sample moving average reduced the standard deviation from 0.6 to 0.3 degrees Celsius. That tells us the readings were steadier. We did not compare them with a calibrated thermometer, so we cannot say whether they were closer to the true temperature.

The [fictional bench notes](windows/resources/paper.txt) give the measurements. A [separate reference](windows/resources/literature.md) explains why a stable reading can still be biased. This example illustrates how a draft can report a result and acknowledge what the experiment leaves open.

After launching the app, choose **查看 SURF 离线演示** (View offline demo). The example is scripted and runs without an API key or audio capture. The interface uses Chinese controls and English captions. This public edition of v1.3.0 includes synthetic examples in place of the original research materials.

## How it works

1. **Capture speech.** On macOS, choose Zoom audio or system audio. Windows captures system playback. The app converts audio to 24 kHz mono PCM and keeps a short buffer before speech starts to preserve the first syllable.
2. **Keep the transcript in order.** Transcription results can arrive out of order. The app tracks each segment by ID, presents completed segments in sequence and skips failed ones.
3. **Select evidence.** Import text-based PDFs, TXT or Markdown files. Mark each as your own work or a reference. Only enabled documents enter the answer request. Switching materials separates new requests from earlier discussion.
4. **Review the draft.** The app streams a proposed answer and displays source notes separately. It also supports interview practice and retelling a passage in English or Chinese. Users can copy answers or export the session.

| Implementation | macOS | Windows |
| --- | --- | --- |
| Audio and transcript logic | [Core.swift](macos/source/Core.swift) | [core.js](windows/core.js) · [audio worklet](windows/audio-worklet.js) |
| Capture and response handling | [Main.swift](macos/source/Main.swift) | [engine.cjs](windows/engine.cjs) · [transport.cjs](windows/transport.cjs) |
| Document selection and attribution | [Materials.swift](macos/source/Materials.swift) | [materials.cjs](windows/materials.cjs) |
| Tests | [Core](macos/source/Tests.swift) · [Audio](macos/source/AudioTests.swift) | [Node.js test suite](windows/tests) |

## Run from source

### Windows 10 or 11, x64

Use Node.js 22.12+ and pnpm. From the repository root, run

```sh
cd windows
pnpm install --frozen-lockfile
pnpm test
pnpm exec electron .
```

To build an installer in `windows/dist/`, run `pnpm run build:win`. The [bundled PDF.js files](windows/resources/pdfjs) include their license, character maps and standard fonts.

### macOS 14 or later, Apple silicon

Install Xcode Command Line Tools. From the repository root, run

```sh
zsh macos/source/test.sh
zsh macos/source/build.sh
open "macos/SURF Meeting Assistant.app"
```

## Live use and privacy

Obtain consent from everyone involved before capturing audio. System playback may include sound from other apps. For live use, enter your own OpenAI API key in **设置** (Settings). Try a typed question first. Model availability depends on your account and API usage may incur charges.

The app sends audio to OpenAI for transcription. Answer requests include the question, recent context and selected document text. Imported documents persist locally in an unencrypted library. Treat drafts and source notes as suggestions, and check them against the original material before sharing.
