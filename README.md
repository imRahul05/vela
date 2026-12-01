# Vela

**Your MacBook notch, upgraded for AI workflows.**

Vela is a **`1.61 MB` DMG (`4.1 MB` installed)** native Swift 6 + SwiftUI macOS notch companion built for Apple Silicon. It auto-connects to **Claude Code**, **Antigravity**, **Codex**, **OpenCode**, **Cursor**, and custom JSON adapters, launches any installed browser, uses optional on-device **Apple Intelligence** (`FoundationModels`), and expands with **12 opt-in plugins** you can install or remove in one click with 0% CPU when off.

---

## Download & 1-Click Self-Updates

Download the latest **`Vela.dmg`** from [GitHub Releases](https://github.com/imRahul05/vela/releases/latest), drag **Vela.app** into **Applications**, and press **`⌥Space`** from anywhere. Future releases update in 1 click directly from the Notch with fail-closed `CryptoKit` SHA-256 verification.

---

## Core Features

* **Hardware-Matched Notch & Custom Shapes:** Anchors flush around the MacBook Pro camera notch with concave ears, switches between **Notch**, **Square**, and **Floating Pill**, supports live corner drag-to-resize + `Bot Motion: On / Still`, and moves to any connected external display in one click.
* **Parallel Multi-Agent Alerts & Approvals:** Tracks multiple concurrent chats independently across Claude Code (orange), Antigravity App/CLI/IDE (blue), Codex (green), OpenCode (amber), Cursor (purple), and any custom tool POSTing to `http://127.0.0.1:7878/event` — with interactive `Allow (⌘↩)` / `Deny (⌘⌫)` prompts right in the notch.
* **Full-Notch Liquid Battery Fill & Low-Battery Alert:** Event-driven `IOKit` power monitoring (0% polling) smoothly fills the entire collapsed notch left-to-right for 4.5s on charger plug-in (with `Fully Charged` / `Charging · Xm left`) and alerts once at `≤ 20%` / `≤ 10%` unplugged.
* **Zero-Config Agent Hooks:** Detects installed agents on first launch and wires their hooks automatically — no AI or manual setup. Upgrades add new hook events by themselves, keep your own hooks, back up the file first, and respect integrations you turn off. Claude Code subagents, parallel sessions and expired approvals are all handled.
* **Feels Native:** Trackpad haptics on expand, tab switch and Allow/Deny, a hover peek on the collapsed notch, Reduce Motion support, VoiceOver labels, per-agent turn timers, alert snooze and grouping, and the notch snaps back to your chosen display when it reconnects (Haptics and Hover Peek can be toggled).
* **Sleep & Low-Power Mode Aware:** Automatically pauses background PR/Meeting polling while the screen sleeps and doubles intervals in macOS Low Power Mode.
* **Multi-Browser Quick Hub & On-Device Apple Intelligence:** Dynamically discovers every installed browser, handles natural-language commands, and supports Direct Prompt Dispatch & Auto-Mode in the Ask tab.

---

## 12 Opt-In Plugins (0% CPU When Uninstalled)

Install or remove any plugin anytime from the Notch **`+`** button or **Menubar `✦` → Plugins**:

1. **Agent Handoff** — 1-click `Verify` / `Explain` / `Continue` context handoff between Antigravity, Claude Code, Codex, and OpenCode with secret redaction, live streaming output, and `Resume in Claude / Codex ↗`.
2. **Focus / Pomodoro Timer** — Ambient countdown in the collapsed Notch wing + compact `25m` / `5m` strip in Activity.
3. **Meeting Transcriber** — Passive, zero-ducking on-device transcription for Google Meet / Zoom / Teams with speaker diarization, 1-click **Apple Notes**, **Apple Reminders**, and **Send to Agent ↗**.
4. **GitHub PR & CI Watcher** — Live open/draft PR strip with automatic Notch `.error` alerts when CI checks fail.
5. **Local Dev Ports** — Inspect, open, or kill `localhost` dev servers in one click.
6. **Quick Scratchpad** — Persistent Markdown notes pinned right inside your notch.
7. **Smart Clipboard** — Privacy-first clipboard history with password-manager filtering and on-device Apple `Vision` OCR search inside copied screenshots.
8. **Mac & Dev Cleaner** — Finviz-style interactive Storage Heatmap covering safe caches and personal folders, safe Move-to-Trash, and on-device Q&A.
9. **Phone Companion** — Instant local Wi-Fi QR dashboard + \$0 5G push alerts via `ntfy.sh`, Telegram Bot, Tailscale, or an end-to-end **AES-256-GCM** encrypted Vercel relay.
10. **Active Browser Tab Peek** — Instant preview & switching for your active browser tab.
11. **Universal Dictation** — Press `⌥D` to dictate into any app with on-device speech recognition and optional AI polish.
12. **Now Playing** — Shows what's playing in any app or browser tab (YouTube, Spotify, Music…) as notch wings or a separate bubble, with a Liquid Glass card for play/pause, skip, seek and a switcher when several apps play at once.

---

## Build Locally

Requirements: macOS 26+ on Apple Silicon with Swift 6.2+ Command Line Tools (full Xcode not required).

```bash
swift run VelaSelfTest
./scripts/build-dmg.sh
open build/Vela.app
```
