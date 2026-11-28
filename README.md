# Vela

**Your MacBook notch, upgraded for AI workflows.**

Vela is a ~1.5 MB native Swift 6 + SwiftUI macOS notch companion built for Apple Silicon. It auto-connects to **Claude Code**, **Antigravity**, **Codex**, **Cursor**, and custom JSON adapters, launches any installed browser, uses optional on-device **Apple Intelligence** (`FoundationModels`), and expands with opt-in plugins you can install or remove in one click.

---

## Download

Download the latest **`Vela.dmg`** from [GitHub Releases](https://github.com/imRahul05/vela/releases/latest), drag **Vela.app** into **Applications**, and press **`⌃⌥Space`** from anywhere.

---

## Core Features

* **Hardware-Matched Notch & Multi-Monitor Support:** Anchors flush around the MacBook Pro camera notch (with left/right wings), never steals focus, and switches to any connected external display in one click.
* **Parallel Multi-Agent Alerts:** Tracks multiple concurrent chats independently across Claude Code (orange), Antigravity App/CLI/IDE (blue), Codex (green), Cursor (purple), and any custom tool POSTing to `http://127.0.0.1:7878/event`.
* **Zero-Config Auto-Integration:** Automatically detects Claude Code and Antigravity and merges hooks non-destructively while preserving your existing settings.
* **Multi-Browser Quick Hub:** Dynamically discovers every installed browser (Chrome, Brave, DuckDuckGo, Safari, Arc, etc.) for instant launching, `localhost` routing, and search.
* **Plug-In Thunder Border & Charge Progress:** Event-driven `IOKit` power monitoring (0% polling) fires a 4.5s electric bolt along the notch border on plug-in and shows a static percentage edge bar while expanded below 100%.
* **On-Device Apple Intelligence:** Summarizes noisy logs, handles natural-language notch commands, and answers storage questions privately on Apple Silicon (with deterministic fallbacks on Macs without it).

---

## Opt-In Plugins (0% CPU When Uninstalled)

Install or remove any plugin anytime from **Menubar `✦` → Plugins**:

1. **Smart Clipboard** — Privacy-first clipboard history with source-app icons, pinning, plain-text copy, automatic password-manager filtering, and on-device Apple `Vision` OCR search inside copied screenshots.
2. **Mac & Dev Cleaner** — Finviz-style interactive Storage Heatmap covering both safe caches and personal folders, plain-English safety guidance, Vela's own disk/RAM footprint, safe Move-to-Trash, and on-device Q&A with macOS Dictation.
3. **Phone Companion** — Instant local Wi-Fi QR dashboard + \$0 5G push alerts via `ntfy.sh`, Telegram Bot, Tailscale, or an end-to-end **AES-256-GCM** encrypted Vercel web companion (`web-companion/`).

---

## Build Locally

Requirements: macOS 26+ on Apple Silicon with Swift 6.2+ Command Line Tools (full Xcode not required).

```bash
swift run VelaSelfTest
./scripts/build-dmg.sh
open build/Vela.app
```
