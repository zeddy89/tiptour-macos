# TipTour Basalt

A macOS menu bar fork of [TipTour](https://github.com/milind-soni/tiptour-macos) with self-hosted voice control. The Mac transcribes speech, reads visible controls and delivers input. Basalt handles requests that need a model. This fork has a separate app identity and omits upstream telemetry, automatic updates and automatic login registration.

## Get started

Build from this branch using the instructions below. The upstream DMG does not contain Basalt support. On a Mac with Apple silicon and macOS 14.2 or later, open the built app and choose **Basalt** under **Settings → Voice**. Enter the HTTPS server URL and the loaded model ID, then click **Test and save**. This sends a sample request with fictitious controls and reports the time it took. The server must accept OpenAI-compatible chat completions without an API key and support disabled reasoning. The endpoint and model are stored in the app’s macOS preferences.

Allow Microphone, Accessibility, Screen Recording and the screen content check. When TipTour detects a new Screen Recording grant, choose **Restart Now** to reopen this copy at the permissions step. If you choose **Later** and the grant is still pending, use **Restart** beside Screen Recording. Click **Finish setup**.

## Try it

Press **Control + Option** in another app. Pause after a command or press the shortcut again to submit. With **Live transcription** enabled, wait for “Listening” and speak in English. Parakeet shows partial words as you speak. Start a correction to cancel a pending decision. Actions already delivered to an app cannot be undone this way. Press **Escape** or say “Stop listening” to end the session. Live sessions end after 30 seconds without a completed command.

| Say | What happens |
| --- | --- |
| “Where is Export?” | Points to the matching visible control |
| “Click Save” | Uses an exact unique label locally when possible |
| “Open Notes” | Launches an app by its installed name |
| “Scroll down” | Scrolls the active app |
| “Type Hello from my Mac” | Enters the transcript after “Type” into the focused field |

**Auto-click** and **Allow desktop actions** must both be on for input. Turn off Auto-click to try pointing first. This build processes one command per turn. With **Keep listening** enabled you can give another command immediately. Basalt remembers the last result during the live session. It does not plan multi-step tasks or speak replies.

### Live settings

**Settings → Voice** shows the last live turn’s estimated speech pause, time waiting for screen data, model request time and action time including target checks. The server timing includes the network. Exact local matches skip inference. **Fast cursor** shortens pointer travel and the delay before a click. Turn off **Live transcription** to use the original recorder with Whisper Tiny or another downloaded model. In this mode the microphone closes during inference.

### What leaves the Mac

When Basalt needs to choose a control, it gets the transcript and up to 160 labeled controls with detection sources and positions. Live mode also includes the app and window title, focused role, selection length, cursor position, recent screen change bounds and last action result. Screen labels and window titles can include private text. Basalt does not request selected text from Accessibility. Audio and internal target IDs stay on the Mac.

Screen analysis runs locally. A live session samples the display under the cursor, reuses detections on unchanged frames and clears session context on stop. Images are off by default. To use a vision-capable model, enable **Remote Screenshots** in Privacy and **Send a crop near the cursor for visual requests** in Voice. Move the pointer near the relevant controls and ask “Show me the blue icon.” Icon and color requests can include one JPEG cropped around the pointer, at most 704 pixels on its longer side. Other requests use text only.

A reply must identify an offered control. The app checks the active application and refreshes the target before acting. There is no automatic fallback to a third-party provider.

## Other voice providers

### Quick voice controls

Press **Control + Option**, say “Click Save” or “Right-click Downloads,” and pause briefly. Press the shortcut again to send immediately. TipTour scans the display under your pointer while you speak, checks that the chosen control is still in place, and performs one action. With **Auto-click** off, it points instead. Escape cancels.

- **JEV** uses [TypeSafe](https://console.typesafe.ai) (`jev-latest`) or [OpenRouter](https://openrouter.ai/settings/keys) (`typesafe/jev-1.14`). Select the service and save its API key in Keychain. Existing TypeSafe keys work.
- **ChatGPT** uses an existing ChatGPT plan through the [Codex CLI](https://developers.openai.com/codex/cli/). Install the latest CLI with Homebrew or npm, run `codex login` in Terminal, choose **Sign in with ChatGPT**, then click **Check sign-in**. Plan limits apply. TipTour asks Codex for a single control and action. TipTour handles desktop input.

Both options transcribe locally with Whisper Tiny or your selected speech model. The bundled Core ML YOLO detector and Apple OCR run automatically during the request. The selected service receives the transcript, detected screen labels and positions. Audio and screen images stay on the Mac. These providers show the result in the popup.

### Spoken conversations

Choose [OpenAI](https://platform.openai.com/api-keys) or [Gemini](https://aistudio.google.com/apikey) for spoken replies. Save your own API key in Keychain with access to [GPT-Realtime-2.1](https://developers.openai.com/api/docs/models/gpt-realtime-2.1) or [Gemini 4 Live](https://aistudio.google.com/docs/models/gemini-4-live).

| Speech input | First press of ⌃⌥ | Second press of ⌃⌥ |
| --- | --- | --- |
| Direct audio (default) | Start a live conversation with your provider | End the conversation |
| On-device speech | Record one request on your Mac | Transcribe locally and send the text for a spoken reply |

Choose **Whisper Tiny** in **Settings → Voice → Speech input** for built-in transcription. For a larger model, select **Parakeet v3**, **Whisper Large v3 Turbo**, or another model and click **Download**. TipTour verifies each download before use. You can remove downloaded models from the same menu. Press **Escape** to discard a recording.

Local transcription works offline. Provider decisions and spoken replies require an internet connection.

<p align="center">
  <img src="docs/menu.png" alt="TipTour voice menu, model shortcut, Auto-click and Remote Screenshots" width="342" />
</p>

## Desktop controls and privacy

- **Control + Shift** lets you paint over a region to focus a request.
- **Auto-click** lets TipTour perform one desktop action per spoken turn. Turn it off to have TipTour point while you click. Turn off **Allow desktop actions** to block desktop input.
- **Remote Screenshots** allows visual context for Gemini or OpenAI and gates optional Basalt crops. Turn it off to keep screen images local. App names, accessibility labels, selected text, focus context and tool results can still be shared.
- In conversations, direct audio streams microphone audio to the provider. With an on-device model, TipTour transcribes a temporary WAV locally and deletes it after transcription or cancellation. The provider receives the transcript and enabled context. Both options use the selected provider for replies. Provider API charges may apply.

## Build and test

Requires macOS 14.2+, Xcode, CMake and [Rust via rustup](https://rustup.rs/) with Cargo. Tested with Rust 1.97.1. For universal builds, install both Rust targets with `rustup target add aarch64-apple-darwin x86_64-apple-darwin`.

### Keep permissions across local builds

Debug and Release use the same bundle ID and Apple Development signing configuration. On a new checkout, create `Signing.local.xcconfig` beside the Xcode project. Set the team that owns your Apple Development certificate. Git ignores this file.

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
TIPTOUR_REQUIRE_STABLE_SIGNING = YES
```

Build normally in Xcode or use the command below. The guard stops a build that would silently switch to ad hoc signing. Keep the same app identity when replacing your local copy. Switching from Sign to Run Locally may require granting permissions once more. Before installing an update you can check both signatures with `scripts/verify-signing.sh /path/to/previous.app /path/to/new.app`. See [Apple’s explanation of designated requirements](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements).

### Build commands

Use Swift 6.2 or newer. The local RealtimeSpeech package pins [FluidAudio](https://github.com/FluidInference/FluidAudio) 0.18.7. The build caches and verifies the 160 ms [Parakeet EOU model](https://huggingface.co/FluidInference/parakeet-realtime-eou-120m-coreml) (220 MiB) and bundles it for offline recognition.

Xcode fetches and verifies the pinned [CUA Rust driver 0.76.3](https://github.com/trycua/cua/releases/tag/cua-driver-rs-v0.76.3) source on the first build. It also builds [transcribe.cpp](https://github.com/anomalyco/transcribe.cpp) and downloads the pinned [Whisper Tiny weights](https://huggingface.co/handy-computer/whisper-tiny-gguf) (46 MB) to the ignored cache in `.build/speech`. The build verifies their SHA-256 checksum before bundling them in TipTour.app. You can also build from the terminal.

```sh
xcodebuild -project tiptour-macos.xcodeproj -scheme tiptour-macos -configuration Debug build
scripts/test-voice.sh
DYLD_LIBRARY_PATH=/usr/lib/swift cargo test --locked --manifest-path RustDriver/Cargo.toml
```

For an end-to-end local test, run `scripts/test-local-speech.sh /path/to/Build/Products/Debug` after building. It synthesizes a request and checks the bundled model against the compiled speech engine. The voice tests run without credentials, microphone capture, or an app launch. Build once before running Cargo tests so the pinned CUA source is available. Rebuilding with another signing identity may require granting macOS permissions again.

See the [source layout](docs/source-layout.md), [local harness](docs/tiptour-agent-contract.md), [license](LICENSE), [CUA notices](TipTour/CUA-LICENSE.txt), and [speech licenses](TipTour/SPEECH-LICENSE.txt).


Run `scripts/test-streaming.sh` to exercise partial transcripts, multiple turns and the idle cutoff with synthesized English speech. After a Release build, run `scripts/test-live-basalt.sh /path/to/Build/Products/Release https://inference.example.com model-id` to check the bundled Parakeet model, three mock Print requests and two synthetic color choices on a vision-capable server. The reported pause is measured in audio samples. Timing excludes actual screen analysis and input delivery.

For a Whisper fallback test, run `scripts/test-basalt.sh /path/to/Build/Products/Release https://inference.example.com model-id`. It synthesizes speech, transcribes it with the bundled model, and checks the server’s response against mock controls three times. It does not capture the screen or execute actions.
