# Vela

**Your MacBook notch, upgraded for AI workflows.**

Vela is a **`1.7 MB` DMG (`4.6 MB` installed)** native Swift 6 + SwiftUI macOS notch companion built for Apple Silicon. It auto-connects to **Claude Code**, **Antigravity**, **Codex**, **OpenCode**, **Cursor**, and custom JSON adapters, launches any installed browser, uses optional on-device **Apple Intelligence** (`FoundationModels`), and expands with **13 opt-in plugins** you can install or remove in one click with 0% CPU when off.

---

## Download & 1-Click Self-Updates

Download the latest **`Vela.dmg`** from [GitHub Releases](https://github.com/imRahul05/vela/releases/latest), drag **Vela.app** into **Applications**, and press **`⌃⌥Space`** from anywhere. Requires macOS 26 or later on Apple Silicon. Future releases update in 1 click directly from the Notch with fail-closed `CryptoKit` SHA-256 verification.

**What's new:** see the [Changelog](CHANGELOG.md).

**Shortcuts:** `⌃⌥Space` opens the hub · `⌃⌥,` opens Setup · `⌥D` dictates into any app (with the Universal Dictation plugin).

---

## First launch (one-time)

Vela is open source and **ad-hoc signed, not notarized by Apple yet** (that needs a paid Apple Developer ID). Because of that, the first time you open it macOS Gatekeeper shows **"Vela.app" Not Opened** with *Done* and *Move to Bin*. The app is not damaged; macOS simply cannot verify an unregistered developer. You only do this once:

1. Click **Done** (do **not** click Move to Bin).
2. Open **System Settings > Privacy & Security**.
3. Scroll down to **"Vela" was blocked to protect your Mac** and click **Open Anyway**.
4. Confirm with your password or Touch ID. Vela opens now and every time after.

Prefer Terminal? After dragging Vela to Applications, run:

```bash
xattr -dr com.apple.quarantine /Applications/Vela.app && open /Applications/Vela.app
```

The mounted DMG shows the same steps. You can read every line of the code and build it yourself (see [Build Locally](#build-locally)).

---

## Core Features

* **Hardware-Matched Notch & Custom Shapes:** Anchors flush around the MacBook Pro camera notch with concave ears, switches between **Notch**, **Square**, and **Floating Pill**, supports live corner drag-to-resize, and moves to any connected external display in one click.
* **Parallel Multi-Agent Alerts & Approvals:** Tracks multiple concurrent chats independently across Claude Code (orange), Antigravity App/CLI/IDE (blue), Codex (green), OpenCode (amber), Cursor (purple), and any custom tool POSTing to `http://127.0.0.1:7878/event` — with interactive `Allow (⌘↩)` / `Deny (⌘⌫)` prompts right in the notch.
* **Full-Notch Liquid Battery Fill & Low-Battery Alert:** Event-driven `IOKit` power monitoring (0% polling) smoothly fills the entire collapsed notch left-to-right for 4.5s on charger plug-in (with `Fully Charged` / `Charging · Xm left`) and alerts once at `≤ 20%` / `≤ 10%` unplugged.
* **Zero-Config Agent Hooks:** Detects installed agents on first launch and wires their hooks automatically — no AI or manual setup. Upgrades add new hook events by themselves, keep your own hooks, back up the file first, and respect integrations you turn off. Claude Code subagents, parallel sessions and expired approvals are all handled.
* **Feels Native:** Trackpad haptics on expand, tab switch and Allow/Deny, hover to open the notch (or peek / off), Reduce Motion support, VoiceOver labels, per-agent turn timers, alert snooze and grouping, and the notch snaps back to your chosen display when it reconnects (Haptics and On Hover can be changed).
* **Sleep & Low-Power Mode Aware:** Automatically pauses background PR/Meeting polling while the screen sleeps and doubles intervals in macOS Low Power Mode.
* **Multi-Browser Quick Hub & On-Device Apple Intelligence:** Dynamically discovers every installed browser (with an optional Active Tab Peek), handles natural-language commands, and supports Direct Prompt Dispatch & Auto-Mode in the Ask tab.

---

## 13 Opt-In Plugins (0% CPU When Uninstalled)

Install or remove any plugin anytime from the Notch **`+`** button or **Menubar `✦` → Plugins**:

1. **Agent Handoff** — 1-click `Verify` / `Explain` / `Continue` context handoff between Antigravity, Claude Code, Codex, and OpenCode with secret redaction, live streaming output, and `Resume in Claude / Codex ↗`.
2. **Focus / Pomodoro Timer** — Ambient countdown in the collapsed Notch wing + compact `25m` / `5m` strip in Activity.
3. **Meeting Transcriber** — Passive, zero-ducking on-device transcription for Google Meet / Zoom / Teams, with 1-click **Apple Notes**, **Apple Reminders**, and **Send to Agent ↗**.
4. **Speaker Diarization** — Splits remote meeting voices into Speaker 1, 2, 3 on-device (MFCC speaker embeddings, 0 KB download; optional ~15 MB neural model), lets you click a label to name the speaker, and re-clusters at the end so labels stay consistent. See [Speaker separation](#speaker-separation).
5. **GitHub PR & CI Watcher** — Live open/draft PR strip with automatic Notch `.error` alerts when CI checks fail.
6. **Local Dev Ports** — Inspect, open, or kill `localhost` dev servers in one click.
7. **Voice Scratchpad** — Jot or dictate prompts right in the notch, pin them, and copy them to any agent in one click.
8. **Smart Clipboard** — Privacy-first clipboard history with password-manager filtering and on-device Apple `Vision` OCR search inside copied screenshots.
9. **Mac & Dev Cleaner** — Finviz-style interactive Storage Heatmap covering safe caches and personal folders, safe Move-to-Trash, and on-device Q&A.
10. **Phone Companion** — Instant local Wi-Fi QR dashboard + \$0 5G push alerts via `ntfy.sh`, Telegram Bot, Tailscale, or an end-to-end **AES-256-GCM** encrypted Vercel relay.
11. **Universal Dictation** — Press `⌥D` to dictate into any app with on-device speech recognition and optional AI polish.
12. **Now Playing** — Shows what's playing in any app or browser tab (YouTube, Spotify, Music…) as notch wings or a separate bubble, with a Liquid Glass card for play/pause, skip, seek and a switcher when several apps play at once.
13. **System Stats** — Live CPU (per-core, top processes), GPU, memory pressure, disk, network, temperatures, fans, battery health and Bluetooth device batteries as compact sparkline cards in a **Stats** tab, with an optional collapsed-notch indicator and rate-limited alerts. Samples only while visible; public IP lookup is opt-in.

### Speaker separation

With the Speaker Diarization plugin installed, the remote side of a call (system audio) is split into **Speaker 1, 2, 3...**:

- **Built in (no download):** each spoken turn is turned into an 80-number voice embedding (log-mel to MFCC plus deltas, mean and standard deviation over speech frames) with Accelerate, then clustered online with cosine similarity. Turns under about 1.2 s ("yeah") inherit the previous speaker, at most 8 speakers are kept, and when you stop recording the whole meeting is re-clustered so earlier lines are relabelled consistently. Everything runs on a background queue with bounded memory.
- **Better accuracy, opt-in:** menu bar, **Better speaker separation (downloads ~15 MB, on-device)**. This downloads the Apache-2.0 [CAM++ speaker model](https://huggingface.co/aufklarer/CamPlusPlus-Speaker-CoreML) (CoreML conversion of Alibaba DAMO's 3D-Speaker CAM++), pinned to one revision and verified by SHA-256, into `~/Library/Application Support/Vela/models/`. You can also drop your own CoreML `.mlmodelc`/`.mlpackage` with a `[1, 500, 80]` log-mel input and a vector output in that folder; it is used when the option is on. If a model is missing or fails to load, Vela falls back to the built-in embedding.
- **Naming:** click a remote label in the Meetings tab to type a name or choose a calendar attendee. It applies to all lines of that speaker and is saved in the note. With exactly one other attendee on the event, Vela suggests that name. Exported notes use your full name for "You"; the live view keeps "You".
- **Limitation:** the microphone stream is always "You". Several people sharing one microphone in the same room are not separated, and heavily overlapping speech is attributed to whoever dominates the turn.

---

## Build Locally

Requirements: macOS 26+ on Apple Silicon with Swift 6.2+ Command Line Tools (full Xcode not required).

```bash
swift run VelaSelfTest
./scripts/build-dmg.sh
open build/Vela.app
```


### Maintainers: stable code signing

Vela is not notarized, and an ad-hoc signature changes on every build. macOS ties Microphone, System Audio Recording, Calendar and Screen Recording grants to the app's code requirement, so after each update it forgets them and asks again. Signing every build with the same certificate keeps the requirement stable, so grants survive updates.

- Locally: run `./scripts/create-local-signing-cert.sh` once. It creates a self-signed "Vela Local Signing" certificate in your login keychain, and `./scripts/build-app.sh` uses it automatically. You can also set `VELA_SIGN_IDENTITY` to any identity name.
- Releases: add the repository secrets `VELA_SIGN_P12_BASE64` (base64 of the exported `.p12`) and `VELA_SIGN_P12_PASSWORD`. When both exist, `release.yml` imports the certificate into a temporary keychain and signs with it; otherwise the build stays ad-hoc.

Switching from ad-hoc to a stable identity resets grants once; they persist from then on.


---

## Questions, bugs & ideas

- **Questions and ideas:** [GitHub Discussions](https://github.com/imRahul05/vela/discussions)
- **Bugs and feature requests:** [open an issue](https://github.com/imRahul05/vela/issues/new/choose)
- **Security problems:** please report privately, see [SECURITY.md](SECURITY.md)

## Contributing

Pull requests are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) first. It covers the setup, how the project is laid out, and the few rules that keep Vela small.

## License

Vela is source-available, not open source. You can use the official releases, read the code, and send contributions, but you can't redistribute or rebrand it. See [LICENSE](LICENSE) for the details.
