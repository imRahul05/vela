# Changelog

All notable changes to Vela are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

Every release's notes on the [Releases page](https://github.com/imRahul05/vela/releases)
are built from the matching section of this file.

## [1.10.13] - 2027-01-02

### Added
- **Configurable & custom Trackpad gestures.** Open **Settings → Plugins → Trackpad gestures → Manage…** to toggle or rebind the 5 default shapes (`O`, `V`, `Z`, `M`, `>`), or click **+ Add Gesture** to draw your own single-stroke shape and map it to **Open App**, **System Action** (including **Voice Dictation**), **Open URL**, or a **Keyboard Shortcut**. Includes mini vector thumbnails and zero ML model overhead (`$1 Unistroke Recognizer`).
- **Dictation quick-copy safety button.** The `"Typed"` notch confirmation pill now includes a **Copy** button backed by `lastDictatedText` so dictated text can always be re-copied on demand.

### Changed
- **Redesigned bento Trackpad Control HUD.** Replaced the compact overlay with a clean 1:1 physical trackpad bento layout in native Liquid Glass:
  - **Concentric bento grid:** Full-width top media row (`Previous`, live `Play`/`Pause` synced with `NowPlaying`, `Next`), full-height Control Center–style left **Brightness** and right **Volume** slider bars, and an uncluttered center gesture canvas.
  - **Fluid animations & slider physics:** Smooth spring entrance/exit, dynamic sun rotation and 4-stage speaker symbol morphing, inline `%` readout shown only while actively sliding, and Control Center rubber-band stretch at `0%` / `100%`.
  - **Pause-to-peek gesture hints & rich feedback:** Center canvas stays blank while active, gently fades in mapped gesture chips after a brief idle pause, renders a tapered glowing comet trail with a dual-ring finger puck, shows actual App icons in the confirmation pill, and micro-shakes on unrecognized strokes.

### Fixed
- **Dictation (`⌥D`) no longer loses text when no input box is focused.** Previously, Vela restored the previous clipboard 280 ms after firing `⌘V`, erasing dictated text whenever the cursor wasn't inside an input field. Vela now keeps the dictated text on the clipboard while still auto-pasting via `⌘V` wherever a cursor is focused — so if no field was active, you can click any input and press `⌘V`.
- **Trackpad Brightness slider on multi-display setups.** Fixed brightness sliding having no effect when an external monitor is set as `CGMainDisplayID()`. Vela now automatically targets the built-in display (or any online display supporting `DisplayServices`), with a brightness media-key fallback for external-only setups.

## [1.10.12] - 2026-12-31

### Added
- **Trackpad Control (`vela-trackpad`, opt-in plugin, `0%` CPU when off).** Hold a modifier key (`Right ⌥`, `Right ⌘`, `⌃⌥`, or `fn / Globe`) to turn your MacBook trackpad into a control pad with a live Liquid Glass HUD, then release (or press `Esc`) to return immediately to your normal trackpad:
  - **Relative edge sliders:** Slide the left edge for **Display Brightness** and the right edge for **System Volume** — starts smoothly from the current level (no sudden jump to `0%`) with subtle trackpad haptics.
  - **Top media bar & corner taps:** Tap the top edge for **Previous**, **Play/Pause**, and **Next**; tap bottom-left for **Mute** and bottom-right for **Toggle Vela Hub**.
  - **Drawn shapes (`$1 Unistroke Recognizer`, 0 KB ML model):** Draw `O` for **Mission Control**, `V` for **Vela Hub**, `Z` for **Lock Screen**, `M` for **Mute**, or `>` for **Play/Pause** in the center of the trackpad.
  - **Zero idle wakeups:** `MultitouchSupport` hardware streaming starts only while the trigger key is held and stops immediately on release.
  - **Guided Accessibility setup:** Turning on **Trackpad Control** from either **Settings → Plugins** or the **Notch `+` drawer** checks Accessibility, opens **Privacy & Security → Device Control and Data Access (Accessibility)** directly if missing, shows a 2-step Liquid Glass setup guide that auto-dismisses on grant, and includes a 1-click **Already ticked? Reset** option for stale older-build grants.
- **Auto-discovered Share Shelf connectors.** Automatically surfaces installed **WhatsApp**, **Telegram / Telegram Lite**, **Slack**, **Discord**, **Signal**, and **Microsoft Teams** with their native macOS app icons using a 3-tier handoff cascade (native Share Extension → direct `NSWorkspace.open` when the app's `CFBundleDocumentTypes` accepts the files → self-healing clipboard file handoff + app activation with a `⌘V` confirmation hint).

### Changed
- **Smart Mail / Gmail Share Shelf tile.** Resolves the Mac's real default `mailto:` handler via `NSWorkspace`: when Chrome (or another browser) is the default `mailto:` app, Vela shows **Gmail**, copies the dropped files to the clipboard, opens Gmail Compose, and shows `"Files copied — press ⌘V in Gmail to attach"`. Native clients (Apple Mail, Spark, Mimestream, Outlook, Thunderbird) continue to open natively.
- **Scrollable Share Shelf connector strip.** When more than 6 share tiles are present, the top row scrolls horizontally so extra connectors never squash or clip.
- **1-step Accessibility setup for Trackpad Control.** Turning on **Trackpad Control** in **Settings → Plugins** opens **Privacy & Security → Device Control and Data Access (Accessibility)** directly if permission isn't granted yet, and activates automatically once enabled.

### Fixed
- **LocalDrop pairing key hover in the collapsed notch.** Previously, hovering the right wing where the pairing key (`482-913`) or upload progress appears either did nothing or expanded the full Vela Hub. Hovering anywhere on the right wing now opens the **LocalDrop Key / QR / End Session** card directly (while hovering the left wing or camera still opens the Hub), stays open as you move down into the card, and auto-hides cleanly when you move away while keeping the pairing key active.
- **Missing WhatsApp / Telegram tiles & silent Mail clicks.** Fixed Share Shelf tiles missing for apps that do not ship a macOS Share Extension (`WhatsApp.app`, `Telegram Lite.app`) and silent no-ops when clicking Mail while Chrome/Gmail is the default `mailto:` handler.
- **Accessibility Settings deep-link.** Clicking **Allow…** or **Grant…** for Accessibility in Vela Settings now opens macOS `Privacy_Accessibility` directly instead of silently relying on a previously dismissed system prompt.

## [1.10.10] - Unreleased

### Added
- **A new Settings window.** Press `⌃⌥,` or choose **Settings…** in the menu bar. Every option is in one place, grouped into pages with a search box, and a small picture of the notch shows what a change does. An arrow beside a changed option puts it back.
- **Test approval.** **Alerts and approvals** can send a sample permission request as well as a sample finished task.

### Changed
- **The menu bar menu is short, dark and has an icon on every row.** Open Vela, dictation, Lens, LocalDrop, Do Not Disturb, the notch, Settings, updates and Quit. Arrows, Return, Esc and the shown shortcuts work while it is open. Everything else moved to Settings.
- **Menu and Settings share one dark look** that stays readable over a bright window.
- **The menu bar icon is the Vela logo.**
- **The Setup & Permissions window is gone.** Settings replaces it and shows what macOS really allows.
- `⌘W` closes the window in front.
- **Hovering anywhere on the notch shows what is playing** when only music is there. A click still opens the hub.
- **Every device on your key can be picked**, not only the first one that joined, and it also stays in the **Same Wi-Fi** list.
- **A recovered meeting transcript can be saved** to Apple Notes from the Meetings tab.
- **Lighter.** Copied images are kept as files with a small preview instead of inside one large history file, Vela does almost nothing while the pointer moves elsewhere, and the app icon file is 409 KB smaller.

### Fixed
- **Charging border, Active browser tab and Away detection are remembered** after Vela restarts.
- **LocalDrop starts again by itself** after its page failed to load or stopped, for example after a start without internet. Before, sharing stayed dead until Vela was relaunched.
- **A transfer over a key that breaks off keeps its files** and sends them again when the device is back.
- **The notch opens when the pointer rests against the top edge of the screen**, and when it comes back soon after the notch closed.
- **An answered or opened alert no longer leaves the notch on "Input", "Err" or "Done".**
- **Approvals are never lost or reworded.** They can't be dropped behind a newer event, and the command is shown as the agent sent it.
- **Setting up Codex or Antigravity leaves your own settings alone** when their file can't be read or already has a notify command.
- **Dictation puts back copied images and files**, not only text, and a second press no longer pastes twice.
- **Pinned clipboard items are never dropped** when the history is full.
- Eye Care pauses when the display sleeps and during a meeting recording, and carries on after.
- Pull requests stay listed when GitHub can't be reached.

### Security
- Vela's local event server ignores requests from web pages.
- The phone companion shows copied text only as text.
- Files that arrive through LocalDrop are marked as downloaded, so macOS checks an app before it runs.

### Removed
- The sample alerts for Antigravity, Codex and a custom agent.

## [1.10.9] - 2026-12-22

### Added
- **Link with my browser (`#39`).** Vela and your browser used to show up in LocalDrop as two devices. One approval (compare a two-digit number) now makes them one. Find it on the **Receive** card and in the menu bar's **Share** section, where you can also unlink. Press **Receive** when you want files to come to Vela instead of the linked browser.
- **The pairing key in the collapsed notch.** While a key is open, the notch shows its code, then the progress while sending. Click it to reopen the card.
- **Send more files with the same key.** A device that joined your key appears as a drop target in the Share Shelf. **New key** makes a fresh code and **End session** closes the key.

### Changed
- **A key now ends by itself** after 30 minutes, or 10 minutes after the last transfer when no files are waiting. Vela tells you if the link expired before anything was sent.
- **Waiting files go by themselves only to a device that joins after you added them.** A device already on the key gets a **Send to** button instead, so a forwarded link doesn't collect later files.

### Fixed
- **Clicking away no longer cancels "Anywhere, with a key".** Pasting the link into WhatsApp or another app used to close the key and drop the file. Now the card only hides, and the file goes out when the other device opens the link and accepts.
- **A second file no longer needs a new key.** Vela used to close the key after every transfer.
- **A short connection drop no longer kills a shared link.** Vela reconnects to the same key.
- **Files sent over Wi-Fi while a key is open arrive readable.** The other device could save an encrypted file it had no key for.
- **Clearer messages when a LocalDrop send fails**, instead of "A JavaScript exception occurred".

## [1.10.8] - 2026-12-21

### Added
- **Notch Share Shelf & on-demand LocalDrop (`#37`, `0` WebKit processes when idle).** Drag any file from Finder up to the notch to drop onto **AirDrop**, **Messages**, **Mail**, **WhatsApp / Telegram** (if installed), **More…**, or **LocalDrop** (*Same Wi-Fi* or *Anywhere, with a key* + CoreImage QR code). Includes a 10-minute **Receive** button (`↓`) in the hub header, a **Share** section in the menu bar (`Share Shelf`, `Receive with LocalDrop`, `LocalDrop Always Ready`), automatic saving to `~/Downloads/LocalDrop` with safe non-overwriting filenames, and automatic 2-minute idle shutdown.

### Fixed
- **Notch header layout on narrow widths.** Prevented the `"Vela"` title and the green version update chip from wrapping or cutting off when the notch is resized narrow (`ViewThatFits` collapses the update pill to a clean download icon when space is tight).

## [1.10.7] - 2026-12-16

### Added
- **Vela Lens (`#32`, opt-in plugin).** Press `⌃S` for a Liquid Glass Spotlight-style natural-language search across your screenshots, videos (`.mp4`/`.mkv`), PDFs, and projects powered by on-device Apple `Vision` OCR and `FoundationModels`—with voice search via `⌘S` inside Lens (or `⌃⇧S`).
- **Eye Care (`#33`, opt-in plugin, `0%` CPU when disabled or uninstalled).** Adaptive display and eye-protection plugin under **System** featuring MacBook ambient light sensor (`IOHID`) reading, native Apple Silicon `IOAVService` DDC/CI external monitor brightness (`VCP 0x10`) and contrast (`VCP 0x12`) controls, hardware display warmth LUT targeting external monitors by default (with an optional `MacBook` toggle), 3 modes (`Companion`, `Auto-Sync` with solar fallback when lid-closed, `Manual`), `Day`/`Code`/`Read`/`Night` presets, 20-20-20 active-screen break reminders, and dark-room glare alerts.

## [1.10.6] - Unreleased

### Added
- **Hover-expanded macOS Battery menu & Significant Energy (`0%` idle CPU).** Adds a native Mac battery pill (`battery.100percent.bolt` / `battery.*percent`) in the hover-expanded Notch header wing that opens an inline Battery drawer with Power Source & adapter wattage, time remaining, **Energy Mode** (`Automatic`, `Low Power`, and `High Power` on Pro/Max Macs, with optional one-time Touch ID 1-click setup), **Using Significant Energy** (`Display Brightness` with 1-click `Dim` + top 5-minute energy apps with native icons), and a `Battery Settings…` shortcut.

### Changed
- **GitHub CI Failure Notch Card.** Redesigned CI failure notifications with a `passed/total` check donut, `#PR` + title, multi-PR count badge, sober failed-check pill, 1-click `Logs` CTA opening the exact failing Actions run, and an inner-card-only red-amber border. Also added `ciSummary` support to `StandardJSONAdapter` for webhook and test alerts.
- **Experimental Plugins Gate.** `Meeting Transcriber` and `Speaker Diarization` are now marked experimental (`BETA`) and hidden from the `+` Plugins drawer by default until you enable **Experimental** in the Notch Settings (`sliders`) drawer.

## [1.10.5] - Unreleased

### Fixed
- **Remote meeting voices now transcribe reliably across speakers, earphones, and Bluetooth headsets.** `CATapDescription` outputs interleaved stereo where `AVAudioPCMBuffer.floatChannelData` is `nil`, which caused silent `0` RMS readings and dropped remote audio. `SystemAudioTap` now immediately downmixes raw CoreAudio buffers into owned non-interleaved Float32 mono inside the IOProc, clocks on `DefaultOutputDevice` (following earphones/AirPods), overrides the `48 kHz` tap label when Bluetooth hands-free runs at `16 kHz`, and auto-rebuilds on mid-call device/rate switches.
- **Zero legacy speech daemon collisions.** Replaced colliding dual `SFSpeechRecognizer` streams with two independent macOS 26 Neural `SpeechAnalyzer` + `SpeechTranscriber` sessions (`You` + `Meeting`) fed sample-accurate `CMTime` frames via `SpeechClock` on a shared `mach_absolute_time` timeline.
- **Speaker-bleed stripping without ducking calls.** Added `AcousticEchoTracker` (`20 ms` envelope lag correlation) and word-timestamp edge stripping (`MeetingEchoGate.filterMicTranscript`) so speaker bleed is dropped on MacBook speakers while keeping short user acknowledgements and leaving `VoiceProcessingIO` off.
- **Single-sweep charger plug-in fill.** Prevents the full-notch green battery fill from playing twice when macOS `IOKit` emits a follow-up `isCharging` negotiation event ~2s after cable attach.

## [1.10.4] - Unreleased

### Fixed
- **A stale System Audio permission is now detected and fixable.** After an update, macOS can keep the grant that belonged to an older Vela build and silently deliver zero-filled audio, so remote voices vanished with no warning. Vela now treats about 5 seconds of exact-zero system audio as "blocked" even when it cannot tell whether anything is playing, shows the "Remote voices aren't being captured" banner, and marks the checklist row red ("Blocked: permission belongs to an older Vela build").
- **"Reset & ask again"** (Meetings banner, permissions checklist and Setup & Permissions) clears the stale grant with `tccutil reset` for Vela only and re-opens the capture so macOS shows a fresh prompt (Screen Recording is reset the same way on the ScreenCaptureKit fallback path). **Grant** for System Audio now re-probes instead of only opening Settings, and the row turns green once real audio is heard.

### Added
- **Much better remote speaker separation, fully on device and with no download.** The old five-number voice fingerprint is replaced by a real speaker embedding built with Accelerate: log-mel filterbank, 20 MFCCs plus deltas, mean and standard deviation over speech frames only. Remote voices are clustered online (cosine similarity, adaptive threshold, running centroids, up to 8 speakers), very short "yeah"s inherit the previous speaker, and when the meeting ends everything is re-clustered so earlier lines get the same labels as later ones.
- **Name your speakers.** Click a remote speaker's label in the Meetings tab to name them, or pick from the calendar attendees. The name applies to every line of that speaker and is saved in the note. If the calendar event has exactly one other person, Vela suggests that name automatically. Exported notes use your full name for "You"; the live view keeps "You".
- **Optional neural speaker embeddings (opt-in, not bundled).** Menu bar, "Better speaker separation (downloads ~15 MB, on-device)" fetches the Apache-2.0 CAM++ speaker model (CoreML conversion by aufklarer, from the 3D-Speaker project), checks each file's SHA-256 against pinned values, stores it in `~/Library/Application Support/Vela/models/`, and uses it for the next meeting. Without it, or if anything fails, the built-in embedding is used. A compatible `.mlmodelc`/`.mlpackage` dropped in that folder is also picked up when the option is on.

### Changed
- Mic-side speakers are still labelled "You": several people in the same room around one microphone are not separated (see the README).

## [1.10.3] - Unreleased

### Fixed
- **Meeting Transcriber now hears the other people on your calls.** Vela never asked for System Audio Recording, so every transcript line was labeled "You". It now captures system audio with a Core Audio process tap (excluding Vela's own sound), which makes macOS show its "System Audio Recording" prompt the first time. ScreenCaptureKit is kept only as a fallback if the tap cannot start, and then asks for Screen Recording when you click Grant.
- **No more silent mic-only recordings.** If remote voices are not being captured (permission denied, or the tap is silent while audio plays), the Meetings tab shows a "Remote voices aren't being captured" banner with Fix and Retry buttons.
- **Less echo when you use speakers.** While the remote side is speaking, mic text that resembles the remote transcript is dropped, on top of the existing text filter.

### Added
- **Permissions checklist** in the Meetings tab (Microphone, Speech Recognition, System Audio Recording, Calendar) with Grant buttons and green/red states. Pressing Transcribe asks for anything missing, in that order. Setup & Permissions gains System Audio Recording and Calendar rows.
- **Calendar integration (optional, read-only, local).** When a recording starts, the matching event (within 10 minutes, all-day events ignored) names the note and lists its attendees in the note header. The Meetings tab shows "Up next: ... in 4 min" with a Record button; it refreshes only while the tab is visible, with no polling.
- **Stable signing for local builds and releases.** `scripts/create-local-signing-cert.sh` creates a "Vela Local Signing" certificate that `build-app.sh` uses automatically, and releases sign with `VELA_SIGN_P12_BASE64` and `VELA_SIGN_P12_PASSWORD` when set. A stable identity lets macOS keep your permission grants across updates; ad-hoc builds lose them every time.

## [1.10.2] - Unreleased

### Added
- **Guided first launch.** Vela is not notarized yet, so macOS shows "Vela.app Not Opened" the first time. The DMG now opens as a designed window with a drag-to-Applications arrow and a short first-launch guide (Done, Privacy & Security, Open Anyway), and the same steps, plus a Terminal alternative, are in the README and every release's notes.

## [1.10.1] - 2026-12-02

### Fixed
- **Antigravity alerts work again on Antigravity 2.37+.** Antigravity 2.37 only runs hooks that ship inside a plugin, so the hooks Vela wrote to `~/.gemini/config/hooks.json` stopped firing: no blue bot while Antigravity worked and no alert when it finished. Vela now installs a small `vela-notch` Antigravity plugin (`~/.gemini/config/plugins/vela-notch/`) with the same hooks, keeps the old entry for earlier Antigravity versions, adds the plugin automatically for existing users on launch, and removes it when you disconnect Antigravity.
- **The notch now stays on the display you chose.** Vela remembered your display pick (for example an external monitor) only while it was running. After any relaunch or update the notch, agent alerts and bots moved back to the built-in screen, so alerts appeared on a screen you might not be looking at. The choice is now saved by the display's UUID, which survives relaunches, reboots and different ports. If that display is unplugged, the notch uses the built-in screen and moves back when it reconnects.

## [1.10.0] - 2026-12-02

### Added
- **On Hover setting.** Choose what happens when the pointer rests on the collapsed notch:
  - **Expand** (default): after a 200 ms rest, the hub opens exactly like a click. It closes 400 ms after the pointer leaves, unless you clicked or typed inside, a drawer is open, an approval is pending or a button is held. It does not take keyboard focus from the frontmost app until your first click or key press, plays no haptic, and ignores hover for 0.6 s after a collapse so pressing Esc does not reopen it.
  - **Peek (wider):** the previous split peek.
  - **Off:** hover does nothing.
  - Set it from the menu bar "On Hover" submenu or Appearance, Feel. An existing "Hover Peek = off" becomes Off.
- **Music on hover.** Hovering the music wings (in-notch style) or the separate bubble drops down the Now Playing card. It closes 400 ms after the pointer leaves; clicking keeps it open.
- **System Stats plugin** (opt-in, System category, 0% CPU when uninstalled), shown in the notch instead of the menu bar:
  - CPU (total, user and system load, per-core bars by cluster, top 5 processes), GPU (utilization and memory), memory (pressure, used, app, wired, compressed, swap, top 5 apps), disk (space and read/write speed), network (interface, local IP, down/up speed, session totals; public IP only when you tap Show), sensors (temperatures, fans, system power, thermal state), battery (health, cycles, temperature, time left, adapter watts) and Bluetooth device battery.
  - A Stats hub tab with small charts and per-module toggles, an optional reading in the collapsed notch wing (off by default), and optional alerts for thermal state, memory, disk and CPU temperature (off by default, at most one per 30 minutes).
  - Bluetooth and Battery cards come first, cards are balanced across two columns, and you can drag cards to reorder them (the order is saved; "Reset layout" restores it).
  - A Vela self-usage card shows Vela's own CPU, memory (the Activity Monitor footprint), GPU, threads and a CPU sparkline.
  - "Refresh: 1 s / 2 s / 5 s" setting (default 2 s).
- **Bluetooth batteries in the notch header.** Up to three connected devices, lowest first, with a type icon and a colored level (green above 50%, yellow 20-50%, red below 20%). Works without the Stats plugin, reads only while the hub is open, and can be turned off in Appearance or the menu bar.
- **Header buttons show their state:** bell is green when alerts are on and red for Do Not Disturb, the eye is orange, Settings is filled while its drawer is open, and toggles are green when on.

### Changed
- Hovering the collapsed notch no longer makes it wider by default, because that crowded menu bar items on laptop screens.
- New Stats modules default to on for people who already have saved Stats settings. Settings now store a `disabled` list, and the old `modules` list is migrated automatically.

### Performance
- Pulsing status dots now use a Core Animation loop instead of a SwiftUI repeating animation. An expanded hub with working agents dropped from about 28% CPU to about 0%.
- Tab switches no longer re-lay out every card on every frame. Memory added by a tab switch dropped from +80-100 MB to +2-12 MB, and opening the hub stays above 10% CPU for 0.5 s instead of 4 s.
- Stats sparklines use lightweight shapes instead of canvases, saving roughly 90-140 MB.
- Stats only samples cards that are enabled and visible, each reader has its own cadence, and system events (power source, thermal state, volumes, Bluetooth, network) trigger an immediate read. The collapsed indicator reads only its chosen metric.
- Measured on a real 2-minute run: average CPU 5.7% to 1.2%, peak CPU 38.7% to 8.6%, memory 68-189 MB to 36-45 MB.

### Size
- Download stays at 1.7 MB (1,696,181 B, up 23 KB from 1.9.0) and the installed app is 4.6 MB (up 251 KB), even with the Stats plugin.
- Stats cards are data-driven, shared UI modifiers replace about 90 copied chains, `AppIcon.icns` is losslessly re-compressed (152 KB saved), the preview renderer is debug-only and decode-only types no longer encode.

## [1.9.0] - 2026-12-01

### Fixed
- Two-finger swipes over strips that overflow sideways (PRs, tab bar, chips) scroll them instead of switching tabs.
- The Setup & Permissions window is native Liquid Glass, follows light and dark mode, scrolls and can be resized, so 6 or more adapters are no longer cut off.
- Setup opens with a global **⌃⌥,** shortcut. ⌘, only worked while Vela was the active app.
- Claude Code sessions: a `SessionEnd` hook removes a session as soon as it ends, and a sweep clears sessions stuck in "working" with no event for 15 minutes.
- An approval clicked after it expired now shows "Approval expired, answer in the terminal" instead of "Approved", and a queued approval with almost no time left is skipped.
- Deny keeps the session in "working" instead of marking it done.
- Notifications are matched by type, so unknown types no longer show a false "finished" alert.
- Turning an agent integration off now sticks across relaunches.

### Added
- Subagent awareness: approvals show which subagent is asking, and subagent and tool events refresh the session quietly without alerts. Sessions that share a project name get a short id suffix.
- Zero-config hooks: on first launch Vela detects installed agents and installs their hooks. Upgrades add new hook events, keep hooks from other tools, write atomically, back the file up first and leave invalid JSON untouched.
- Haptics on expand/collapse, tab switch and Allow/Deny, with a toggle.
- Hover peek: resting on the collapsed notch for about 350 ms shows a split Dynamic-Island-style peek (what on the left, state on the right), with a toggle. When idle it shows the last event or "All quiet".
- Reduce Motion is honored everywhere, and every notch control has a VoiceOver label.
- Session rows show turn time ("working · 3m"), alerts can be snoozed for 10 minutes, and repeated alerts collapse into one row with a count.
- If your chosen display disconnects, the notch moves to another screen and returns when it reconnects.

### Performance
- Clipboard polling adapts to activity (0.6 s active, 2 s idle) and only works when the clipboard changed.
- Now Playing bars, scrubber, bubble ring and elapsed timers run only while visible, stop while the display sleeps and slow down in Low Power Mode.
- The idle monitor schedules one check when needed instead of a 5 s timer.
- Album art is decoded and downsampled off the main thread, then cached.

### CI & Build
- Releases publish `vela-meta.json` (version, DMG bytes, installed bytes, sha256) so the website shows live sizes.
- CI compiles once: self-tests run on the release build the workflow already makes.
- Every slow-to-type-check function was split up (none over 300 ms now), and `NotchRootView.swift` shrank from about 2,190 to 1,500 lines.
- Download 1.7 MB (1,673,169 B), installed 4.3 MB.

## [1.8.0] - 2026-11-30

Versions 1.6 and 1.7 were developed on stacked branches and never tagged on their own, so their features first shipped in this release.

### Added
- **Now Playing plugin** (opt-in, push-based, 0% CPU when uninstalled): detects media in any app or browser tab (YouTube, Spotify, Music and more). Shows album art and bars in the notch wings or a separate Dynamic-Island-style bubble with a progress ring. A Liquid Glass card grows out of the notch with artwork, a clickable source chip, scrubber, controls and app-switcher chips. Apps that macOS will not route commands to get "Open App" instead of controls that would misfire.
- **Approval style** setting: Compact (default) or Expanded.
- **Universal Dictation plugin (⌥D, from 1.7):** dictate into any app without Vela taking focus. Uses macOS Neural Speech on device (nothing bundled) with an `SFSpeechRecognizer` fallback. Optional on-device Apple Intelligence polish (off by default) fixes punctuation and stumbles. Text is pasted with ⌘V while your clipboard is restored, or copied with a prompt if Accessibility is not granted. A camera-safe dictation HUD shows a growing transcript.
- **1-click self-updater (from 1.6):** downloads `Vela.dmg`, verifies its SHA-256 (fail closed), swaps the app with rollback, clears quarantine and relaunches.
- **Full-notch battery fill and low-battery alert (from 1.6):** the collapsed notch fills left to right for 4.5 s on plug-in with "Fully Charged" or "Charging · Xm left", and alerts once at 20% and 10% unplugged.
- **Agent Handoff v2 (from 1.6):** live streaming output in Activity cards, plus direct prompt dispatch and Auto-Mode in the Ask tab.
- **Meeting to Reminders and Send to Agent (from 1.6)**, and an opt-in **Focus / Pomodoro timer** with a countdown in the notch wing.
- Notch shapes with concave ears and a clean rim, a Bot Motion toggle, a scrollable tab bar with a pinned `+` Plugins button, ⌘1-⌘9 tab shortcuts and a dismiss `×` on Activity cards.
- Sleep and Low Power Mode awareness: PR and meeting polling pause while the display sleeps and slow down in Low Power Mode.
- Homebrew cask template in `Packaging/`.

### Changed
- Liquid Glass in the Floating Pill, Setup and Phone Companion windows.
- The notch uses a fixed-size panel with click-through outside interactive areas, and morphs with a single spring, fixing the open/close blink and left-right shift.
- The menu bar is grouped into Agents / Notch / Plugins / App and plugins are categorized.
- Idle looping and pulse animations in the notch were removed.

### Fixed
- Claude Code's "waiting for input" notification no longer replaces a pending Allow/Deny prompt. Other alerts are deferred, extra approvals queue and timeouts resolve cleanly.
- Two-finger tab swipe direction, and the charging border and top-edge line artifacts.
- Dictation permission and audio-tap callbacks are isolated from the main actor.

### Size
- The DMG uses lzma compression, going from 2.55 MB to 1.65 MB.
- Native SF Mono replaces bundled fonts (154 KB saved), the binary is stripped with dead-strip, and the app icon is compressed.

## [1.5.0] - 2026-11-30

### Added
- **Agent Handoff plugin** (opt-in): Verify, Explain and Continue across Claude Code, Codex, OpenCode and Antigravity, with secret redaction.

### Size
- Smaller release: compressed icon, unused assets removed, binary stripped (DMG 4.8 MB to 2.3 MB).

## [1.4.1] - 2026-11-29

### Fixed
- Meeting Transcriber no longer causes macOS speaker ducking or degrades the microphone during Google Meet, Zoom and similar calls.

## [1.4.0] - 2026-11-29

### Added
- Live drag-to-resize of the notch, Notch / Square / Floating Pill shapes, an in-notch Plugins view and a 3-step guided tour.
- GitHub PR strips raise a notch error alert when an open or draft PR's CI fails.

## [1.3.1] - 2026-11-29

### Added
- Automatic update notification: a 6-hour background check, a toast and a top notch banner.

## [1.3.0] - 2026-11-29

### Added
- Meeting Pro suite: echo cancellation and filtering, silence-based turns, highlights, templates and an opt-in Speaker Diarization plugin.

### Fixed
- Repeated macOS Screen Recording permission pop-ups.

## [1.2.2] - 2026-11-29

### Fixed
- Meeting Transcriber captures system audio correctly and shows live You / Meeting meters.
- Live microphone and speech capture, on-device fallback, and a pulsing REC waveform and timer in the collapsed notch.

## [1.2.1] - 2026-11-28

### Added
- Grouped multi-agent notch pills (such as AG ×3 and CC).

### Fixed
- Premature Antigravity "stopped" notifications.

## [1.2.0] - 2026-11-28

Includes the 1.1 power suite, which was not tagged separately.

### Added
- Phone approvals, a shortcuts and gestures reference, login and update settings, timers and token counters, Local Dev Ports, Voice Scratchpad and GitHub PR strips with CI badges.
- Opt-in **Meeting Transcriber** (Zoom, Meet, Teams, FaceTime to Apple Intelligence to Apple Notes), hardened for meetings over an hour.
- Persistent Smart Clipboard history, a Hide Notch toggle, two-finger swipe and keyboard tab switching, a custom app icon, and zero-config Codex CLI integration with 1-click approvals.

### CI & Build
- SwiftPM caching and automatic DMG releases on merges to main.

## [1.0.1] - 2026-11-28

### Added
- Source-available license.

## [1.0.0] - 2026-11-28

### Added
- Initial release: a notch hub (⌃⌥Space) with a multi-display switcher, auto-connected alerts for Claude Code, Antigravity, Codex, Cursor and custom JSON adapters, a multi-browser launcher, on-device Apple Intelligence, and opt-in Smart Clipboard, Mac & Dev Cleaner and Phone Companion plugins.

[1.10.4]: https://github.com/imRahul05/vela/compare/v1.10.3...v1.10.4
[1.10.3]: https://github.com/imRahul05/vela/compare/v1.10.2...v1.10.3
[1.10.2]: https://github.com/imRahul05/vela/compare/v1.10.1...v1.10.2
[1.10.1]: https://github.com/imRahul05/vela/compare/v1.10.0...v1.10.1
[1.10.0]: https://github.com/imRahul05/vela/compare/v1.9.0...v1.10.0
[1.9.0]: https://github.com/imRahul05/vela/compare/v1.8.0...v1.9.0
[1.8.0]: https://github.com/imRahul05/vela/compare/v1.5.0...v1.8.0
[1.5.0]: https://github.com/imRahul05/vela/compare/v1.4.1...v1.5.0
[1.4.1]: https://github.com/imRahul05/vela/compare/v1.4.0...v1.4.1
[1.4.0]: https://github.com/imRahul05/vela/compare/v1.3.1...v1.4.0
[1.3.1]: https://github.com/imRahul05/vela/compare/v1.3.0...v1.3.1
[1.3.0]: https://github.com/imRahul05/vela/compare/v1.2.2...v1.3.0
[1.2.2]: https://github.com/imRahul05/vela/compare/v1.2.1...v1.2.2
[1.2.1]: https://github.com/imRahul05/vela/compare/v1.2.0...v1.2.1
[1.2.0]: https://github.com/imRahul05/vela/compare/v1.0.1...v1.2.0
[1.0.1]: https://github.com/imRahul05/vela/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/imRahul05/vela/releases/tag/v1.0.0
