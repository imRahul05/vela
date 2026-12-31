import Foundation

/// Declarative rule inside a Cleaner plugin manifest.
/// Stored as JSON so plugins can be installed/updated directly from GitHub without recompiling Vela.
public struct CleanerRule: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let category: String
    public let path: String                // Supports "~/" expansion
    public let fileExtensions: [String]?   // Optional filter (e.g. ["dmg"])
    public let safetyNote: String
    public let impactExplanation: String
    public let riskLevel: String           // "safe" or "review"
    public let defaultSelected: Bool

    public init(
        id: String,
        name: String,
        category: String,
        path: String,
        fileExtensions: [String]? = nil,
        safetyNote: String,
        impactExplanation: String? = nil,
        riskLevel: String = "safe",
        defaultSelected: Bool = true
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.path = path
        self.fileExtensions = fileExtensions
        self.safetyNote = safetyNote
        self.impactExplanation = impactExplanation ?? safetyNote
        self.riskLevel = riskLevel
        self.defaultSelected = defaultSelected
    }

    enum CodingKeys: String, CodingKey {
        case id, name, category, path, fileExtensions, safetyNote, impactExplanation, riskLevel, defaultSelected
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        category = try c.decode(String.self, forKey: .category)
        path = try c.decode(String.self, forKey: .path)
        fileExtensions = try c.decodeIfPresent([String].self, forKey: .fileExtensions)
        let note = try c.decode(String.self, forKey: .safetyNote)
        safetyNote = note
        impactExplanation = try c.decodeIfPresent(String.self, forKey: .impactExplanation) ?? note
        riskLevel = try c.decodeIfPresent(String.self, forKey: .riskLevel) ?? "safe"
        defaultSelected = try c.decodeIfPresent(Bool.self, forKey: .defaultSelected) ?? false
    }
}

/// GitHub-ready plugin manifest stored at `~/Library/Application Support/Vela/plugins/<id>.json`.
public struct VelaPluginManifest: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let version: String
    public let description: String
    public let sfSymbol: String
    public let sourceURL: String?
    public let cleanerRules: [CleanerRule]?
    public let isExperimental: Bool
    /// One line for the Settings list; built-in templates only, never saved to disk.
    public let summary: String

    public init(
        id: String,
        name: String,
        version: String,
        description: String,
        sfSymbol: String,
        sourceURL: String? = nil,
        cleanerRules: [CleanerRule]? = nil,
        isExperimental: Bool = false,
        summary: String = ""
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.sfSymbol = sfSymbol
        self.sourceURL = sourceURL
        self.cleanerRules = cleanerRules
        self.isExperimental = isExperimental
        self.summary = summary
    }

    enum CodingKeys: String, CodingKey {
        case id, name, version, description, sfSymbol, sourceURL, cleanerRules, isExperimental
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        version = try c.decode(String.self, forKey: .version)
        description = try c.decode(String.self, forKey: .description)
        sfSymbol = try c.decode(String.self, forKey: .sfSymbol)
        sourceURL = try c.decodeIfPresent(String.self, forKey: .sourceURL)
        cleanerRules = try c.decodeIfPresent([CleanerRule].self, forKey: .cleanerRules)
        isExperimental = try c.decodeIfPresent(Bool.self, forKey: .isExperimental) ?? false
        summary = ""
    }
}

public enum BuiltInPluginTemplates {
    public static let cleanerPluginId = "vela-cleaner"
    public static let clipboardPluginId = "vela-clipboard"
    public static let phonePluginId = "vela-phone"
    public static let portsPluginId = "vela-ports"
    public static let scratchpadPluginId = "vela-scratchpad"
    public static let gitPluginId = "vela-git"
    public static let meetingsPluginId = "vela-meetings"
    public static let diarizationPluginId = "vela-diarization"
    public static let handoffPluginId = "vela-handoff"
    public static let focusPluginId = "vela-focus"
    public static let dictationPluginId = "vela-dictation"
    public static let nowPlayingPluginId = "vela-now-playing"
    public static let statsPluginId = "vela-stats"
    public static let lensPluginId = "vela-lens"
    public static let eyeCarePluginId = "vela-eyecare"
    public static let trackpadPluginId = "vela-trackpad"

    public static var allTemplates: [VelaPluginManifest] {
        [lensManifest, trackpadManifest, dictationManifest, nowPlayingManifest, handoffManifest, focusManifest, eyeCareManifest, clipboardManifest, meetingsManifest, diarizationManifest, portsManifest, scratchpadManifest, gitManifest, cleanerManifest, phoneManifest, statsManifest]
    }

    public static func visibleTemplates(showExperimental: Bool, installedIds: Set<String> = []) -> [VelaPluginManifest] {
        allTemplates.filter { !$0.isExperimental || showExperimental || installedIds.contains($0.id) }
    }

    public static let lensManifest = VelaPluginManifest(
        id: lensPluginId,
        name: "Vela Lens",
        version: "1.0.0",
        description: "Press ⌃S for a Spotlight-style natural-language search across your screenshots, PDFs, and projects powered by Apple Vision + on-device FoundationModels. Press ⌘S inside Lens (or ⌃⇧S) to search by voice.",
        sfSymbol: "sparkle.magnifyingglass",
        sourceURL: nil,
        cleanerRules: nil,
        summary: "Search screenshots, PDFs and projects in plain words"
    )

    public static let trackpadManifest = VelaPluginManifest(
        id: trackpadPluginId,
        name: "Trackpad Control",
        version: "1.0.0",
        description: "Hold a modifier key (default Right ⌥) to turn your MacBook trackpad into a control pad: slide edges for brightness & volume, tap top for media controls, corners for Mute/Vela, or draw shapes (O, V, Z, M, >). 0% CPU when off.",
        sfSymbol: "rectangle.and.hand.point.up.left.filled",
        sourceURL: nil,
        cleanerRules: nil,
        summary: "Hold a key to turn your trackpad into sliders and shapes"
    )

    public static let dictationManifest = VelaPluginManifest(
        id: dictationPluginId,
        name: "Universal Dictation",
        version: "1.0.0",
        description: "Press ⌥D in any app (Notes, WhatsApp, Claude Code, browser) to speak & type using macOS 26 Neural Speech (auto-fallback to Dictation) + optional on-device Apple Intelligence polish.",
        sfSymbol: "mic.badge.plus",
        sourceURL: nil,
        cleanerRules: nil,
        summary: "Speak and type in any app"
    )

    public static let nowPlayingManifest = VelaPluginManifest(
        id: nowPlayingPluginId,
        name: "Now Playing",
        version: "1.0.0",
        description: "Shows what's playing in any app or browser tab in the notch, with play, pause and skip controls.",
        sfSymbol: "music.note",
        sourceURL: nil,
        cleanerRules: nil,
        summary: "See and control what is playing, right in the notch"
    )

    public static let statsManifest = VelaPluginManifest(
        id: statsPluginId,
        name: "System Stats",
        version: "1.0.0",
        description: "Live CPU, GPU, memory, disk, network, sensors, battery and Bluetooth stats with sparklines in the notch. Samples only while visible (0% CPU otherwise).",
        sfSymbol: "gauge",
        sourceURL: nil,
        cleanerRules: nil,
        summary: "CPU, memory, network, battery and more"
    )

    public static let eyeCareManifest = VelaPluginManifest(
        id: eyeCarePluginId,
        name: "Eye Care",
        version: "1.0.0",
        description: "Ambient light sensor sync, native DDC/CI external monitor controls, hardware warmth LUT, glare alerts and 20-20-20 break reminders. 0% CPU when disabled or uninstalled.",
        sfSymbol: "eye",
        sourceURL: nil,
        cleanerRules: nil,
        summary: "Display warmth, brightness and break reminders"
    )

    public static let focusManifest = VelaPluginManifest(
        id: focusPluginId,
        name: "Focus Timer",
        version: "1.0.0",
        description: "Ambient Pomodoro & Focus countdown (25m Focus / 5m Break) in the collapsed Notch wing with a gentle completion chime (0% CPU when idle).",
        sfSymbol: "timer",
        sourceURL: nil,
        cleanerRules: nil,
        summary: "25 minutes of focus, 5 minutes of break"
    )

    public static let handoffManifest = VelaPluginManifest(
        id: handoffPluginId,
        name: "Agent Handoff",
        version: "1.0.0",
        description: "1-click Verify, Explain, or Continue context handoff between Claude Code, Codex CLI, OpenCode, Antigravity & Cursor right from the Notch.",
        sfSymbol: "arrow.triangle.swap",
        sourceURL: nil,
        cleanerRules: nil,
        summary: "Pass context from one agent to another"
    )

    public static let diarizationManifest = VelaPluginManifest(
        id: diarizationPluginId,
        name: "Speaker Diarization",
        version: "1.0.0",
        description: "Splits remote meeting voices into Speaker 1, Speaker 2, Speaker 3 on-device using Apple Accelerate MFCC speaker embeddings (0 KB) or an optional neural CoreML model. Click a speaker to name them.",
        sfSymbol: "person.2.wave.2",
        sourceURL: nil,
        cleanerRules: nil,
        isExperimental: true,
        summary: "Tells remote speakers apart"
    )

    public static let meetingsManifest = VelaPluginManifest(
        id: meetingsPluginId,
        name: "Meeting Transcriber",
        version: "1.0.0",
        description: "Detects Zoom, Google Meet, Teams, FaceTime, & Slack Huddles, transcribes You + Meeting audio 100% on-device, summarizes with Apple Intelligence, and saves straight to Apple Notes.",
        sfSymbol: "waveform",
        sourceURL: nil,
        cleanerRules: nil,
        isExperimental: true,
        summary: "Transcribes your calls on this Mac"
    )

    public static let portsManifest = VelaPluginManifest(
        id: portsPluginId,
        name: "Local Dev Ports",
        version: "1.0.0",
        description: "Auto-detects active localhost dev servers (Next.js, Vite, Python, Go, etc.) with 1-click Open in Browser or Kill Port.",
        sfSymbol: "network",
        sourceURL: nil,
        cleanerRules: nil,
        summary: "Open or stop servers running on localhost"
    )

    public static let scratchpadManifest = VelaPluginManifest(
        id: scratchpadPluginId,
        name: "Voice Scratchpad",
        version: "1.0.0",
        description: "Fast dictation & prompt scratchpad inside the Notch — jot or dictate prompts, pin them, and copy to any agent in one click.",
        sfSymbol: "note.text",
        sourceURL: nil,
        cleanerRules: nil,
        summary: "Jot or dictate prompts, then copy them to any agent"
    )

    public static let gitManifest = VelaPluginManifest(
        id: gitPluginId,
        name: "Git & PR Status",
        version: "1.0.0",
        description: "Watches your open GitHub pull requests via `gh` CLI and surfaces a compact status pill inside the Activity tab (0% CPU when disabled).",
        sfSymbol: "arrow.triangle.pull",
        sourceURL: nil,
        cleanerRules: nil,
        summary: "Your open pull requests in the Activity tab"
    )

    public static let phoneManifest = VelaPluginManifest(
        id: phonePluginId,
        name: "Phone Companion",
        version: "1.0.0",
        description: "Local Wi-Fi mobile dashboard via QR code plus free, AES-256-GCM encrypted 5G push alerts (ntfy, Telegram, or Vercel).",
        sfSymbol: "iphone.radiowaves.left.and.right",
        sourceURL: nil,
        cleanerRules: nil,
        summary: "See your agents from your phone"
    )

    public static let clipboardManifest = VelaPluginManifest(
        id: clipboardPluginId,
        name: "Smart Clipboard",
        version: "1.0.0",
        description: "Fast, privacy-first clipboard history with source-app tracking, pinning, plain-text copy, and on-device screenshot OCR search.",
        sfSymbol: "doc.on.clipboard",
        sourceURL: nil,
        cleanerRules: nil,
        summary: "Clipboard history with pins and screenshot text search"
    )

    public static let cleanerManifest = VelaPluginManifest(
        id: cleanerPluginId,
        name: "Mac & Dev Cleaner",
        version: "1.1.0",
        description: "Analyzes Mac storage, app caches, logs, developer artifacts, and old installers with plain-English safety guidance.",
        sfSymbol: "wand.and.stars",
        sourceURL: nil,
        cleanerRules: [
            CleanerRule(
                id: "user-caches",
                name: "App Caches",
                category: "Everyday Mac",
                path: "~/Library/Caches",
                safetyNote: "Temporary files apps recreate automatically.",
                impactExplanation: "Safe for everyday use: apps store temporary images and web data here to load faster. Clearing them frees space and never deletes your documents, photos, or passwords. Apps may take a second longer on their very next launch.",
                riskLevel: "safe",
                defaultSelected: false
            ),
            CleanerRule(
                id: "user-logs",
                name: "App & System Logs",
                category: "Everyday Mac",
                path: "~/Library/Logs",
                safetyNote: "Old diagnostic and crash text logs.",
                impactExplanation: "Completely safe: these are plain-text history logs created by apps for troubleshooting. Removing them has zero effect on your apps or personal files.",
                riskLevel: "safe",
                defaultSelected: true
            ),
            CleanerRule(
                id: "downloads-dmg",
                name: "Old App Installers (.dmg)",
                category: "Everyday Mac",
                path: "~/Downloads",
                fileExtensions: ["dmg", "pkg"],
                safetyNote: "Downloaded installer packages in Downloads.",
                impactExplanation: "Review before cleaning: once you have dragged an app into Applications, its .dmg/.pkg installer in Downloads is no longer needed. Uncheck any installer you want to keep for offline backup.",
                riskLevel: "review",
                defaultSelected: false
            ),
            CleanerRule(
                id: "xcode-derived",
                name: "Xcode Build Cache",
                category: "Developer",
                path: "~/Library/Developer/Xcode/DerivedData",
                safetyNote: "Temporary Xcode build artifacts.",
                impactExplanation: "Safe for developers: Xcode regenerates these compiled build files automatically the next time you build a project. Your source code is never touched.",
                riskLevel: "safe",
                defaultSelected: true
            ),
            CleanerRule(
                id: "npm-cache",
                name: "npm Package Cache",
                category: "Developer",
                path: "~/.npm/_cacache",
                safetyNote: "Cached JavaScript packages from npm.",
                impactExplanation: "Safe for developers: npm keeps old downloaded tarballs here. Clearing it will not break installed projects; future `npm install` commands simply re-download packages as needed.",
                riskLevel: "safe",
                defaultSelected: true
            ),
            CleanerRule(
                id: "swiftpm-cache",
                name: "SwiftPM Cache",
                category: "Developer",
                path: "~/Library/Caches/org.swift.swiftpm",
                safetyNote: "Cached Swift package downloads.",
                impactExplanation: "Safe for developers: Swift Package Manager re-fetches dependencies cleanly on your next build if needed.",
                riskLevel: "safe",
                defaultSelected: true
            )
        ],
        summary: "Find caches, logs and old installers"
    )
}
