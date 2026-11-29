# Hyperframes Composition Brief: Vela

## Objective
Create a 21-second, 1920x1080 (30fps) polished product launch video for Vela, a ~1.5 MB native Swift 6 + SwiftUI macOS notch companion for AI workflows.

## Output
- Composition directory: `/Users/amananku/.gemini/antigravity/scratch/Vela/brag-output/composition/`
- Rendered video: `/Users/amananku/.gemini/antigravity/scratch/Vela/brag-output/brag.mp4`
- Format: landscape — 1920x1080
- Duration: 21s

## Source Material
- Project root: `/Users/amananku/.gemini/antigravity/scratch/Vela`
- Primary files read: `README.md`, `Sources/Vela/UI/NotchRootView.swift`, `Sources/Vela/UI/ActivityTabView.swift`, `Sources/Vela/UI/ChargingBorderOverlay.swift`, `Sources/VelaCore/Adapters/BuiltInAdapters.swift`, `docs/screenshots/*.png`, `docs/vela-logo.png`, `Resources/Fonts/RobotoMono-Medium.ttf`
- Product name: Vela
- Tagline / strongest claim: Your MacBook notch, upgraded for AI workflows.
- Key UI or visual moment to recreate: Hardware-matched pure-black MacBook notch with electric-blue `ChargingBorderOverlay`, Expanded Activity Hub (Claude Code, Antigravity, Codex), Compact Approval Banner (`Approve Bash?` with `✓ Allow ⌘↩`), and Local Dev Ports (`:3000`, `:5173`, `:8000`).
- Copy that must appear verbatim:
  - Your MacBook notch, upgraded for AI workflows.
  - Approve Bash?
  - Push branch feat/v1-1-power-suite to origin
  - 2 active · 3 chats
  - 0% CPU when uninstalled

## Creative Direction
- Tone preset: `polished`
- Creative direction: Quiet Apple Silicon hardware-grade product film
- Interpretation: Crisp obsidian surfaces, pure-black notch geometry, spring-like entrances, high WCAG text contrast, generous reading holds, and restrained tactile SFX.
- Angle: Turn dead MacBook Pro notch glass into a ~1.5 MB native AI workflow command center triggered by `⌃⌥Space`.
- Hook: "Your MacBook notch does nothing." → `⌃⌥Space` electric-blue thunder surge → "Until Vela."
- Outro / punchline: Vela icon + wordmark, "Your MacBook notch, upgraded for AI workflows.", mono spec pills (`~1.5 MB` · `Swift 6 + SwiftUI` · `Apple Silicon` · `⌃⌥Space`).
- Avoid:
  - Generic SaaS language
  - Abstract filler visuals
  - Unrelated visual redesign
  - Low-contrast dim gray text (keep all text >= 4.5:1 contrast for WCAG AA compliance)

## Visual Identity
- Background: `#090B10` (canvas), `#000000` (hardware notch), `#11141C` (elevated inner cards)
- Text: `#FFFFFF` (primary), `#B8C2D4` (secondary — high contrast on `#090B10` and `#000000`)
- Accent: `#6EA8FF` (Vela/Antigravity), `#38BDF8` (thunder glow), `#E07B54` (Claude Code), `#34D399` (Codex/Allow/Ports), `#FBBF24` (Approval amber), `#F87171` (Deny red)
- Display font: `-apple-system, BlinkMacSystemFont, "SF Pro Display", system-ui, sans-serif`
- Body font: `-apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif` + local `Roboto Mono` (`assets/fonts/RobotoMono-Medium.ttf`)
- Visual references from the project: `docs/screenshots/expanded-activity.png`, `docs/screenshots/approval-banner.png`, `docs/screenshots/local-dev-ports.png`, `docs/vela-logo.png`

## Storyboard
Use the storyboard in `brag-plan.md` as the creative contract.

Scene summary:
1. Dead Notch Wakeup — 3.7s (0.0s–3.7s) — Idle notch, hook line, `⌃⌥Space` thunder border flash, live agent wings, "Until Vela."
2. Parallel Multi-Agent Activity — 5.3s (3.7s–9.0s) — Expanded Vela notch hub with Claude Code, Antigravity, and Codex cards + `2 active · 3 chats`.
3. Inline Bash Approval — 4.0s (9.0s–13.0s) — Compact Approval Banner (`Approve Bash?`) with live simulated click on `✓ Allow ⌘↩` → `Approved · Running`.
4. Localhost Ports & Opt-In Plugins — 4.5s (13.0s–17.5s) — Local Dev Ports (`:3000`, `:5173`, `:8000`) + 3 opt-in plugin cards (Smart Clipboard, Mac & Dev Cleaner, Phone Companion).
5. Native Speed Outro — 3.5s (17.5s–21.0s) — Vela logo, tagline, and mono spec badges (`~1.5 MB` · `Swift 6 + SwiftUI` · `Apple Silicon` · `⌃⌥Space`).

## Audio
- Audio role: Warm modern electronic bed with sparse tactile UI accents
- Audio arc: Clean wake-up click → rhythmic agent card arrivals → crisp approval click → resonant bell outro fade
- Music: `assets/music/happy-beats-business-moves-vol-11-by-ende-dot-app.mp3`
- Music treatment: `data-volume="0.32"`, `data-fade-in="0.4"`, `data-fade-out="1.4"`
- Music cue guidance: Preset cues from `vol-11` (`1.60s`, `3.70s`, `8.96s`, `13.0s`, `17.91s`)
- Audio-reactive treatment: Subtle radial glow swell on the notch halo; no equalizer bars or waveforms
- Audio files: Copy music, selected SFX, `vela-logo.png`, and `RobotoMono-Medium.ttf` into `composition/assets/`
