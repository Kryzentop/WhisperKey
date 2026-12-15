<div align="center">
  <img src="./assets/banner.png" alt="WhisperKey banner" width="100%" />
</div>
<p align="center">
  <a href="https://github.com/Kryzentop/WhisperKey/actions/workflows/ci.yml"><img src="https://github.com/Kryzentop/WhisperKey/actions/workflows/ci.yml/badge.svg" alt="WhisperKey CI" /></a>
</p>

<div align="center">
  <a href="https://github.com/Kryzentop/WhisperKey/releases/latest"><img src="https://img.shields.io/badge/Download-v1.0.0%20(macOS%20Apple%20Silicon)-238636?style=for-the-badge&logo=apple&logoColor=white" alt="Download WhisperKey v1.0.0" /></a>
</div>

### Install via Homebrew

```bash
brew tap Kryzentop/tap
brew install --cask --no-quarantine whisperkey
```


# WhisperKey

**100% local, privacy-first voice-to-text for macOS.**  
Press `⌥ Space`, speak, and watch your words land directly in the active app — zero cloud APIs, zero telemetry, zero subscriptions.

An open-source native Swift 6 alternative to Superwhisper and Wispr Flow.

---

## Highlights

- **100% On-Device by Design** — Uses Apple's on-device `SFSpeechRecognizer` (`requiresOnDeviceRecognition = true`) out of the box, or plugs cleanly into local [`whisper.cpp`](https://github.com/ggml-org/whisper.cpp) (`whisper-cli`) with any GGML model.
- **Global Hotkey (`⌥ Space`)** — Registered via Carbon (`RegisterEventHotKey`) + modifier monitoring. Supports both **Toggle** and **Push-to-Talk** modes, plus `Esc` to cancel mid-sentence.
- **Floating Frosted HUD** — Non-activating Liquid-Glass `NSPanel` positioned cleanly beneath the MacBook notch / menu bar with a 24-bar real-time RMS audio waveform and live partial transcript preview.
- **Instant Auto-Paste + Clipboard Restore** — Injects text directly into the focused app via `CGEvent` (`⌘V`) and optionally snapshots & restores your previous clipboard contents once pasted.
- **Menu-Bar Native** — Lightweight `LSUIElement` app with a clean SwiftUI popover, 25-entry persistent dictation history with 1-click copy, inline settings, and live permission indicators.
- **Zero Dependencies / No `.xcodeproj`** — Compiles in seconds directly from Swift 6 source via `swiftc`.

---

## Architecture

```text
WhisperKey/
├── Sources/
│   ├── WhisperKeyApp.swift     # @main entry, AppController, NSStatusItem & popover
│   ├── AudioTranscriber.swift  # AVAudioEngine RMS tap, Apple On-Device Speech & whisper.cpp CLI
│   ├── HotkeyManager.swift     # Carbon RegisterEventHotKey + NSEvent flags/Esc monitors
│   ├── HUDPanel.swift          # Non-activating frosted NSPanel, live waveform & transcript HUD
│   ├── TextInjector.swift      # NSPasteboard snapshot/restore & CGEvent Cmd+V injection
│   ├── SettingsStore.swift     # @Observable UserDefaults settings & 25-item history store
│   └── PopoverView.swift       # Native SwiftUI menu-bar popover (Dictate & Settings tabs)
├── Resources/
│   └── Info.plist              # LSUIElement bundle metadata & privacy usage strings
├── build.sh                    # Single-command swiftc build, bundle & ad-hoc codesign script
└── LICENSE                     # MIT
```

---

## Requirements

- **macOS 14.0+** (Apple Silicon or Intel)
- **Xcode Command Line Tools** (`swiftc` with Swift 6 support)
- Optional: `whisper-cli` + a GGML model if using the `whisper.cpp` backend

---

## Build & Install

```zsh
git clone https://github.com/kryzentop/WhisperKey.git
cd WhisperKey

# Build release bundle -> build/WhisperKey.app
zsh build.sh

# Build and install into ~/Applications/WhisperKey.app
zsh build.sh --install

# Build, install, and launch immediately
zsh build.sh --install --run
```

`build.sh` compiles all Swift sources with `-swift-version 6`, assembles `build/WhisperKey.app`, copies `Resources/Info.plist`, and ad-hoc signs the bundle (`codesign --force --deep --sign -`).

---

## macOS Permissions

WhisperKey is strictly local and requests only what macOS requires for dictation and pasting:

| Permission | Purpose | Where to Enable |
| --- | --- | --- |
| **Microphone** | Capture audio locally for live waveform & transcription | System Settings → Privacy & Security → Microphone |
| **Speech Recognition** | On-device `SFSpeechRecognizer` backend | System Settings → Privacy & Security → Speech Recognition |
| **Accessibility** *(optional)* | Auto-paste (`⌘V`) into the focused app | System Settings → Privacy & Security → Accessibility |

> If Accessibility is not granted, WhisperKey still transcribes and copies the result to your clipboard automatically.

> **On-Device Language Models:** For Apple On-Device mode, ensure Dictation is enabled for your target language (`EN` / `FR`) in **System Settings → Keyboard → Dictation** so macOS keeps the local offline speech pack installed. WhisperKey refuses to fall back to cloud recognition.

---

## Optional: `whisper.cpp` CLI Backend

Prefer OpenAI Whisper models running locally on Apple Silicon Metal?

```zsh
# 1. Install whisper-cpp via Homebrew
brew install whisper-cpp

# 2. Download a GGML model (e.g. base or large-v3-turbo)
mkdir -p "$HOME/Library/Application Support/WhisperKey/models"
curl -L -o "$HOME/Library/Application Support/WhisperKey/models/ggml-base.bin" \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin
```

Then open **WhisperKey → Settings → Transcription Engine**:
1. Switch backend to **whisper.cpp CLI**
2. Click **Auto-Detect** for `whisper-cli` (typically `/opt/homebrew/bin/whisper-cli`)
3. Browse to your `.bin` GGML model

Audio is captured at 16 kHz mono 16-bit PCM into a temporary WAV file, transcribed locally via `whisper-cli -m <model> -f <wav> -nt -np -l <lang>`, and deleted immediately after transcription.

---

## Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌥ Space` *(configurable)* | Start / stop dictation (Toggle) or hold while speaking (Push-to-Talk) |
| `Esc` | Cancel active recording without pasting |
| Left-click menu bar icon | Open WhisperKey popover & history |
| Right-click menu bar icon | Quick menu (Start/Stop, Copy Last Transcript, Quit) |

---

## License

MIT © 2026 Edgar / [Kryzentop](https://github.com/kryzentop)
