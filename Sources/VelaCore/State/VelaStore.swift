import AppKit
import Foundation
import Observation

@MainActor
@Observable
public final class VelaStore {
    // MARK: - UI & Notch State
    public var displayMode: NotchDisplayMode = .collapsed {
        didSet {
            if displayMode != oldValue {
                syncHubBluetooth()
                syncBatteryMenuSampling()
            }
        }
    }
    public var selectedTab: HubTab = .activity
    public var isDoNotDisturb: Bool = false
    public var isNotchHidden: Bool = false
    public var activeInlineDrawer: NotchInlineDrawer = .none {
        didSet {
            if activeInlineDrawer != oldValue {
                syncBatteryMenuSampling()
            }
        }
    }
    public var notchShapeStyle: NotchShapeStyle = .notch {
        didSet {
            UserDefaults.standard.set(notchShapeStyle.rawValue, forKey: "vela.notch.shapeStyle")
        }
    }
    public var notchWidthOffset: Double = 0 {
        didSet {
            let clamped = min(max(notchWidthOffset, -60), 340)
            if clamped != notchWidthOffset {
                notchWidthOffset = clamped
                return
            }
            UserDefaults.standard.set(notchWidthOffset, forKey: "vela.notch.widthOffset")
        }
    }
    public var notchHeightOffset: Double = 0 {
        didSet {
            let clamped = min(max(notchHeightOffset, -30), 280)
            if clamped != notchHeightOffset {
                notchHeightOffset = clamped
                return
            }
            UserDefaults.standard.set(notchHeightOffset, forKey: "vela.notch.heightOffset")
        }
    }
    /// Trackpad haptics for user-initiated notch actions (same key `VelaHaptics` reads).
    public var hapticsEnabled: Bool = true {
        didSet { UserDefaults.standard.set(hapticsEnabled, forKey: "vela.haptics.enabled") }
    }
    /// What hovering the collapsed notch does (see `NotchHoverAction`); migrates the old Hover Peek toggle on load.
    public var hoverAction: NotchHoverAction = .expand {
        didSet { UserDefaults.standard.set(hoverAction.rawValue, forKey: NotchHoverAction.defaultsKey) }
    }
    /// Transient hover-open state (never persisted). Set by the notch view, cleared when the hub / card closes.
    public var hubOpenedByHover = false
    public var hubInteracted = false
    public var nowPlayingOpenedByHover = false
    /// Pointer rests on the collapsed notch, as seen by the window (see `HoverGate`).
    public private(set) var isPointerOnNotch = false
    @ObservationIgnored private var hoverGate = HoverGate()
    /// True when a hover must not reopen what was just closed under the pointer.
    public var isHoverParked: Bool { hoverGate.holdsBack }

    public func updateNotchHover(pointerOnNotch: Bool) {
        let hovering = hoverGate.update(isCollapsed: displayMode == .collapsed && !isNotchHidden, pointerOnNotch: pointerOnNotch)
        if hovering != isPointerOnNotch { isPointerOnNotch = hovering }
    }
    private var alertSnooze = AlertSnooze()
    /// Strictly opt-in: when true, Universal Voice Dictation runs a local Apple Intelligence polish pass before pasting.
    public var dictationAIPolishEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(dictationAIPolishEnabled, forKey: "vela.dictation.aiPolishEnabled")
        }
    }
    public private(set) var nowPlaying: NowPlayingInfo?
    public private(set) var nowPlayingStatus: NowPlayingServiceStatus = .stopped
    /// UI state: whether the Liquid Glass Now Playing card is open below the notch.
    public var isNowPlayingCardOpen = false {
        didSet { if !isNowPlayingCardOpen { selectedNowPlayingBundleID = nil } }
    }
    public private(set) var nowPlayingPlayers: [NowPlayingPlayer] = []
    /// User pick in the card's switcher; nil = automatic (the active player).
    public var selectedNowPlayingBundleID: String?
    public var selectedNowPlayingPlayer: NowPlayingPlayer? {
        NowPlayingPresentation.selectedPlayer(in: nowPlayingPlayers, preferredBundleID: selectedNowPlayingBundleID)
    }
    public var nowPlayingWingLayout: NowPlayingWingLayout = .artAndBars {
        didSet { UserDefaults.standard.set(nowPlayingWingLayout.rawValue, forKey: "vela.nowPlaying.wingLayout") }
    }
    public var nowPlayingStyle: NowPlayingStyle = .inNotch {
        didSet { UserDefaults.standard.set(nowPlayingStyle.rawValue, forKey: "vela.nowPlaying.style") }
    }
    public var approvalPromptStyle: ApprovalPromptStyle = .default {
        didSet { UserDefaults.standard.set(approvalPromptStyle.rawValue, forKey: ApprovalPromptStyle.defaultsKey) }
    }
    public var nowPlayingIndicator: NowPlayingIndicator = .stillBars {
        didSet { UserDefaults.standard.set(nowPlayingIndicator.rawValue, forKey: "vela.nowPlaying.indicator") }
    }
    public private(set) var dictationPhase: DictationPhase = .idle
    public private(set) var dictationLiveText: String = ""
    public private(set) var lastDictatedText: String = ""
    public private(set) var dictationAudioLevel: Double = 0
    public var onDictationPluginStateChanged: ((Bool) -> Void)?
    public var onLensPluginStateChanged: ((Bool) -> Void)?
    public var onTrackpadPluginStateChanged: ((Bool) -> Void)?
    public var onLensVisibilityChanged: ((Bool) -> Void)?

    // MARK: - Vela Lens (Spotlight-Style Natural-Language File & Screenshot Search)
    public private(set) var lensIsVisible: Bool = false
    public var lensQuery: String = ""
    public var lensScope: LensScopeFilter = .all
    public private(set) var lensResults: [LensSearchResult] = []
    public var lensSelectedIndex: Int = 0
    public private(set) var lensIntentLabel: String = ""
    public private(set) var lensIsSearching: Bool = false
    public private(set) var lensIndexProgress: LensIndexProgress = LensIndexProgress(indexedCount: 0, isIndexing: false)
    public private(set) var lensIsListening: Bool = false
    public private(set) var lensIsPolishingVoice: Bool = false
    public private(set) var lensAudioLevel: Double = 0
    public private(set) var lensError: String?
    public private(set) var lensStatusNotice: String?
    private let lensSearchService = LensSearchService()
    private var lensIndexTask: Task<Void, Never>?
    private var lensSearchTask: Task<Void, Never>?
    private var lensSilenceTask: Task<Void, Never>?
    private var lensNoticeTask: Task<Void, Never>?
    public var isShowingOnboardingTour: Bool = false
    public var onboardingStep: Int = 0
    public private(set) var hasCompletedOnboardingTour: Bool = false
    public var awayModeEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(awayModeEnabled, forKey: "vela.away.enabled")
            updateIdleMonitoring()
        }
    }
    public var activeTabPeekEnabled: Bool = UserDefaults.standard.bool(forKey: "vela.browsers.activeTabPeek") {
        didSet {
            UserDefaults.standard.set(activeTabPeekEnabled, forKey: "vela.browsers.activeTabPeek")
            if activeTabPeekEnabled {
                refreshActiveTabsOnDemand()
            } else {
                activeTabsByBrowser.removeAll()
            }
        }
    }

    // MARK: - Events, Multi-Chat Sessions & Adapters
    public private(set) var events: [AgentEvent] = []
    public private(set) var sessions: [String: AgentEvent] = [:]
    public private(set) var activeAlert: AgentEvent?
    public private(set) var adapterDescriptors: [AdapterDescriptor] = []
    public private(set) var integrationStatuses: [IntegrationStatus] = []
    public private(set) var isAway: Bool = false

    // MARK: - Browsers
    public private(set) var installedBrowsers: [InstalledBrowser] = []
    public var selectedBrowserId: String?
    public private(set) var activeTabsByBrowser: [String: ActiveBrowserTab] = [:]

    // MARK: - Apple Intelligence Ask Bar
    public var askPrompt: String = ""
    public private(set) var askReply: String?
    public private(set) var isAskRunning: Bool = false
    public private(set) var aiAvailable: Bool = false

    // MARK: - Optional Plugins & Cleaner State
    public private(set) var installedPlugins: [VelaPluginManifest] = [] {
        didSet {
            onDictationPluginStateChanged?(isDictationPluginInstalled)
            onLensPluginStateChanged?(isLensPluginInstalled)
            onTrackpadPluginStateChanged?(isTrackpadPluginInstalled)
        }
    }
    public private(set) var diskSpace: DiskSpaceSummary?
    public private(set) var velaFootprint: VelaFootprint?
    public private(set) var cleanerResults: [CleanerScanItem] = []
    public private(set) var personalFolderCategories: [CleanerScanItem] = []
    public private(set) var spaceMapNodes: [StorageSpaceNode] = []
    public private(set) var customScanFolders: [URL] = []
    public var selectedCleanerEntryURLs: Set<URL> = []
    public private(set) var isScanningCleaner: Bool = false
    public private(set) var isCleaning: Bool = false
    public private(set) var cleanerSummary: String?
    public var cleanerQuestion: String = ""
    public private(set) var cleanerAnswer: String?
    public private(set) var isAnsweringCleanerQuestion: Bool = false
    public private(set) var lastCleanReport: CleanReport?

    // MARK: - Smart Clipboard Plugin State
    public private(set) var clipboardItems: [ClipboardItem] = []
    public var clipboardSearchQuery: String = ""
    public var clipboardPinnedOnly: Bool = false
    public private(set) var clipboardFeedback: String?

    // MARK: - Phone Companion Plugin State (Local QR + Free 5G Encrypted Relays)
    public private(set) var phonePairingToken: String = ""
    public private(set) var phoneChannelId: String = ""
    public private(set) var phoneEncryptionKey: String = ""
    public private(set) var phoneLanURL: String?
    public private(set) var phoneTailscaleURL: String?
    public private(set) var isPhoneServerRunning: Bool = false
    public var ntfyTopic: String = ""
    public var telegramBotToken: String = ""
    public var telegramChatId: String = ""
    public var encryptedWebhookURL: String = ""
    public var onlyForwardPhoneWhenAway: Bool = false {
        didSet {
            UserDefaults.standard.set(onlyForwardPhoneWhenAway, forKey: "vela.phone.onlyWhenAway")
            if onlyForwardPhoneWhenAway && !awayModeEnabled {
                awayModeEnabled = true
            }
        }
    }
    public private(set) var phoneTestStatus: String?
    public private(set) var phoneTestSucceeded: Bool = true
    public private(set) var isSendingPhoneTest: Bool = false

    // MARK: - Power / Charging State
    public var chargingBorderEnabled: Bool = UserDefaults.standard.object(forKey: "vela.charging.border") as? Bool ?? true {
        didSet { UserDefaults.standard.set(chargingBorderEnabled, forKey: "vela.charging.border") }
    }
    public private(set) var powerState: PowerState = PowerState(isPluggedIn: false, isCharging: false, batteryLevel: nil)
    public private(set) var isThunderBurstActive: Bool = false
    public private(set) var chargingSurgeCount: Int = 0
    public private(set) var previewBatteryOverride: (level: Int, isPluggedIn: Bool)? = nil

    // MARK: - Lifecycle, Updates & Optional Power Plugins (Ports, Scratchpad, Git PRs)
    public private(set) var isLaunchAtLoginEnabled: Bool = false
    public private(set) var updateInfo: VelaUpdateInfo?
    public private(set) var updateStatusMessage: String?
    public private(set) var isInstallingUpdate: Bool = false
    public private(set) var updateInstallProgressMessage: String?
    public private(set) var dismissedUpdateVersion: String?
    public private(set) var isCheckingUpdates: Bool = false
    public private(set) var isDisplayAsleep: Bool = false {
        didSet { if isDisplayAsleep != oldValue { syncEyeCare() } }
    }
    public private(set) var isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    public private(set) var listeningPorts: [ListeningPort] = []
    public private(set) var isScanningPorts: Bool = false

    // MARK: System Stats plugin state (sampling policy lives in `StatsSamplingPolicy`)
    /// Latest immutable sample; nil until the first tick after install / while nothing is visible for a long time.
    public private(set) var systemStats: StatsSnapshot?
    public var statsSettings: StatsSettings = .load() {
        didSet {
            guard statsSettings != oldValue else { return }
            statsSettings.save()
            if !statsSettings.publicIPEnabled { publicIP = nil }
            applyStatsSamplingPlan()
        }
    }
    /// Mac & Bluetooth device batteries shown as chips in the expanded hub header (read only while expanded, independent of the Stats plugin).
    public var showHeaderBatteries: Bool = true {
        didSet {
            UserDefaults.standard.set(showHeaderBatteries, forKey: "vela.header.deviceBatteries")
            syncHubBluetooth()
            syncBatteryMenuSampling()
        }
    }
    /// Controls whether experimental / in-development plugins (such as Meeting Transcriber & Speaker Diarization) appear in the `+` Plugins drawer.
    public var showExperimentalPlugins: Bool = false {
        didSet {
            UserDefaults.standard.set(showExperimentalPlugins, forKey: "vela.plugins.experimental")
        }
    }
    public private(set) var hubBluetooth: [StatsBluetoothDevice] = []
    @ObservationIgnored private var hubBluetoothTask: Task<Void, Never>?
    public private(set) var batteryMenuSnapshot: MacBatteryMenuSnapshot?
    public private(set) var isSwitchingEnergyMode: Bool = false
    public private(set) var batteryMenuErrorMessage: String?
    @ObservationIgnored private var batteryMenuRefreshTask: Task<Void, Never>?
    public private(set) var publicIP: String?
    public private(set) var isFetchingPublicIP = false
    /// Stats cards currently scrolled into view (reported by the Stats tab). nil = not reported yet: sample every enabled card.
    @ObservationIgnored public var statsVisibleModules: Set<StatsModule>? {
        didSet { if statsVisibleModules != oldValue, isStatsTabVisible { applyStatsSamplingPlan() } }
    }
    @ObservationIgnored private var statsSampler: StatsSampler?
    @ObservationIgnored private var statsAppHidden = false
    @ObservationIgnored private var statsObservationArmed = false
    @ObservationIgnored private var statsObserversInstalled = false
    @ObservationIgnored private var statsAlertLimiter = StatsAlertLimiter()

    // MARK: Eye Care plugin state (0% CPU when uninstalled or disabled)
    public private(set) var eyeCareSnapshot = EyeCareSnapshot()
    public var eyeCareSettings: EyeCareSettings = .load() {
        didSet {
            guard eyeCareSettings != oldValue else { return }
            eyeCareSettings.save()
            if eyeCareSettings.warmth != oldValue.warmth || eyeCareSettings.applyWarmthToBuiltIn != oldValue.applyWarmthToBuiltIn {
                eyeCareService?.applyWarmth(
                    eyeCareSettings.isEnabled ? eyeCareSettings.warmth : 0,
                    includeBuiltIn: eyeCareSettings.applyWarmthToBuiltIn
                )
            }
            syncEyeCare()
        }
    }
    @ObservationIgnored private var eyeCareService: EyeCareService?
    public private(set) var scratchpadNotes: [ScratchpadNote] = []
    public var scratchpadDraft: String = ""
    public private(set) var scratchpadFeedback: String?
    public private(set) var openPullRequests: [GitPRSummary] = []
    public private(set) var isLoadingPullRequests: Bool = false

    // MARK: - Meeting Transcriber Plugin State (0% CPU until installed)
    public private(set) var detectedMeeting: DetectedMeeting?
    public private(set) var isRecordingMeeting: Bool = false {
        didSet { if isRecordingMeeting != oldValue { syncEyeCare() } }
    }
    public private(set) var meetingStartedAt: Date?
    public private(set) var meetingSegments: [MeetingTranscriptSegment] = []
    public private(set) var liveYouTranscript: String = ""
    public private(set) var liveMeetingTranscript: String = ""
    public private(set) var meetingAudioLevel: Double = 0
    public private(set) var meetingRemoteAudioLevel: Double = 0
    public private(set) var isSystemAudioActive: Bool = false
    public var selectedMeetingTemplate: MeetingNoteTemplate = .general
    public private(set) var isSummarizingMeeting: Bool = false
    public private(set) var meetingStatusMessage: String?
    public private(set) var lastSavedMeetingNote: SavedMeetingNote?
    public let meetingPermissions = MeetingPermissions()
    @ObservationIgnored private let meetingCalendar = MeetingCalendarService()
    public private(set) var systemAudioHealth: SystemAudioHealth = .notStarted
    /// Calendar-derived title of the meeting being (or last) recorded, if any.
    public private(set) var meetingTitle: String?
    /// Attendee display names from the matched calendar event; also feeds the upcoming speaker-naming feature.
    public private(set) var meetingParticipants: [String] = []
    /// User-chosen names keyed by diarization label ("Speaker 2" -> "Dana"); reset per meeting.
    public private(set) var meetingSpeakerNames: [String: String] = [:]
    @ObservationIgnored private var didAutoSuggestSpeaker = false
    public private(set) var upNextEvent: MeetingCalendarEvent?
    @ObservationIgnored private var upNextTask: Task<Void, Never>?

    public var meetingCaptureBanner: MeetingCaptureBanner {
        MeetingCaptureStatus.banner(isRecording: isRecordingMeeting, health: systemAudioHealth)
    }

    // MARK: - Opt-In Agent Handoff Plugin State (0% CPU until installed)
    public private(set) var availableHandoffTargets: [HandoffTarget] = []
    public private(set) var activeHandoffRunId: UUID?
    public private(set) var activeHandoffSessionId: String?
    public private(set) var handoffStatusMessage: String?
    public private(set) var handoffResultsBySessionId: [String: HandoffDispatchResult] = [:]
    public private(set) var liveHandoffOutputBySessionId: [String: String] = [:]
    public private(set) var lastWorkspacePath: String?
    private var activeHandoffTask: Task<Void, Never>?

    // MARK: - Opt-In Focus / Pomodoro Timer Plugin State (`vela-focus`, 0% CPU when idle)
    public private(set) var focusRemainingSeconds: Int = 25 * 60
    public private(set) var focusTotalSeconds: Int = 25 * 60
    public private(set) var isFocusTimerRunning: Bool = false
    public private(set) var isFocusBreakMode: Bool = false
    private var focusTimerTask: Task<Void, Never>?

    // MARK: - Dependencies
    public let registry: AdapterRegistry
    public let integrationManager: IntegrationManager
    public let pluginManager: PluginManager
    public let cleanerService: CleanerService
    public let clipboardService: ClipboardService
    public let browserService: BrowserService
    public let aiService: AppleIntelligenceService
    public let idleMonitor: IdleMonitor
    public let powerMonitor: PowerMonitor
    public let dictationService = UniversalDictationService()
    public let nowPlayingService = NowPlayingService()
    private var dictationResetTask: Task<Void, Never>?
    public let relayDispatcher: RelayDispatcher
    public let approvalBroker: PendingApprovalBroker
    public let lifecycleService: AppLifecycleService
    public let portWatcherService: PortWatcherService
    public let scratchpadService: ScratchpadService
    public let gitStatusService: GitStatusService
    public let meetingService: MeetingTranscriberService
    public let handoffService: AgentHandoffService
    private var phoneServer: PhoneCompanionServer?
    private var gitPollTask: Task<Void, Never>?
    private var notifiedFailingPRKeys: Set<String> = []
    private var meetingPollTask: Task<Void, Never>?
    private var updatePollTask: Task<Void, Never>?
    private var lastNotifiedMeetingApp: String?

    private var autoDismissTask: Task<Void, Never>?
    /// Latest unrelated alert received while an approval prompt was pending; shown once it resolves.
    private var deferredAlert: AgentEvent?
    private var thunderBurstTask: Task<Void, Never>?
    private var alertedLowBatteryThresholds: Set<Int> = []
    private var sessionIngestSeq: [String: UInt64] = [:]
    private var activeSubagentsByRoot: [String: Set<String>] = [:]
    private var pendingDoneTasks: [String: Task<Void, Never>] = [:]
    private var sessionSweepTask: Task<Void, Never>?
    /// Debounce window for Antigravity `.done` hooks so rapid `Stop -> PreInvocation` multi-step bounces never fire premature alerts.
    public var antigravityDoneDebounceNanoseconds: UInt64 = 2_500_000_000

    public init(
        registry: AdapterRegistry = AdapterRegistry(),
        integrationManager: IntegrationManager = IntegrationManager(),
        pluginManager: PluginManager = PluginManager(),
        cleanerService: CleanerService = CleanerService(),
        clipboardService: ClipboardService = ClipboardService(),
        browserService: BrowserService = BrowserService(),
        aiService: AppleIntelligenceService = AppleIntelligenceService(),
        idleMonitor: IdleMonitor = IdleMonitor(),
        powerMonitor: PowerMonitor = PowerMonitor(),
        relayDispatcher: RelayDispatcher = RelayDispatcher(),
        approvalBroker: PendingApprovalBroker = PendingApprovalBroker(),
        lifecycleService: AppLifecycleService = AppLifecycleService(),
        portWatcherService: PortWatcherService = PortWatcherService(),
        scratchpadService: ScratchpadService = ScratchpadService(),
        gitStatusService: GitStatusService = GitStatusService(),
        meetingService: MeetingTranscriberService = MeetingTranscriberService(),
        handoffService: AgentHandoffService = AgentHandoffService()
    ) {
        self.registry = registry
        self.integrationManager = integrationManager
        self.pluginManager = pluginManager
        self.cleanerService = cleanerService
        self.clipboardService = clipboardService
        self.browserService = browserService
        self.aiService = aiService
        self.idleMonitor = idleMonitor
        self.powerMonitor = powerMonitor
        self.relayDispatcher = relayDispatcher
        self.approvalBroker = approvalBroker
        self.lifecycleService = lifecycleService
        self.portWatcherService = portWatcherService
        self.scratchpadService = scratchpadService
        self.gitStatusService = gitStatusService
        self.meetingService = meetingService
        self.handoffService = handoffService
        self.aiAvailable = aiService.isAvailable
        self.powerState = powerMonitor.currentState
        self.isLaunchAtLoginEnabled = lifecycleService.isLaunchAtLoginEnabled

        powerMonitor.start { [weak self] newState in
            guard let self else { return }
            let previousState = self.powerState
            let wasOnExternalPower = previousState.isPluggedIn || previousState.isCharging
            let isNowOnExternalPower = newState.isPluggedIn || newState.isCharging
            self.powerState = newState

            if isNowOnExternalPower || (newState.batteryLevel ?? 100) > 25 {
                self.alertedLowBatteryThresholds.removeAll()
            }

            // Trigger 4.5s full-notch battery fill ONCE per physical plug-in (at any %, including 100%).
            // Do NOT re-trigger ~2s later when USB-C PD / MagSafe finishes wattage negotiation (`isCharging` flips true).
            if PowerState.shouldTriggerPlugInFill(previous: previousState, current: newState) && self.chargingBorderEnabled {
                self.triggerThunderBurst(durationSeconds: 4.5)
            } else if !isNowOnExternalPower {
                if self.chargingBorderEnabled, let level = newState.batteryLevel, level <= 20 {
                    let bucket = level <= 10 ? 10 : 20
                    if !self.alertedLowBatteryThresholds.contains(bucket) {
                        self.alertedLowBatteryThresholds.insert(bucket)
                        self.triggerThunderBurst(durationSeconds: 4.5)
                    }
                } else if wasOnExternalPower {
                    self.stopThunderBurst()
                }
            }
        }

        refreshBrowsers()
        loadPhoneSettings()
        loadNotchAppearanceSettings()
        installPowerAndSleepObservers()
        Task {
            self.adapterDescriptors = await registry.allDescriptors()
            self.integrationStatuses = await integrationManager.autoConnectInstalled()
            self.installedPlugins = await pluginManager.installedPlugins()
            self.syncClipboardWatcher()
            self.syncPhoneCompanionServer()
            await self.applyPhoneRelayConfiguration()
            await self.syncOptionalPowerPlugins()
            await self.checkForUpdates(silent: true)
            self.startPeriodicUpdateChecks()
        }
    }

    // MARK: - Optional Plugin & Cleaner Actions
    public var isCleanerPluginInstalled: Bool {
        installedPlugins.contains(where: { $0.id == BuiltInPluginTemplates.cleanerPluginId })
    }

    public var isClipboardPluginInstalled: Bool {
        installedPlugins.contains(where: { $0.id == BuiltInPluginTemplates.clipboardPluginId })
    }

    public var isPhonePluginInstalled: Bool {
        installedPlugins.contains(where: { $0.id == BuiltInPluginTemplates.phonePluginId })
    }

    public var isPortsPluginInstalled: Bool {
        installedPlugins.contains(where: { $0.id == BuiltInPluginTemplates.portsPluginId })
    }

    public var isScratchpadPluginInstalled: Bool {
        installedPlugins.contains(where: { $0.id == BuiltInPluginTemplates.scratchpadPluginId })
    }

    public var isGitPluginInstalled: Bool {
        installedPlugins.contains(where: { $0.id == BuiltInPluginTemplates.gitPluginId })
    }

    public var isMeetingsPluginInstalled: Bool {
        installedPlugins.contains(where: { $0.id == BuiltInPluginTemplates.meetingsPluginId })
    }

    public var isDiarizationPluginInstalled: Bool {
        installedPlugins.contains(where: { $0.id == BuiltInPluginTemplates.diarizationPluginId })
    }

    public var isHandoffPluginInstalled: Bool {
        installedPlugins.contains(where: { $0.id == BuiltInPluginTemplates.handoffPluginId })
    }

    public var isFocusPluginInstalled: Bool {
        installedPlugins.contains(where: { $0.id == BuiltInPluginTemplates.focusPluginId })
    }

    public var isNowPlayingPluginInstalled: Bool {
        installedPlugins.contains(where: { $0.id == BuiltInPluginTemplates.nowPlayingPluginId })
    }

    public var isStatsPluginInstalled: Bool {
        installedPlugins.contains(where: { $0.id == BuiltInPluginTemplates.statsPluginId })
    }

    public var isEyeCarePluginInstalled: Bool {
        installedPlugins.contains(where: { $0.id == BuiltInPluginTemplates.eyeCarePluginId })
    }

    public var isDictationPluginInstalled: Bool {
        installedPlugins.contains(where: { $0.id == BuiltInPluginTemplates.dictationPluginId })
    }

    public var isLensPluginInstalled: Bool {
        installedPlugins.contains(where: { $0.id == BuiltInPluginTemplates.lensPluginId })
    }

    public var isTrackpadPluginInstalled: Bool {
        installedPlugins.contains(where: { $0.id == BuiltInPluginTemplates.trackpadPluginId })
    }

    // MARK: - Vela Lens (⌃S Natural-Language File & Screenshot Search + ⌘S Voice)

    public var selectedLensResult: LensSearchResult? {
        guard lensResults.indices.contains(lensSelectedIndex) else { return lensResults.first }
        return lensResults[lensSelectedIndex]
    }

    public func toggleLens(autoStartVoice: Bool = false) {
        if lensIsVisible {
            if autoStartVoice && !lensIsListening {
                toggleLensVoice()
            } else {
                dismissLens()
            }
            return
        }
        openLens(autoStartVoice: autoStartVoice)
    }

    public func openLens(autoStartVoice: Bool = false) {
        lensSearchTask?.cancel()
        lensSilenceTask?.cancel()
        lensNoticeTask?.cancel()

        if displayMode != .collapsed {
            collapse()
        }

        lensQuery = ""
        lensScope = .all
        lensSelectedIndex = 0
        lensError = nil
        lensStatusNotice = nil
        lensIsListening = false
        lensIsPolishingVoice = false
        lensAudioLevel = 0
        lensIsVisible = true
        onLensVisibilityChanged?(true)

        if autoStartVoice {
            startLensVoice()
        }

        // Immediately show recent indexed screenshots/files, and incrementally index any new ones in background
        runLensSearch(immediate: true)
        syncLensIndexInBackground()
    }

    public func dismissLens() {
        lensSearchTask?.cancel()
        lensSilenceTask?.cancel()
        lensNoticeTask?.cancel()

        if lensIsListening {
            lensIsListening = false
            lensAudioLevel = 0
            let svc = self.dictationService
            Task { await svc.cancel() }
        }

        lensIsSearching = false
        lensIsPolishingVoice = false
        lensIsVisible = false
        LensThumbnailCache.shared.clear()
        onLensVisibilityChanged?(false)
    }

    public func syncLensIndexInBackground() {
        guard lensIndexTask == nil || lensIndexTask?.isCancelled == true else { return }
        let service = self.lensSearchService
        lensIndexTask = Task { [weak self] in
            await service.syncIndex { progress in
                await MainActor.run {
                    self?.lensIndexProgress = progress
                }
            }
            await MainActor.run {
                guard let self else { return }
                self.lensIndexTask = nil
                if self.lensIsVisible {
                    self.runLensSearch(immediate: true)
                }
            }
        }
    }

    public func toggleLensVoice() {
        if lensIsListening {
            Task { [weak self] in
                await self?.finishLensVoiceAndSearch()
            }
        } else {
            startLensVoice()
        }
    }

    private func startLensVoice() {
        guard !lensIsListening, !lensIsPolishingVoice else { return }
        lensSilenceTask?.cancel()
        lensError = nil
        lensAudioLevel = 0

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dictationService.startListening(
                    onTranscript: { [weak self] text in
                        guard let self, self.lensIsListening else { return }
                        self.lensQuery = text
                        self.scheduleLensVoiceSilenceSubmit()
                    },
                    onAudioLevel: { [weak self] level in
                        guard let self, self.lensIsListening else { return }
                        self.lensAudioLevel = level
                    }
                )
                // Closed while the microphone was starting (or while macOS asked for permission): switch it off again.
                guard self.lensIsVisible else {
                    await self.dictationService.cancel()
                    return
                }
                self.lensIsListening = true
            } catch {
                self.lensIsListening = false
                self.lensError = error.localizedDescription
            }
        }
    }

    private func scheduleLensVoiceSilenceSubmit() {
        lensSilenceTask?.cancel()
        let currentText = lensQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard currentText.count >= 2 else { return }
        lensSilenceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_250_000_000)
            guard !Task.isCancelled else { return }
            self?.lensSilenceTask = nil // or finishing would cancel the very task it runs in
            await self?.finishLensVoiceAndSearch()
        }
    }

    private func finishLensVoiceAndSearch() async {
        lensSilenceTask?.cancel()
        guard lensIsListening else { return }
        lensIsListening = false
        lensAudioLevel = 0

        let raw = await dictationService.stopAndFinalize().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }

        lensIsPolishingVoice = true
        let polished = await aiService.polishDictatedText(raw)
        lensIsPolishingVoice = false

        let finalQuery = polished.trimmingCharacters(in: .whitespacesAndNewlines)
        lensQuery = finalQuery.isEmpty ? raw : finalQuery
        runLensSearch(immediate: true)
    }

    public func setLensScope(_ scope: LensScopeFilter) {
        lensScope = scope
        runLensSearch(immediate: true)
    }

    public func runLensSearch(immediate: Bool = false) {
        lensSearchTask?.cancel()
        let query = lensQuery
        let scope = lensScope
        let service = self.lensSearchService
        let ai = self.aiService

        lensSearchTask = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(nanoseconds: 220_000_000)
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.lensIsSearching = true
                self?.lensError = nil
            }
            let outcome = await service.search(query: query, scope: scope, aiService: ai)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.lensIntentLabel = outcome.parsed.intentLabel
                self.lensResults = outcome.results
                self.lensSelectedIndex = 0
                self.lensIsSearching = false
            }
        }
    }

    public func moveLensSelection(delta: Int) {
        guard !lensResults.isEmpty else { return }
        let next = (lensSelectedIndex + delta + lensResults.count) % lensResults.count
        lensSelectedIndex = next
    }

    public func openLensResult(_ result: LensSearchResult? = nil) {
        guard let target = result ?? selectedLensResult else { return }
        let url = URL(fileURLWithPath: target.path)
        NSWorkspace.shared.open(url)
        dismissLens()
    }

    public func revealLensResultInFinder(_ result: LensSearchResult? = nil) {
        guard let target = result ?? selectedLensResult else { return }
        let url = URL(fileURLWithPath: target.path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
        showLensNotice("Revealed in Finder")
    }

    public func copyLensResult(_ result: LensSearchResult? = nil) {
        guard let target = result ?? selectedLensResult else { return }
        let url = URL(fileURLWithPath: target.path)
        let pb = NSPasteboard.general
        pb.clearContents()
        if target.isVisualImage, let img = NSImage(contentsOf: url) {
            pb.writeObjects([img, url as NSURL])
            showLensNotice("Copied screenshot")
        } else {
            pb.setString(target.path, forType: .string)
            showLensNotice("Copied path")
        }
    }

    private func showLensNotice(_ message: String) {
        lensNoticeTask?.cancel()
        lensStatusNotice = message
        lensNoticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            self?.lensStatusNotice = nil
        }
    }

    // MARK: - Universal On-Device Voice Dictation (⌥D)
    @ObservationIgnored private var isStartingDictation = false
    @ObservationIgnored private var isFinishingDictation = false

    public func toggleUniversalDictation() {
        dictationResetTask?.cancel()

        if case .listening = dictationPhase {
            guard !isFinishingDictation else { return } // a second press would paste the text twice
            isFinishingDictation = true
            Task { [weak self] in
                await self?.finishUniversalDictation()
                self?.isFinishingDictation = false
            }
            return
        }

        if isStartingDictation {
            cancelUniversalDictation()
            return
        }

        if case .polishing = dictationPhase {
            return
        }

        // Collapse hub if open so the user's target app stays in focus while dictating
        if displayMode != .collapsed {
            collapse()
        }
        if isNotchHidden {
            isNotchHidden = false
        }

        dictationLiveText = ""
        dictationAudioLevel = 0
        isStartingDictation = true
        Task { [weak self] in
            guard let self else { return }
            do {
                let engine = try await self.dictationService.startListening(
                    onTranscript: { [weak self] text in
                        self?.dictationLiveText = text
                    },
                    onAudioLevel: { [weak self] level in
                        self?.dictationAudioLevel = level
                    }
                )
                guard self.isStartingDictation else { // cancelled while the microphone was starting
                    await self.dictationService.cancel()
                    return
                }
                self.isStartingDictation = false
                self.dictationPhase = .listening(engine: engine)
            } catch {
                self.isStartingDictation = false
                self.dictationPhase = .error(error.localizedDescription)
                self.scheduleDictationReset(afterSeconds: 3.2)
            }
        }
    }

    public func cancelUniversalDictation() {
        dictationResetTask?.cancel()
        isStartingDictation = false
        Task { [weak self] in
            await self?.dictationService.cancel()
            await MainActor.run { [weak self] in
                self?.dictationLiveText = ""
                self?.dictationAudioLevel = 0
                self?.dictationPhase = .idle
            }
        }
    }

    public func requestDictationAccessibility() {
        UniversalDictationService.requestAccessibilityPermissionPrompt()
    }

    public func copyLastDictatedText() {
        let trimmed = lastDictatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(trimmed, forType: .string)
        let preview = trimmed.count > 44 ? String(trimmed.prefix(44)) + "…" : trimmed
        dictationPhase = .inserted(preview: preview, autoPasted: false)
        scheduleDictationReset(afterSeconds: 2.4)
    }

    private func finishUniversalDictation() async {
        let rawText = await dictationService.stopAndFinalize()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        dictationAudioLevel = 0

        guard !rawText.isEmpty else {
            dictationPhase = .idle
            dictationLiveText = ""
            return
        }

        let finalText: String
        if dictationAIPolishEnabled && aiAvailable {
            dictationPhase = .polishing
            finalText = await aiService.polishDictatedText(rawText)
        } else {
            finalText = rawText
        }

        dictationLiveText = finalText
        lastDictatedText = finalText
        let autoPasted = dictationService.insertIntoFocusedApp(finalText)
        let preview = finalText.count > 44 ? String(finalText.prefix(44)) + "…" : finalText
        dictationPhase = .inserted(preview: preview, autoPasted: autoPasted)
        scheduleDictationReset(afterSeconds: autoPasted ? 2.4 : 3.0)
    }

    private func scheduleDictationReset(afterSeconds seconds: Double) {
        dictationResetTask?.cancel()
        let nanos = UInt64(seconds * 1_000_000_000)
        dictationResetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.dictationPhase = .idle
                self?.dictationLiveText = ""
            }
        }
    }

    public var visibleTabs: [HubTab] {
        var tabs: [HubTab] = [.activity, .browsers, .ask]
        if isClipboardPluginInstalled { tabs.append(.clipboard) }
        if isMeetingsPluginInstalled { tabs.append(.meetings) }
        if isPortsPluginInstalled { tabs.append(.ports) }
        if isScratchpadPluginInstalled { tabs.append(.notes) }
        if isCleanerPluginInstalled { tabs.append(.clean) }
        if isStatsPluginInstalled { tabs.append(.stats) }
        if isEyeCarePluginInstalled { tabs.append(.eyeCare) }
        return tabs
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        isLaunchAtLoginEnabled = lifecycleService.setLaunchAtLogin(enabled)
    }

    public var shouldShowUpdateBanner: Bool {
        guard let info = updateInfo, info.isUpdateAvailable else { return false }
        return dismissedUpdateVersion != info.latestVersion
    }

    public func dismissUpdateBanner() {
        dismissedUpdateVersion = updateInfo?.latestVersion
    }

    private func startPeriodicUpdateChecks() {
        updatePollTask?.cancel()
        updatePollTask = Task { [weak self] in
            while !Task.isCancelled {
                // Check silently every 6 hours (0% CPU while sleeping)
                try? await Task.sleep(nanoseconds: 21_600_000_000_000)
                guard !Task.isCancelled else { break }
                _ = await self?.checkForUpdates(silent: true)
            }
        }
    }

    @discardableResult
    public func checkForUpdates(silent: Bool = false) async -> VelaUpdateInfo? {
        guard !isCheckingUpdates else { return updateInfo }
        isCheckingUpdates = true
        if !silent {
            updateStatusMessage = "Checking GitHub Releases…"
        }
        let info = await lifecycleService.checkForUpdates()
        if let info {
            updateInfo = info
            if info.isUpdateAvailable {
                updateStatusMessage = "New update available: Vela v\(info.latestVersion)"
                let notifiedKey = "vela.update.lastNotifiedVersion"
                if UserDefaults.standard.string(forKey: notifiedKey) != info.latestVersion {
                    UserDefaults.standard.set(info.latestVersion, forKey: notifiedKey)
                    let updateEvent = AgentEvent(
                        sessionId: "vela-update:\(info.latestVersion)",
                        adapterId: "antigravity",
                        sourceName: "Vela Update",
                        status: .done,
                        title: "Vela v\(info.latestVersion) Available",
                        message: "New version is ready. Click Open to download the latest DMG.",
                        actionURL: info.downloadURL,
                        priority: .normal
                    )
                    await commitIngestedEvent(updateEvent)
                }
            } else if !silent {
                updateStatusMessage = "You're up to date (v\(info.currentVersion))"
            }
        } else if !silent {
            updateStatusMessage = "Couldn't reach GitHub Releases"
        }
        isCheckingUpdates = false
        return info
    }

    // MARK: - Local Dev Ports Plugin
    public func refreshListeningPorts() async {
        guard isPortsPluginInstalled, !isScanningPorts else { return }
        isScanningPorts = true
        listeningPorts = await portWatcherService.scanListeningPorts()
        isScanningPorts = false
    }

    public func killListeningPort(_ item: ListeningPort) async {
        _ = portWatcherService.killProcess(pid: item.pid)
        try? await Task.sleep(nanoseconds: 250_000_000)
        await refreshListeningPorts()
    }

    // MARK: - Voice Scratchpad Plugin
    public func saveScratchpadDraft() async {
        let trimmed = scratchpadDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let note = ScratchpadNote(text: trimmed)
        scratchpadNotes = await scratchpadService.saveNotes([note] + scratchpadNotes)
        scratchpadDraft = ""
        showScratchpadFeedback("Saved note")
    }

    public func copyScratchpadNote(_ note: ScratchpadNote) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(note.text, forType: .string)
        showScratchpadFeedback("Copied prompt")
    }

    public func togglePinScratchpadNote(_ note: ScratchpadNote) async {
        guard let idx = scratchpadNotes.firstIndex(where: { $0.id == note.id }) else { return }
        scratchpadNotes[idx].isPinned.toggle()
        scratchpadNotes = await scratchpadService.saveNotes(scratchpadNotes)
    }

    public func deleteScratchpadNote(_ note: ScratchpadNote) async {
        scratchpadNotes.removeAll { $0.id == note.id }
        scratchpadNotes = await scratchpadService.saveNotes(scratchpadNotes)
    }

    private func showScratchpadFeedback(_ message: String) {
        scratchpadFeedback = message
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await MainActor.run { self?.scratchpadFeedback = nil }
        }
    }

    // MARK: - Git & PR Status Plugin
    public func refreshOpenPullRequests() async {
        guard isGitPluginInstalled, !isLoadingPullRequests else { return }
        isLoadingPullRequests = true
        let fetched = await gitStatusService.fetchOpenPRs()
        isLoadingPullRequests = false
        // Offline, or `gh` failed: keep what is shown, or every known CI failure would alert again after a wake.
        guard let fetched else { return }
        openPullRequests = fetched
        await evaluatePullRequestCIAlerts(for: fetched)
    }

    /// Surfaces a Notch `.error` alert whenever an open/draft PR's CI checks fail,
    /// deduplicating repeated polls until the PR recovers and fails again.
    public func evaluatePullRequestCIAlerts(for prs: [GitPRSummary]) async {
        let activeFailing = prs.filter { ($0.state == .open || $0.state == .draft) && $0.ciState == .failing }
        let failingKeys = Set(activeFailing.map { "\($0.repoName)#\($0.number)" })

        // Clear keys for PRs that recovered or were merged/closed so future regressions alert again
        notifiedFailingPRKeys = notifiedFailingPRKeys.intersection(failingKeys)

        for pr in activeFailing {
            let key = "\(pr.repoName)#\(pr.number)"
            guard !notifiedFailingPRKeys.contains(key) else { continue }
            notifiedFailingPRKeys.insert(key)

            let summary = GitCIFailureSummary(
                repoName: pr.repoName,
                prNumber: pr.number,
                prTitle: pr.title,
                passedCount: pr.passedChecksCount,
                totalCount: max(pr.totalChecksCount, 1),
                failedCheckName: pr.failedCheckName,
                failedCheckURL: pr.failedCheckURL,
                failingPRCount: activeFailing.count
            )
            let ciEvent = AgentEvent(
                sessionId: "github-ci:\(key)",
                adapterId: "github-ci",
                sourceName: "GitHub CI",
                status: .error,
                title: "#\(pr.number) \(pr.title)",
                message: pr.failedCheckName ?? "Check failed on \(pr.repoName)",
                actionURL: pr.failedCheckURL ?? pr.url,
                priority: .urgent,
                ciSummary: summary
            )
            await commitIngestedEvent(ciEvent)
        }
    }

    private func syncOptionalPowerPlugins() async {
        if isScratchpadPluginInstalled {
            scratchpadNotes = await scratchpadService.loadNotes()
        } else {
            scratchpadNotes.removeAll()
        }
        if isPortsPluginInstalled {
            Task { await refreshListeningPorts() }
        } else {
            listeningPorts.removeAll()
        }
        gitPollTask?.cancel()
        gitPollTask = nil
        if isGitPluginInstalled {
            gitPollTask = Task { [weak self] in
                while !Task.isCancelled {
                    if self?.isDisplayAsleep != true { await self?.refreshOpenPullRequests() }
                    try? await Task.sleep(for: .seconds(self?.isLowPowerMode == true ? 180 : 90), tolerance: .seconds(15))
                }
            }
        } else {
            openPullRequests.removeAll()
        }

        if isHandoffPluginInstalled {
            refreshAvailableHandoffTargets()
        } else {
            availableHandoffTargets.removeAll()
            cancelAllHandoffs()
        }

        if !isFocusPluginInstalled {
            stopFocusTimer()
        }

        syncNowPlayingService()
        syncSystemStats()
        syncEyeCare()

        meetingPollTask?.cancel()
        meetingPollTask = nil
        if isMeetingsPluginInstalled {
            if meetingSegments.isEmpty, let recovered = MeetingTranscriberService.loadActiveCheckpoint() {
                meetingSegments = recovered.segments
                meetingStartedAt = recovered.startedAt
                meetingTitle = recovered.meetingTitle
                meetingParticipants = recovered.participants ?? []
                meetingSpeakerNames = MeetingSpeakerNaming.namesByLabel(recovered.segments)
                meetingStatusMessage = "Recovered unsaved \(recovered.meetingApp) transcript — click Save to Apple Notes."
            }
            scanForActiveMeeting()
            meetingPollTask = Task { [weak self] in
                while !Task.isCancelled {
                    let sleepNs: UInt64 = (self?.isLowPowerMode == true) ? 24_000_000_000 : 12_000_000_000
                    try? await Task.sleep(nanoseconds: sleepNs)
                    guard !Task.isCancelled else { break }
                    if self?.isDisplayAsleep == true { continue }
                    await MainActor.run {
                        self?.scanForActiveMeeting()
                    }
                }
            }
        } else {
            stopMeetingRecordingImmediately()
            detectedMeeting = nil
            meetingSegments.removeAll()
            liveYouTranscript = ""
            liveMeetingTranscript = ""
            meetingStatusMessage = nil
        }
    }

    // MARK: - Now Playing (opt-in plugin; push-based, no polling)

    private func syncNowPlayingService() {
        if isNowPlayingPluginInstalled {
            nowPlayingService.onUpdate = { [weak self] info in self?.nowPlaying = info }
            nowPlayingService.onStatusChange = { [weak self] status in self?.nowPlayingStatus = status }
            nowPlayingService.onPlayersUpdate = { [weak self] players in
                guard let self else { return }
                self.nowPlayingPlayers = players
                self.selectedNowPlayingBundleID = NowPlayingPresentation.reconciledSelection(self.selectedNowPlayingBundleID, in: players)
            }
            nowPlayingService.start()
        } else {
            nowPlayingService.stop()
            nowPlayingService.onUpdate = nil
            nowPlayingService.onStatusChange = nil
            nowPlayingService.onPlayersUpdate = nil
            nowPlayingPlayers = []
            selectedNowPlayingBundleID = nil
            nowPlaying = nil
            nowPlayingStatus = .stopped
        }
    }

    // MARK: - Header device batteries (no timer while the hub is collapsed)

    private func syncHubBluetooth() {
        guard showHeaderBatteries, displayMode == .expandedHub else {
            hubBluetoothTask?.cancel()
            hubBluetoothTask = nil
            if !hubBluetooth.isEmpty { hubBluetooth = [] }
            return
        }
        guard hubBluetoothTask == nil else { return }
        hubBluetoothTask = Task { [weak self] in
            while !Task.isCancelled {
                if self?.isDisplayAsleep != true {
                    let devices = await Task.detached(priority: .utility) { BluetoothBatteryReader.read() }.value
                    guard !Task.isCancelled else { return }
                    self?.hubBluetooth = devices
                }
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }

    // MARK: - Hover-Expanded macOS Battery Menu & Significant Energy (0% CPU while collapsed)

    private func syncBatteryMenuSampling() {
        guard showHeaderBatteries, displayMode == .expandedHub else {
            batteryMenuRefreshTask?.cancel()
            batteryMenuRefreshTask = nil
            batteryMenuErrorMessage = nil
            return
        }

        // When the Battery drawer is actively open, refresh every 4s; when only the header chip is visible,
        // perform a single detached snapshot read with zero ongoing timer.
        batteryMenuRefreshTask?.cancel()
        if activeInlineDrawer == .battery {
            batteryMenuRefreshTask = Task { [weak self] in
                while !Task.isCancelled {
                    if self?.isDisplayAsleep != true {
                        let snap = await Task.detached(priority: .userInitiated) {
                            MacBatteryMenuService.readSnapshot()
                        }.value
                        guard !Task.isCancelled else { return }
                        self?.batteryMenuSnapshot = snap
                    }
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                }
            }
        } else {
            batteryMenuRefreshTask = Task { [weak self] in
                guard self?.isDisplayAsleep != true else { return }
                let snap = await Task.detached(priority: .utility) {
                    MacBatteryMenuService.readSnapshot()
                }.value
                guard !Task.isCancelled else { return }
                self?.batteryMenuSnapshot = snap
            }
        }
    }

    public func refreshBatteryMenuNow() {
        Task { [weak self] in
            let snap = await Task.detached(priority: .userInitiated) {
                MacBatteryMenuService.readSnapshot()
            }.value
            self?.batteryMenuSnapshot = snap
        }
    }

    public func selectMacEnergyMode(_ mode: MacEnergyMode) {
        guard !isSwitchingEnergyMode else { return }
        let onAC = batteryMenuSnapshot?.isPluggedIn ?? powerState.isPluggedIn
        if batteryMenuSnapshot?.activeEnergyMode == mode { return }
        isSwitchingEnergyMode = true
        batteryMenuErrorMessage = nil

        Task { [weak self] in
            let result = await MacBatteryMenuService.setEnergyMode(mode, onAC: onAC)
            let fresh = await Task.detached(priority: .userInitiated) {
                MacBatteryMenuService.readSnapshot()
            }.value
            guard let self else { return }
            self.isSwitchingEnergyMode = false
            self.batteryMenuSnapshot = fresh
            if !result.ok, let err = result.error {
                self.batteryMenuErrorMessage = err
            }
        }
    }

    public func enableOneClickEnergyMode() {
        guard !isSwitchingEnergyMode else { return }
        isSwitchingEnergyMode = true
        batteryMenuErrorMessage = nil

        Task { [weak self] in
            let result = await MacBatteryMenuService.enableOneClickEnergyModeSwitching()
            let fresh = await Task.detached(priority: .userInitiated) {
                MacBatteryMenuService.readSnapshot()
            }.value
            guard let self else { return }
            self.isSwitchingEnergyMode = false
            self.batteryMenuSnapshot = fresh
            if !result.ok, let err = result.error {
                self.batteryMenuErrorMessage = err
            }
        }
    }

    public func dimDisplayFromBatteryMenu() {
        _ = MacBatteryMenuService.dimBuiltInDisplay(to: 0.72)
        refreshBatteryMenuNow()
    }

    public func activateSignificantEnergyApp(bundleIdentifier: String, pid: pid_t) {
        if let app = NSRunningApplication(processIdentifier: pid)
            ?? NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleIdentifier }) {
            app.activate()
            collapse()
        }
    }

    public func openSystemBatterySettings() {
        NSWorkspace.shared.open(MacBatteryMenuService.batterySettingsURL)
        collapse()
    }

    // MARK: - System Stats (opt-in plugin; timer exists only while something shows stats)

    public var isStatsTabVisible: Bool { displayMode == .expandedHub && selectedTab == .stats }

    /// Collapsed-notch text for the chosen metric, or nil when the indicator is off / not collapsed / no data yet.
    public var statsMiniText: String? {
        guard isStatsPluginInstalled, statsSettings.miniIndicatorEnabled, displayMode == .collapsed else { return nil }
        return statsSettings.miniMetric.text(for: systemStats)
    }

    private func syncSystemStats() {
        if isStatsPluginInstalled {
            installStatsObserversIfNeeded()
            armStatsObservation()
            applyStatsSamplingPlan()
        } else {
            statsSampler?.apply(plan: nil, modules: [])
            statsSampler = nil
            systemStats = nil
            publicIP = nil
        }
    }

    private func installStatsObserversIfNeeded() {
        guard !statsObserversInstalled else { return }
        statsObserversInstalled = true
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.statsAppHidden = true; self?.applyStatsSamplingPlan() }
        }
        nc.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.statsAppHidden = false; self?.applyStatsSamplingPlan() }
        }
    }

    /// Re-evaluates the sampling plan whenever visibility inputs change (observation fires before the change lands, so hop a turn).
    private func armStatsObservation() {
        guard !statsObservationArmed else { return }
        statsObservationArmed = true
        withObservationTracking {
            _ = displayMode; _ = selectedTab; _ = isDisplayAsleep; _ = installedPlugins
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.statsObservationArmed = false
                if self.isStatsPluginInstalled { self.armStatsObservation() }
                self.applyStatsSamplingPlan()
            }
        }
    }

    private func applyStatsSamplingPlan() {
        guard isStatsPluginInstalled else { statsSampler?.apply(plan: nil, modules: []); return }
        let miniShowing = statsSettings.miniIndicatorEnabled && displayMode == .collapsed
        let plan = StatsSamplingPolicy.plan(
            installed: true, displayLive: !isDisplayAsleep && !statsAppHidden,
            tabVisible: isStatsTabVisible, miniIndicatorShowing: miniShowing, alertsEnabled: statsSettings.alertsEnabled,
            refresh: statsSettings.refresh)
        var modules: Set<StatsModule> = []
        if isStatsTabVisible {
            // Only cards that are enabled AND on screen are sampled; off-screen cards keep their last value.
            modules = StatsCadence.modulesToSample(enabled: statsSettings.enabledModules, visible: statsVisibleModules)
        } else {
            // Only what the indicator and alerts need: sensors/top processes stay off while the tab is hidden.
            if miniShowing {
                switch statsSettings.miniMetric {
                case .cpu: modules.insert(.cpu)
                case .memory: modules.insert(.memory)
                case .network: modules.insert(.network)
                case .temperature: modules.insert(.sensors)
                }
            }
            if statsSettings.alertsEnabled { modules.formUnion([.memory, .disk]) }
        }
        if statsSampler == nil {
            statsSampler = StatsSampler { [weak self] snap in
                Task { @MainActor in self?.receiveStats(snap) }
            }
        }
        statsSampler?.apply(plan: plan, modules: modules)
    }

    // MARK: - Eye Care (opt-in plugin; 0% CPU when uninstalled or disabled)

    public var eyeCareMiniText: String? {
        guard isEyeCarePluginInstalled, eyeCareSettings.isEnabled, eyeCareSettings.miniIndicatorEnabled, displayMode == .collapsed else {
            return nil
        }
        if eyeCareSnapshot.isResting {
            return "Rest \(eyeCareSnapshot.restSecondsRemaining)s"
        }
        let mins = max(1, (eyeCareSnapshot.breakSecondsRemaining + 59) / 60)
        if let lux = eyeCareSnapshot.lux {
            return "\(Int(lux.rounded()))lx · \(mins)m"
        }
        return "Eye · \(mins)m"
    }

    private func syncEyeCare() {
        guard isEyeCarePluginInstalled && eyeCareSettings.isEnabled else {
            eyeCareService?.stop(restoreGamma: true)
            if !isEyeCarePluginInstalled {
                eyeCareService = nil
                eyeCareSnapshot = EyeCareSnapshot()
            }
            return
        }
        if eyeCareService == nil {
            let svc = EyeCareService()
            svc.onSnapshot = { [weak self] snap in
                self?.eyeCareSnapshot = snap
            }
            svc.onAlert = { [weak self] id, title, message in
                guard let self, self.isEyeCarePluginInstalled, self.eyeCareSettings.isEnabled else { return }
                let event = AgentEvent(
                    sessionId: "vela-eyecare:\(id)",
                    adapterId: "terminal",
                    sourceName: "Vela Eye Care",
                    status: .needsAttention,
                    title: title,
                    message: message
                )
                Task { await self.ingest(event: event) }
            }
            eyeCareService = svc
        }
        eyeCareService?.updateSettings(
            eyeCareSettings,
            installed: true,
            isDisplayAsleep: isDisplayAsleep,
            isRecordingMeeting: isRecordingMeeting,
            idleSecondsProvider: { [weak self] in self?.idleMonitor.currentIdleSeconds() ?? 0 }
        )
    }

    public func setEyeCareBrightness(_ value: Int) {
        let clamped = max(0, min(100, value))
        if eyeCareSettings.mode == .autoSync {
            eyeCareSettings.mode = .manual
        }
        eyeCareSettings.brightness = clamped
        eyeCareService?.setManualBrightness(clamped)
    }

    public func setEyeCareContrast(_ value: Int) {
        let clamped = max(0, min(100, value))
        eyeCareSettings.contrast = clamped
        eyeCareService?.setManualContrast(clamped)
    }

    public func applyEyeCarePreset(_ preset: EyeCarePreset) {
        let v = preset.values
        eyeCareSettings.mode = .manual
        eyeCareSettings.brightness = v.brightness
        eyeCareSettings.contrast = v.contrast
        eyeCareSettings.warmth = v.warmth
        eyeCareService?.setManualBrightness(v.brightness)
        eyeCareService?.setManualContrast(v.contrast)
        eyeCareService?.applyWarmth(
            eyeCareSettings.isEnabled ? v.warmth : 0,
            includeBuiltIn: eyeCareSettings.applyWarmthToBuiltIn
        )
    }

    public func startEyeCareBreakNow() {
        eyeCareService?.startBreakNow(intervalMinutes: eyeCareSettings.breakIntervalMinutes)
    }

    public func snoozeEyeCareBreak() {
        eyeCareService?.snoozeBreak(minutes: 5)
    }

    public func resetEyeCareBreak() {
        eyeCareService?.resetBreak(intervalMinutes: eyeCareSettings.breakIntervalMinutes)
    }

    public func refreshEyeCareDisplays() {
        eyeCareService?.refreshDisplays()
    }

    private func receiveStats(_ snap: StatsSnapshot) {
        guard isStatsPluginInstalled else { return }
        systemStats = snap
        guard statsSettings.alertsEnabled else { return }
        for kind in StatsAlertEvaluator.conditions(snap) where statsAlertLimiter.shouldFire(kind) {
            let event = AgentEvent(
                sessionId: "vela-stats:\(kind.rawValue)",
                adapterId: "terminal",
                sourceName: "Vela Stats",
                status: .needsAttention,
                title: kind.title,
                message: "Open the Stats tab for details."
            )
            Task { await ingest(event: event) }
        }
    }

    /// On demand only (user tapped Show, and opted in). Never polled.
    public func fetchPublicIP() async {
        guard statsSettings.publicIPEnabled, !isFetchingPublicIP else { return }
        isFetchingPublicIP = true
        publicIP = await StatsPublicIP.fetch()
        isFetchingPublicIP = false
    }

    public func nowPlayingCommand(_ command: NowPlayingCommand) {
        guard isNowPlayingPluginInstalled else { return }
        // Optimistic update; the MediaRemote stream corrects it.
        if var info = nowPlaying {
            switch command {
            case .toggle, .play, .pause:
                let target: Bool
                switch command {
                case .play: target = true
                case .pause: target = false
                default: target = !info.isPlaying
                }
                info.elapsedAtSample = info.elapsed(at: Date())
                info.sampleDate = Date()
                info.isPlaying = target
                if target && info.rate == 0 { info.rate = 1 }
                nowPlaying = info
            case .next, .previous:
                info.isPlaying = true
                info.elapsedAtSample = 0
                info.sampleDate = Date()
                if info.rate == 0 { info.rate = 1 }
                nowPlaying = info
            case .seek(let t):
                info.elapsedAtSample = t
                info.sampleDate = Date()
                nowPlaying = info
            }
        }
        nowPlayingService.send(command)
    }

    // MARK: - Meeting Transcriber Actions
    public func scanForActiveMeeting() {
        guard isMeetingsPluginInstalled else { return }
        let browserURLs = activeTabsByBrowser.values.compactMap { $0.url?.absoluteString }
        let found = meetingService.detectActiveMeeting(browserURLs: browserURLs)
        detectedMeeting = found

        if let found, !isRecordingMeeting, lastNotifiedMeetingApp != found.appName {
            lastNotifiedMeetingApp = found.appName
            let notice = AgentEvent(
                sessionId: "vela-meetings:\(found.appName)",
                adapterId: "terminal",
                sourceName: "Vela Meetings",
                status: .needsAttention,
                title: "\(found.appName) detected",
                message: "Open Meet tab to transcribe on-device & save to Apple Notes."
            )
            Task { await ingest(event: notice) }
        } else if found == nil {
            lastNotifiedMeetingApp = nil
        }
    }

    // MARK: Meeting permissions & calendar

    /// Called when the Meetings tab appears: refresh permission state and the calendar "up next" line.
    public func meetingsTabDidAppear() {
        guard isMeetingsPluginInstalled else { return }
        meetingPermissions.refresh()
        refreshUpNext()
        meetingCalendar.startObserving { [weak self] in self?.refreshUpNext() }
    }

    /// Stops the calendar observer and the scheduled refresh so a hidden tab costs nothing.
    public func meetingsTabDidDisappear() {
        meetingCalendar.stopObserving()
        upNextTask?.cancel()
        upNextTask = nil
    }

    public func requestMeetingPermission(_ kind: MeetingPermissionKind) async {
        await meetingPermissions.request(kind)
        if kind == .calendar {
            meetingCalendar.startObserving { [weak self] in self?.refreshUpNext() }
            refreshUpNext()
        }
    }

    /// "Fix" on the remote-voices banner: opens the right Settings pane, or asks for the Screen Recording fallback.
    public func fixSystemAudio() {
        if case .unavailable(needsScreenCapture: true) = systemAudioHealth {
            meetingPermissions.requestScreenCaptureFallback()
        } else {
            meetingPermissions.openSettings(.systemAudio)
        }
    }

    /// "Reset & ask again": clears the stale macOS grant, re-probes so macOS prompts, and (mid-meeting) reopens capture.
    public func resetSystemAudioPermission() async {
        if case .unavailable(needsScreenCapture: true) = systemAudioHealth {
            await meetingPermissions.resetScreenCaptureAndAskAgain()
        } else {
            await meetingPermissions.resetSystemAudioAndAskAgain()
        }
        if isRecordingMeeting { await retrySystemAudio() }
        meetingPermissions.refresh()
    }

    /// "Retry" after the user changed a permission: reopens system capture without interrupting the mic.
    public func retrySystemAudio() async {
        isSystemAudioActive = await meetingService.restartSystemAudio()
        meetingPermissions.refresh()
    }

    private func refreshUpNext() {
        upNextTask?.cancel()
        upNextTask = nil
        guard meetingCalendar.isAuthorized, !isRecordingMeeting else {
            upNextEvent = nil
            return
        }
        let now = Date()
        let events = meetingCalendar.relevantEvents(around: now)
        upNextEvent = MeetingEventMatcher.upNext(events, at: now)
        guard let boundary = MeetingEventMatcher.nextBoundary(events, after: now) else { return }
        upNextTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(1, boundary.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self?.refreshUpNext()
        }
    }

    public func startMeetingRecording(for event: MeetingCalendarEvent? = nil) async {
        guard !isRecordingMeeting else { return }
        meetingStatusMessage = "Checking permissions…"
        guard await meetingPermissions.requestForRecording() else {
            let missing = MeetingPermissionMapping.firstMissingRequired(meetingPermissions.states)
            meetingStatusMessage = "Allow \(missing?.title ?? "required permissions") for Vela, then press Transcribe again."
            return
        }

        meetingSegments.removeAll()
        meetingSpeakerNames = [:]
        didAutoSuggestSpeaker = false
        liveYouTranscript = ""
        liveMeetingTranscript = ""
        lastSavedMeetingNote = nil
        systemAudioHealth = .notStarted
        let matched = event ?? meetingCalendar.currentMeeting()
        let matchedTitle = matched?.title.trimmingCharacters(in: .whitespacesAndNewlines)
        meetingTitle = (matchedTitle?.isEmpty == false) ? matchedTitle : nil
        meetingParticipants = MeetingMetadataFormatter.participantNames(matched?.attendees ?? [])
        upNextEvent = nil
        meetingStatusMessage = "Starting on-device transcription…"

        let result = await meetingService.startRecording(
            enableDiarization: isDiarizationPluginInstalled,
            onTranscript: { [weak self] speaker, text, speakerTag, isFinal in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch speaker {
                    case .you:
                        self.liveYouTranscript = text
                    case .meeting:
                        self.liveMeetingTranscript = text
                    }
                    if isFinal {
                        self.commitTranscriptSegment(speaker: speaker, speakerTag: speakerTag, text: text)
                    }
                }
            },
            onStatus: { [weak self] status in
                Task { @MainActor [weak self] in
                    self?.meetingStatusMessage = status
                }
            },
            onAudioLevel: { [weak self] speaker, level in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if speaker == .you {
                        self.meetingAudioLevel = level
                    } else {
                        self.meetingRemoteAudioLevel = level
                    }
                }
            },
            onSystemAudioHealth: { [weak self] health in
                Task { @MainActor [weak self] in
                    self?.systemAudioHealth = health
                    self?.meetingPermissions.refresh()
                }
            }
        )

        isRecordingMeeting = result.started
        isSystemAudioActive = result.systemAudioActive
        meetingStartedAt = result.started ? Date() : nil
        if !result.started {
            meetingTitle = nil
            meetingParticipants = []
            refreshUpNext()
        }
    }

    public func stopMeetingAndSaveToNotes() async {
        guard isRecordingMeeting, !isFinishingMeeting else { return }
        isFinishingMeeting = true // a second click would save a second note
        defer { isFinishingMeeting = false }
        meetingStatusMessage = "Finishing transcription…"
        await meetingService.finishRecordingGracefully()
        isRecordingMeeting = false
        isSystemAudioActive = false
        systemAudioHealth = .notStarted
        meetingAudioLevel = 0
        meetingRemoteAudioLevel = 0

        // Flush any in-progress live lines into final segments
        if !liveYouTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            commitTranscriptSegment(speaker: .you, speakerTag: nil, text: liveYouTranscript)
        }
        if !liveMeetingTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            commitTranscriptSegment(speaker: .meeting, speakerTag: nil, text: liveMeetingTranscript)
        }
        liveYouTranscript = ""
        liveMeetingTranscript = ""

        finalizeSpeakerLabels()
        await exportMeetingToNotes()
    }

    @ObservationIgnored private var isFinishingMeeting = false

    /// Lines from a recording that Vela could not finish (it quit or crashed), not saved anywhere yet.
    public var hasUnsavedMeeting: Bool { !isRecordingMeeting && !isSummarizingMeeting && !meetingSegments.isEmpty }

    /// The way out for a transcript recovered after a crash.
    public func saveMeetingToNotes() async {
        guard hasUnsavedMeeting else { return }
        await exportMeetingToNotes()
    }

    private func exportMeetingToNotes() async {
        let meetingApp = detectedMeeting?.appName ?? "Meeting"
        let started = meetingStartedAt ?? Date()
        meetingStartedAt = nil

        isSummarizingMeeting = true
        meetingStatusMessage = "Summarizing (\(selectedMeetingTemplate.rawValue)) with Apple Intelligence & saving to Apple Notes…"

        let exportSegments = MeetingSpeakerNaming.exportSegments(meetingSegments, userFullName: NSFullUserName())
        let generated = await aiService.summarizeMeeting(
            segments: exportSegments,
            meetingApp: meetingApp,
            template: selectedMeetingTemplate
        )
        let summary = MeetingSummaryResult(
            title: MeetingMetadataFormatter.noteTitle(calendarTitle: meetingTitle, generatedTitle: generated.title),
            summary: generated.summary,
            decisions: generated.decisions,
            actionItems: generated.actionItems
        )
        let saved = await meetingService.saveMeetingNote(
            summaryResult: summary,
            meetingApp: meetingApp,
            date: started,
            segments: exportSegments,
            participants: meetingParticipants
        )

        lastSavedMeetingNote = saved
        meetingSegments.removeAll()
        MeetingTranscriberService.clearActiveCheckpoint()
        isSummarizingMeeting = false
        if saved.savedToAppleNotes {
            meetingStatusMessage = "Saved to Apple Notes → Vela Meetings ✓"
        } else {
            meetingStatusMessage = "Saved local backup (grant Notes automation in Settings to auto-save to Apple Notes)."
        }
    }

    // MARK: - Better speaker separation (opt-in neural model)

    /// Download progress 0...1 while the optional speaker model is being fetched.
    public private(set) var speakerModelProgress: Double?
    public private(set) var speakerModelError: String?

    public var isBetterSpeakerSeparationOn: Bool {
        UserDefaults.standard.bool(forKey: SpeakerNeuralModelCatalog.userDefaultsKey) && SpeakerNeuralModelCatalog.resolvedModelURL() != nil
    }

    /// Opt in (download, verify SHA-256, then use it) or opt out. Falls back to the built-in MFCC embedding on any failure.
    public func toggleBetterSpeakerSeparation() async {
        let key = SpeakerNeuralModelCatalog.userDefaultsKey
        guard speakerModelProgress == nil else { return }
        if isBetterSpeakerSeparationOn {
            UserDefaults.standard.set(false, forKey: key)
            SpeakerNeuralModelDownloader.remove()
            speakerModelError = nil
            return
        }
        speakerModelError = nil
        if !SpeakerNeuralModelCatalog.isInstalled() {
            speakerModelProgress = 0
            do {
                try await SpeakerNeuralModelDownloader.download { [weak self] fraction in
                    Task { @MainActor [weak self] in self?.speakerModelProgress = fraction }
                }
            } catch {
                speakerModelProgress = nil
                speakerModelError = error.localizedDescription
                meetingStatusMessage = "Speaker model download failed: \(error.localizedDescription). Using built-in separation."
                return
            }
            speakerModelProgress = nil
        }
        UserDefaults.standard.set(true, forKey: key)
        meetingStatusMessage = "Better speaker separation is on for your next meeting."
    }

    // MARK: - Speaker naming

    /// Re-clusters the whole meeting once recording ends so early lines get the same labels as later ones.
    private func finalizeSpeakerLabels() {
        guard isDiarizationPluginInstalled, meetingSegments.contains(where: { $0.utteranceID != nil }) else { return }
        let labels = meetingService.reclusterSpeakers()
        meetingSegments = MeetingSpeakerNaming.applyRecluster(meetingSegments, labels: labels, names: meetingSpeakerNames)
    }

    /// Distinct remote speaker labels seen so far, in order of first appearance.
    public var meetingSpeakerLabels: [String] { MeetingSpeakerNaming.remoteLabels(meetingSegments) }

    /// Calendar attendees who are not the user (candidates for naming a remote speaker).
    public var remoteParticipantNames: [String] {
        MeetingSpeakerNaming.remoteParticipants(meetingParticipants, userName: NSFullUserName())
    }

    /// Names every line of one remote speaker (an empty name restores "Speaker N"); persists via the checkpoint and the saved note.
    public func renameSpeaker(label: String, to name: String) {
        let cleaned = MeetingSpeakerNaming.clean(name)
        meetingSpeakerNames[label] = cleaned.isEmpty ? nil : cleaned
        meetingSegments = MeetingSpeakerNaming.rename(meetingSegments, label: label, to: cleaned)
        saveMeetingCheckpoint()
    }

    /// With exactly one remote attendee and one detected remote voice, name that voice automatically.
    private func autoSuggestSpeakerName() {
        guard !didAutoSuggestSpeaker, meetingSpeakerNames.isEmpty,
              meetingSpeakerLabels.count == 1,
              let name = MeetingSpeakerNaming.suggestedRemoteName(participants: meetingParticipants, userName: NSFullUserName())
        else { return }
        didAutoSuggestSpeaker = true
        renameSpeaker(label: meetingSpeakerLabels[0], to: name)
    }

    public func stopMeetingRecordingImmediately() {
        meetingService.stopRecording()
        isRecordingMeeting = false
        systemAudioHealth = .notStarted
        meetingStartedAt = nil
    }

    public func copyLastMeetingMarkdown() {
        guard let md = lastSavedMeetingNote?.markdownBody else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(md, forType: .string)
        meetingStatusMessage = "Copied Markdown notes to clipboard"
    }

    public func openAppleNotesApp() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Notes") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    public func highlightCurrentMeetingMoment() {
        if !liveMeetingTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            commitTranscriptSegment(speaker: .meeting, speakerTag: nil, text: liveMeetingTranscript, isHighlighted: true)
            meetingStatusMessage = "★ Bookmarked moment for Apple Notes summary"
            return
        }
        if !liveYouTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            commitTranscriptSegment(speaker: .you, speakerTag: nil, text: liveYouTranscript, isHighlighted: true)
            meetingStatusMessage = "★ Bookmarked moment for Apple Notes summary"
            return
        }
        if !meetingSegments.isEmpty {
            meetingSegments[meetingSegments.count - 1].isHighlighted.toggle()
            meetingStatusMessage = meetingSegments.last?.isHighlighted == true
                ? "★ Bookmarked latest line for Apple Notes summary"
                : "Removed bookmark"
        }
    }

    private func commitTranscriptSegment(
        speaker: MeetingSpeaker,
        speakerTag: SpeakerTag? = nil,
        text: String,
        isHighlighted: Bool = false
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Suppress laptop speaker bleed when the exact remote phrase echoes into the mic
        if speaker == .you && MeetingTranscriberService.isLikelyEchoBleed(youText: trimmed, recentMeetingSegments: meetingSegments) {
            liveYouTranscript = ""
            return
        }

        if meetingSegments.last?.speaker == speaker && meetingSegments.last?.text == trimmed {
            if isHighlighted { meetingSegments[meetingSegments.count - 1].isHighlighted = true }
            return
        }
        meetingSegments.append(
            MeetingTranscriptSegment(
                speaker: speaker,
                speakerLabel: speakerTag?.label,
                speakerName: speakerTag.flatMap { meetingSpeakerNames[$0.label] },
                utteranceID: speakerTag?.utteranceID,
                text: trimmed,
                isHighlighted: isHighlighted
            )
        )
        if speaker == .you {
            liveYouTranscript = ""
        } else {
            liveMeetingTranscript = ""
        }
        if speakerTag != nil { autoSuggestSpeakerName() }
        saveMeetingCheckpoint()
    }

    private func saveMeetingCheckpoint() {
        MeetingTranscriberService.saveActiveCheckpoint(
            MeetingDraftCheckpoint(
                meetingApp: detectedMeeting?.appName ?? "Meeting",
                startedAt: meetingStartedAt ?? Date(),
                segments: meetingSegments,
                meetingTitle: meetingTitle,
                participants: meetingParticipants
            )
        )
    }

    public func isPluginInstalled(_ id: String) -> Bool {
        installedPlugins.contains(where: { $0.id == id })
    }

    public func installPlugin(_ manifest: VelaPluginManifest) async {
        if let updated = try? await pluginManager.install(manifest) {
            installedPlugins = updated
            if manifest.id == BuiltInPluginTemplates.cleanerPluginId {
                refreshVelaFootprint()
            }
            syncClipboardWatcher()
            syncPhoneCompanionServer()
            await applyPhoneRelayConfiguration()
            await syncOptionalPowerPlugins()
        }
    }

    public func removePlugin(id: String) async {
        if let updated = try? await pluginManager.uninstall(id: id) {
            installedPlugins = updated
            if id == BuiltInPluginTemplates.cleanerPluginId {
                cleanerResults.removeAll()
                personalFolderCategories.removeAll()
                spaceMapNodes.removeAll()
                selectedCleanerEntryURLs.removeAll()
                cleanerSummary = nil
                cleanerAnswer = nil
                lastCleanReport = nil
                if selectedTab == .clean { selectedTab = .activity }
            } else if id == BuiltInPluginTemplates.clipboardPluginId {
                clipboardItems.removeAll()
                clipboardService.discardPendingSave()
                ClipboardService.clearPersistedItems()
                clipboardSearchQuery = ""
                clipboardPinnedOnly = false
                if selectedTab == .clipboard { selectedTab = .activity }
            } else if id == BuiltInPluginTemplates.phonePluginId {
                stopPhoneCompanionServer()
                await relayDispatcher.clear()
            } else if id == BuiltInPluginTemplates.portsPluginId {
                listeningPorts.removeAll()
                if selectedTab == .ports { selectedTab = .activity }
            } else if id == BuiltInPluginTemplates.scratchpadPluginId {
                scratchpadNotes.removeAll()
                if selectedTab == .notes { selectedTab = .activity }
            } else if id == BuiltInPluginTemplates.gitPluginId {
                openPullRequests.removeAll()
            } else if id == BuiltInPluginTemplates.meetingsPluginId {
                stopMeetingRecordingImmediately()
                if selectedTab == .meetings { selectedTab = .activity }
            } else if id == BuiltInPluginTemplates.handoffPluginId {
                cancelAllHandoffs()
                availableHandoffTargets.removeAll()
                handoffResultsBySessionId.removeAll()
                liveHandoffOutputBySessionId.removeAll()
                handoffStatusMessage = nil
            } else if id == BuiltInPluginTemplates.focusPluginId {
                stopFocusTimer()
            } else if id == BuiltInPluginTemplates.statsPluginId {
                if selectedTab == .stats { selectedTab = .activity }
            } else if id == BuiltInPluginTemplates.eyeCarePluginId {
                eyeCareService?.stop(restoreGamma: true)
                eyeCareService = nil
                eyeCareSnapshot = EyeCareSnapshot()
                if selectedTab == .eyeCare { selectedTab = .activity }
            }
            syncClipboardWatcher()
            syncPhoneCompanionServer()
            await syncOptionalPowerPlugins()
        }
    }

    // MARK: - Phone Companion Management
    private func loadPhoneSettings() {
        let ud = UserDefaults.standard
        if let token = ud.string(forKey: "vela.phone.token"), !token.isEmpty {
            phonePairingToken = token
        } else {
            let fresh = VelaCrypto.generateToken()
            ud.set(fresh, forKey: "vela.phone.token")
            phonePairingToken = fresh
        }

        if let key = ud.string(forKey: "vela.phone.aesKey"), !key.isEmpty {
            phoneEncryptionKey = key
        } else {
            let freshKey = VelaCrypto.generateKeyBase64()
            ud.set(freshKey, forKey: "vela.phone.aesKey")
            phoneEncryptionKey = freshKey
        }

        if let ch = ud.string(forKey: "vela.phone.channelId"), !ch.isEmpty {
            phoneChannelId = ch
        } else {
            let freshCh = VelaCrypto.generateToken()
            ud.set(freshCh, forKey: "vela.phone.channelId")
            phoneChannelId = freshCh
        }

        ntfyTopic = ud.string(forKey: "vela.phone.ntfyTopic") ?? ""
        telegramBotToken = ud.string(forKey: "vela.phone.telegramToken") ?? ""
        telegramChatId = ud.string(forKey: "vela.phone.telegramChatId") ?? ""
        encryptedWebhookURL = ud.string(forKey: "vela.phone.webhookURL") ?? ""
        onlyForwardPhoneWhenAway = ud.bool(forKey: "vela.phone.onlyWhenAway")
        refreshPhoneAddresses()
    }

    public func refreshPhoneAddresses() {
        let addrs = PhoneCompanionServer.detectNetworkAddresses()
        phoneLanURL = addrs.lanIP.map { "http://\($0):7879/?token=\(phonePairingToken)" }
        phoneTailscaleURL = addrs.tailscaleIP.map { "http://\($0):7879/?token=\(phonePairingToken)" }
    }

    public func regeneratePhoneToken() {
        let fresh = VelaCrypto.generateToken()
        UserDefaults.standard.set(fresh, forKey: "vela.phone.token")
        phonePairingToken = fresh
        phoneServer?.updateToken(fresh)
        refreshPhoneAddresses()
    }

    public func generateRandomNtfyTopic() {
        let suffix = String(VelaCrypto.generateToken().prefix(12))
        ntfyTopic = "vela-\(suffix)"
    }

    public func saveAndApplyPhoneRelays() async {
        let ud = UserDefaults.standard
        ud.set(ntfyTopic.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "vela.phone.ntfyTopic")
        ud.set(telegramBotToken.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "vela.phone.telegramToken")
        ud.set(telegramChatId.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "vela.phone.telegramChatId")
        ud.set(encryptedWebhookURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "vela.phone.webhookURL")
        await applyPhoneRelayConfiguration()
        let activeNames = await relayDispatcher.activeRelayNames()
        phoneTestSucceeded = true
        phoneTestStatus = activeNames.isEmpty
            ? "Saved! Add ntfy, Telegram, or a Vercel webhook URL above."
            : "🎉 Saved & armed: \(activeNames.joined(separator: ", "))"
    }

    /// Normalized base URL for the hosted or self-hosted Vercel Cloud Companion (strips trailing slash and `/api/event`).
    public var normalizedCloudBaseURL: String? {
        let trimmed = encryptedWebhookURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.hasPrefix("http") else { return nil }
        var base = trimmed
        if let range = base.range(of: "/api/event") {
            base = String(base[..<range.lowerBound])
        }
        return base.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// Private 5G Phone URL with the AES-256 decryption key strictly inside the `#key=` URL fragment.
    public var cloudPhoneCompanionURL: String? {
        guard let base = normalizedCloudBaseURL, !phoneChannelId.isEmpty, !phoneEncryptionKey.isEmpty else {
            return nil
        }
        let encodedKey = phoneEncryptionKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? phoneEncryptionKey
        return "\(base)/c/\(phoneChannelId)#key=\(encodedKey)"
    }

    public func applyPhoneRelayConfiguration() async {
        guard isPhonePluginInstalled else {
            await relayDispatcher.clear()
            return
        }
        var active: [any AlertRelay] = []
        let cleanNtfy = ntfyTopic.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanNtfy.isEmpty {
            active.append(NtfyRelay(topic: cleanNtfy))
        }
        let cleanTgToken = telegramBotToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTgChat = telegramChatId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTgToken.isEmpty && !cleanTgChat.isEmpty {
            active.append(TelegramRelay(botToken: cleanTgToken, chatId: cleanTgChat))
        }
        if let base = normalizedCloudBaseURL,
           let endpoint = URL(string: "\(base)/api/event?channel=\(phoneChannelId)") {
            active.append(EncryptedWebhookRelay(endpointURL: endpoint, base64Key: phoneEncryptionKey))
        }
        await relayDispatcher.replaceAll(with: active)
    }

    public func sendTestPhoneAlert() async {
        guard !isSendingPhoneTest else { return }
        isSendingPhoneTest = true
        await saveAndApplyPhoneRelays()
        let names = await relayDispatcher.activeRelayNames()
        guard !names.isEmpty else {
            phoneTestSucceeded = false
            phoneTestStatus = "Enter an ntfy topic, Telegram Bot Token + Chat ID, or Webhook URL first."
            isSendingPhoneTest = false
            return
        }
        let testEvent = AgentEvent(
            adapterId: "antigravity",
            sourceName: "Vela",
            status: .done,
            title: "Phone Companion Connected!",
            message: "5G push alerts from your MacBook Pro are live."
        )
        let results = await relayDispatcher.forwardIfConfigured(event: testEvent)
        let failures = results.filter { !$0.succeeded }
        if failures.isEmpty {
            phoneTestSucceeded = true
            phoneTestStatus = "🎉 Test alert sent via \(results.map(\.relayName).joined(separator: ", "))! Check your phone."
        } else {
            phoneTestSucceeded = false
            phoneTestStatus = failures.map(\.message).joined(separator: " ")
        }
        isSendingPhoneTest = false
    }

    public func stopPhoneCompanionServer() {
        phoneServer?.stop()
        phoneServer = nil
        isPhoneServerRunning = false
    }

    private func syncPhoneCompanionServer() {
        refreshPhoneAddresses()
        if isPhonePluginInstalled {
            if phoneServer == nil {
                let server = PhoneCompanionServer(
                    port: 7879,
                    pairingToken: phonePairingToken,
                    snapshotProvider: { [weak self] in
                        await MainActor.run {
                            guard let self else {
                                return PhoneCompanionSnapshot(overallStatus: "idle", workingCount: 0, isAway: false, batteryLevel: nil, isCharging: false, sessions: [], clipboard: [])
                            }
                            let clips = self.clipboardItems.prefix(12).compactMap { item -> PhoneCompanionSnapshot.MobileClipboardEntry? in
                                let text = item.text ?? item.ocrText
                                guard let text, !text.isEmpty else { return nil }
                                return PhoneCompanionSnapshot.MobileClipboardEntry(
                                    id: item.id.uuidString,
                                    source: item.sourceAppName ?? item.kind.rawValue,
                                    text: text,
                                    isPinned: item.isPinned
                                )
                            }
                            return PhoneCompanionSnapshot(
                                overallStatus: self.overallStatus.rawValue,
                                workingCount: self.activeWorkingCount,
                                isAway: self.isAway,
                                batteryLevel: self.powerState.batteryLevel,
                                isCharging: self.powerState.isCharging,
                                sessions: Array(self.orderedSessions.prefix(10)),
                                clipboard: clips
                            )
                        }
                    },
                    onApprovalDecision: { [weak self] approvalId, decision in
                        await MainActor.run {
                            guard let self else { return false }
                            if let match = self.activeAlert, match.approvalId == approvalId {
                                self.resolveApproval(for: match, decision: decision)
                                return true
                            }
                            if let match = self.sessions.values.first(where: { $0.approvalId == approvalId }) {
                                self.resolveApproval(for: match, decision: decision)
                                return true
                            }
                            return false
                        }
                    }
                )
                do {
                    try server.start()
                    self.phoneServer = server
                    self.isPhoneServerRunning = true
                } catch {
                    self.isPhoneServerRunning = false
                }
            }
        } else {
            stopPhoneCompanionServer()
        }
    }

    // MARK: - Smart Clipboard Actions
    public var filteredClipboardItems: [ClipboardItem] {
        let base = clipboardPinnedOnly ? clipboardItems.filter(\.isPinned) : clipboardItems
        let sorted = base.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            return lhs.timestamp > rhs.timestamp
        }
        return sorted.filter { $0.matches(query: clipboardSearchQuery) }
    }

    public func copyClipboardItem(_ item: ClipboardItem, asPlainText: Bool = false) {
        clipboardService.copyToPasteboard(item, asPlainText: asPlainText)
        clipboardFeedback = asPlainText ? "Copied as plain text" : "Copied to clipboard"
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            await MainActor.run {
                self?.clipboardFeedback = nil
            }
        }
    }

    public func togglePinClipboardItem(_ item: ClipboardItem) {
        guard let idx = clipboardItems.firstIndex(where: { $0.id == item.id }) else { return }
        clipboardItems[idx].isPinned.toggle()
        clipboardService.save(clipboardItems)
    }

    public func deleteClipboardItem(_ item: ClipboardItem) {
        clipboardItems.removeAll { $0.id == item.id }
        clipboardService.save(clipboardItems)
    }

    public func clearUnpinnedClipboardItems() {
        clipboardItems.removeAll { !$0.isPinned }
        clipboardService.save(clipboardItems)
    }

    private func syncClipboardWatcher() {
        if isClipboardPluginInstalled {
            if clipboardItems.isEmpty {
                clipboardItems = ClipboardService.loadHistory()
            }
            clipboardService.start(
                onNewItem: { [weak self] newItem in
                    self?.recordClipboardItem(newItem)
                },
                onOCRReady: { [weak self] itemId, ocrText in
                    guard let self, let idx = self.clipboardItems.firstIndex(where: { $0.id == itemId }) else { return }
                    self.clipboardItems[idx].ocrText = ocrText
                    self.clipboardService.save(self.clipboardItems)
                }
            )
        } else {
            clipboardService.stop()
        }
    }

    private func recordClipboardItem(_ item: ClipboardItem) {
        // Deduplicate identical text/link entries by bumping existing item to top
        if let text = item.text,
           let existingIdx = clipboardItems.firstIndex(where: { $0.text == text }) {
            let wasPinned = clipboardItems[existingIdx].isPinned
            clipboardItems.remove(at: existingIdx)
            var bumped = item
            bumped.isPinned = wasPinned
            clipboardItems.insert(bumped, at: 0)
        } else {
            clipboardItems.insert(item, at: 0)
        }

        // Keep at most 60 unpinned items to guarantee low RAM usage
        let unpinnedCount = clipboardItems.filter { !$0.isPinned }.count
        if unpinnedCount > 60,
           let lastUnpinnedIdx = clipboardItems.lastIndex(where: { !$0.isPinned }) {
            clipboardItems.remove(at: lastUnpinnedIdx)
        }
        clipboardService.save(clipboardItems)
    }

    public var allInspectableCategories: [CleanerScanItem] {
        cleanerResults + personalFolderCategories
    }

    public var totalReclaimableBytes: Int64 {
        cleanerResults.reduce(0) { $0 + $1.totalBytes }
    }

    public var selectedCleanerBytes: Int64 {
        allInspectableCategories
            .flatMap(\.entries)
            .filter { selectedCleanerEntryURLs.contains($0.url) }
            .reduce(0) { $0 + $1.bytes }
    }

    public func addCustomScanFolder(_ folderURL: URL) async {
        let std = folderURL.standardizedFileURL
        if !customScanFolders.contains(std) {
            customScanFolders.append(std)
        }
        await runCleanerScan()
    }

    public func isCategoryFullySelected(_ item: CleanerScanItem) -> Bool {
        !item.entries.isEmpty && item.entries.allSatisfy { selectedCleanerEntryURLs.contains($0.url) }
    }

    public func toggleCategorySelection(_ item: CleanerScanItem) {
        if isCategoryFullySelected(item) {
            for entry in item.entries { selectedCleanerEntryURLs.remove(entry.url) }
        } else {
            for entry in item.entries { selectedCleanerEntryURLs.insert(entry.url) }
        }
    }

    public func toggleEntrySelection(_ entry: CleanerEntry) {
        if selectedCleanerEntryURLs.contains(entry.url) {
            selectedCleanerEntryURLs.remove(entry.url)
        } else {
            selectedCleanerEntryURLs.insert(entry.url)
        }
    }

    public func refreshVelaFootprint() {
        velaFootprint = cleanerService.measureVelaFootprint()
        diskSpace = cleanerService.measureDiskSpace()
    }

    public func runCleanerScan() async {
        guard !isScanningCleaner else { return }
        // Always refresh rules from BuiltInPluginTemplates if user installed v1.0.0 so they get plain-English impact text
        let manifest = installedPlugins.first(where: { $0.id == BuiltInPluginTemplates.cleanerPluginId })
        let rules = (manifest?.version == BuiltInPluginTemplates.cleanerManifest.version ? manifest?.cleanerRules : nil)
            ?? BuiltInPluginTemplates.cleanerManifest.cleanerRules
            ?? []

        isScanningCleaner = true
        lastCleanReport = nil
        refreshVelaFootprint()

        let items = await cleanerService.scan(rules: rules)
        let spaceMap = await cleanerService.analyzeSpaceMap(cleanerItems: items, extraFolders: customScanFolders)
        cleanerResults = items
        personalFolderCategories = spaceMap.personalCategories
        spaceMapNodes = spaceMap.nodes
        selectedCleanerEntryURLs = Set(
            items.filter(\.rule.defaultSelected).flatMap(\.entries).map(\.url)
        )

        let totalBytes = items.reduce(Int64(0)) { $0 + $1.totalBytes }
        cleanerSummary = await aiService.summarizeCleanerScan(items: items, totalBytes: totalBytes, diskSpace: diskSpace)
        isScanningCleaner = false
    }

    public func cleanSelectedItems() async {
        guard !isCleaning else { return }
        let urls = Array(selectedCleanerEntryURLs)
        guard !urls.isEmpty else { return }

        isCleaning = true
        let report = await cleanerService.clean(urls: urls)
        isCleaning = false

        await runCleanerScan()
        lastCleanReport = report
    }

    public func askCleanerQuestion(_ customQuestion: String? = nil) async {
        let q = (customQuestion ?? cleanerQuestion).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isAnsweringCleanerQuestion else { return }
        if customQuestion != nil { cleanerQuestion = q }
        isAnsweringCleanerQuestion = true
        cleanerAnswer = await aiService.answerCleanerQuestion(
            q,
            items: allInspectableCategories,
            diskSpace: diskSpace,
            velaFootprint: velaFootprint
        )
        cleanerQuestion = ""
        isAnsweringCleanerQuestion = false
    }

    public func refreshIntegrations() async {
        integrationStatuses = await integrationManager.statuses()
    }

    public func setIntegrationConnected(_ connect: Bool, id: String) async {
        if let updated = try? await integrationManager.setConnected(connect, for: id) {
            integrationStatuses = updated
        }
    }

    /// True ONLY during the brief 4.5s plug-in thunder burst (or manual preview).
    public var showsThunderBurst: Bool {
        chargingBorderEnabled && isThunderBurstActive
    }

    /// Percentage fill (0.0..<1.0) along the notch edge while charging below 100%. Nil when full or on battery.
    public var chargingEdgeProgress: Double? {
        guard chargingBorderEnabled, powerState.showsChargingEffect else { return nil }
        guard let level = powerState.batteryLevel, level < 100 else { return nil }
        return max(0.04, min(0.99, Double(level) / 100.0))
    }

    public func triggerThunderBurst(
        durationSeconds: Double = 4.5,
        previewOverride: (level: Int, isPluggedIn: Bool)? = nil
    ) {
        thunderBurstTask?.cancel()
        previewBatteryOverride = previewOverride
        isThunderBurstActive = true
        chargingSurgeCount += 1
        let nanos = UInt64(durationSeconds * 1_000_000_000)
        thunderBurstTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.isThunderBurstActive = false
                self?.previewBatteryOverride = nil
            }
        }
    }

    public func stopThunderBurst() {
        thunderBurstTask?.cancel()
        isThunderBurstActive = false
        previewBatteryOverride = nil
    }

    // MARK: - Derived Status & Multi-Chat Sessions
    public var activeWorkingSessions: [AgentEvent] {
        sessions.values
            .filter { $0.status == .working && Date().timeIntervalSince($0.timestamp) < 900 }
            .sorted { $0.timestamp > $1.timestamp }
    }

    /// All currently live sessions (either actively working OR waiting for user input/approval).
    public var activeLiveSessions: [AgentEvent] {
        sessions.values
            .filter {
                ($0.status == .working || $0.status == .needsAttention)
                    && Date().timeIntervalSince($0.timestamp) < 900
            }
            .sorted { lhs, rhs in
                if (lhs.status == .needsAttention) != (rhs.status == .needsAttention) {
                    return lhs.status == .needsAttention
                }
                return lhs.timestamp > rhs.timestamp
            }
    }

    public var activeWorkingCount: Int {
        activeWorkingSessions.count
    }

    public var orderedSessions: [AgentEvent] {
        sessions.values.sorted { lhs, rhs in
            if (lhs.status == .working) != (rhs.status == .working) {
                return lhs.status == .working
            }
            if (lhs.status == .needsAttention) != (rhs.status == .needsAttention) {
                return lhs.status == .needsAttention
            }
            return lhs.timestamp > rhs.timestamp
        }
    }

    public var overallStatus: AgentStatus {
        if let alert = activeAlert, alert.status == .needsAttention || alert.status == .error {
            return alert.status
        }
        if sessions.values.contains(where: { $0.status == .needsAttention && Date().timeIntervalSince($0.timestamp) < 900 }) {
            return .needsAttention
        }
        if activeWorkingCount > 0 {
            return .working
        }
        if let alert = activeAlert, alert.status != .idle {
            return alert.status
        }
        if let recent = events.first, Date().timeIntervalSince(recent.timestamp) < 60 {
            return recent.status
        }
        return .idle
    }

    public var selectedBrowser: InstalledBrowser? {
        if let id = selectedBrowserId, let match = installedBrowsers.first(where: { $0.id == id }) {
            return match
        }
        return installedBrowsers.first
    }

    public func descriptor(for adapterId: String) -> AdapterDescriptor? {
        adapterDescriptors.first(where: { $0.id == adapterId.lowercased() })
    }

    // MARK: - Event Handling
    public func ingest(event incoming: AgentEvent) async {
        // Handle subagent lifecycle cleanly without inflating user chat counts or firing premature "Finished" alerts
        if incoming.isSubagent && incoming.suppressAlert {
            if let rootKey = incoming.parentSessionId {
                if incoming.status == .working {
                    activeSubagentsByRoot[rootKey, default: []].insert(incoming.sessionId)
                    pendingDoneTasks[rootKey]?.cancel()
                    pendingDoneTasks.removeValue(forKey: rootKey)
                } else {
                    activeSubagentsByRoot[rootKey]?.remove(incoming.sessionId)
                    if activeSubagentsByRoot[rootKey]?.isEmpty == true {
                        activeSubagentsByRoot.removeValue(forKey: rootKey)
                    }
                }
            }
            return
        }

        // Claude suppressed hooks: SessionEnd removes the session; heartbeats (PreToolUse/SubagentStop/
        // informational notifications) only refresh a working session and never alert or finish it.
        if let kind = HeartbeatPolicy.kind(of: incoming) {
            if kind == .sessionEnd {
                removeSession(incoming.sessionId)
                return
            }
            guard HeartbeatPolicy.shouldApply(kind, existing: sessions[incoming.sessionId]) else { return }
        }

        // Assign a monotonic per-session sequence before any await to prevent stale out-of-order overwrites
        // (after the heartbeat check: an ignored heartbeat must not make a real event look stale).
        let nextSeq = (sessionIngestSeq[incoming.sessionId] ?? 0) + 1
        sessionIngestSeq[incoming.sessionId] = nextSeq

        // Cancel any pending debounced `.done` when fresh work or input arrives for this session
        if incoming.status == .working || incoming.status == .needsAttention || incoming.status == .error {
            pendingDoneTasks[incoming.sessionId]?.cancel()
            pendingDoneTasks.removeValue(forKey: incoming.sessionId)
            if incoming.status == .working,
               activeAlert?.sessionId == incoming.sessionId,
               activeAlert?.status == .done {
                dismissActiveAlert()
            }
        }

        // Refresh adapters list in case a new adapter was auto-registered
        adapterDescriptors = await registry.allDescriptors()
        if let ws = incoming.workspacePath, !ws.isEmpty {
            lastWorkspacePath = ws
        }

        var finalEvent = incoming
        // An approval shows the agent's own words, at once: never a model's paraphrase of a command.
        if incoming.approvalId == nil, !incoming.sessionId.hasPrefix("handoff:"),
           let summary = await aiService.summarizeIfNeeded(event: incoming) {
            let priority = AlertPriority(rawValue: summary.priority.lowercased()) ?? incoming.priority
            finalEvent = incoming.withAISummary(
                title: summary.headline,
                message: summary.summary,
                priority: priority
            )
        }

        // Drop stale event if a newer event for this session arrived while we were awaiting.
        // Never an approval: the agent is blocked until someone answers it.
        guard incoming.approvalId != nil || sessionIngestSeq[incoming.sessionId] == nextSeq else { return }

        // Preserve original startedAt timestamp while a session remains running
        // (an approval pause inside the same turn keeps the original start too)
        if let originalStart = TurnTiming.resolvedStart(existing: sessions[finalEvent.sessionId], incoming: finalEvent),
           originalStart != finalEvent.startedAt {
            finalEvent = finalEvent.withStartedAt(originalStart)
        }

        // Antigravity multi-agent / multi-step guard:
        // 1. If child subagents are still running under this root chat, keep it `.working`.
        // 2. Otherwise debounce `.done` briefly so rapid `Stop -> PreInvocation` bounces never fire premature alerts.
        if finalEvent.adapterId == "antigravity" && finalEvent.status == .done && !finalEvent.suppressAlert {
            if let activeChildren = activeSubagentsByRoot[finalEvent.sessionId], !activeChildren.isEmpty {
                return
            }
            if antigravityDoneDebounceNanoseconds > 0 {
                let debounceNs = antigravityDoneDebounceNanoseconds
                pendingDoneTasks[finalEvent.sessionId]?.cancel()
                pendingDoneTasks[finalEvent.sessionId] = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: debounceNs)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard let self, self.sessionIngestSeq[finalEvent.sessionId] == nextSeq else { return }
                        if let children = self.activeSubagentsByRoot[finalEvent.sessionId], !children.isEmpty {
                            return
                        }
                        self.pendingDoneTasks.removeValue(forKey: finalEvent.sessionId)
                        Task { await self.commitIngestedEvent(finalEvent) }
                    }
                }
                return
            }
        }

        await commitIngestedEvent(finalEvent)
    }

    private func commitIngestedEvent(_ ingested: AgentEvent) async {
        var finalEvent = ingested
        // Two live Claude sessions in the same repo get a short session-id suffix so they can be told apart.
        if finalEvent.adapterId == "claude-code", let name = SessionNaming.projectName(of: finalEvent) {
            let peers = sessions.values.filter {
                $0.adapterId == "claude-code" && $0.sessionId != finalEvent.sessionId
                    && SessionNaming.projectName(of: $0) == name
                    && ($0.status == .working || $0.status == .needsAttention)
            }
            if !peers.isEmpty {
                finalEvent = SessionNaming.disambiguated(finalEvent)
                for peer in peers { sessions[peer.sessionId] = SessionNaming.disambiguated(peer) }
            }
        }
        // Update per-chat session state (tracks multiple concurrent chats cleanly)
        let isOwnNotice = finalEvent.status == .needsAttention && finalEvent.sessionId.hasPrefix("vela-")
        if finalEvent.status == .idle {
            sessions.removeValue(forKey: finalEvent.sessionId)
        } else if !isOwnNotice { // Vela's own reminders (eye break, stats, meeting) are not an agent waiting for input
            sessions[finalEvent.sessionId] = finalEvent
        }

        // Only add non-working events to history feed to avoid spam
        if finalEvent.status != .working {
            events.insert(finalEvent, at: 0)
            if events.count > 30 {
                events.removeLast(events.count - 30)
            }
        }

        if finalEvent.status == .working || finalEvent.status == .needsAttention { startSessionSweepIfNeeded() }

        // Working updates silently animate the bot doodle in the notch;
        // Done / Needs Attention / Error pop the notch toast alert + subtle chime.
        // Snoozed sessions stay silent, except approvals: an unanswered Allow/Deny would stall the agent.
        let snoozed = finalEvent.approvalId == nil && alertSnooze.isSnoozed(finalEvent.sessionId)
        let shouldAlert = !isDoNotDisturb && !isNotchHidden && !snoozed && !finalEvent.suppressAlert && finalEvent.status != .working && finalEvent.status != .idle
        // A pending Allow/Deny prompt must never be replaced or collapsed by another event.
        let disposition = shouldAlert
            ? ApprovalAlertGuard.disposition(incoming: finalEvent, active: activeAlert)
            : ApprovalAlertGuard.Disposition.show
        if shouldAlert && disposition == .deferAlert {
            deferredAlert = finalEvent
        } else if shouldAlert && disposition == .show {
            activeAlert = finalEvent
            if finalEvent.approvalId != nil { autoDismissTask?.cancel() }
            if displayMode != .expandedHub {
                displayMode = .compactAlert
                scheduleAutoDismiss(for: finalEvent)
            }
            NSSound(named: finalEvent.status == .needsAttention ? "Ping" : "Glass")?.play()
        }

        let shouldForwardToPhone = isPhonePluginInstalled
            && !finalEvent.suppressAlert
            && finalEvent.status != .working
            && finalEvent.status != .idle
            && (!onlyForwardPhoneWhenAway || isAway)
        if shouldForwardToPhone {
            // Not awaited: a slow push must not hold up the hook that is waiting for this event.
            Task { [relayDispatcher, finalEvent] in await relayDispatcher.forwardIfConfigured(event: finalEvent) }
        }
    }

    // MARK: - Session lifecycle (SessionEnd + stale sweep)
    /// Max age of a working / needs-input session with no event before it is considered dead.
    public static let staleSessionAge: TimeInterval = 900
    private static let sweepIntervalSeconds: Int = 90

    public func removeSession(_ sessionId: String) {
        sessions.removeValue(forKey: sessionId)
        sessionIngestSeq.removeValue(forKey: sessionId)
        pendingDoneTasks[sessionId]?.cancel()
        pendingDoneTasks.removeValue(forKey: sessionId)
        activeSubagentsByRoot.removeValue(forKey: sessionId)
    }

    /// Removes sessions stuck in working / needs-input with no event for `maxAge` seconds. Returns how many.
    @discardableResult
    public func sweepStaleSessions(now: Date = Date(), maxAge: TimeInterval = VelaStore.staleSessionAge) -> Int {
        let stale = sessions.values.filter {
            ($0.status == .working || $0.status == .needsAttention) && now.timeIntervalSince($0.timestamp) > maxAge
        }
        for session in stale { removeSession(session.sessionId) }
        return stale.count
    }

    /// Low-frequency sweep that only runs while at least one session is live.
    private func startSessionSweepIfNeeded() {
        guard sessionSweepTask == nil else { return }
        sessionSweepTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.sweepIntervalSeconds), tolerance: .seconds(30))
                guard !Task.isCancelled else { return }
                let keepGoing: Bool = await MainActor.run {
                    guard let self else { return false }
                    self.sweepStaleSessions()
                    let live = self.sessions.values.contains { $0.status == .working || $0.status == .needsAttention }
                    if !live { self.sessionSweepTask = nil }
                    return live
                }
                if !keepGoing { return }
            }
        }
    }

    // MARK: - Approvals
    private func expiredApprovalEvent(from event: AgentEvent) -> AgentEvent {
        let base = event.title.replacingOccurrences(of: "Approval expired · ", with: "")
        return AgentEvent(
            id: event.id, sessionId: event.sessionId, adapterId: event.adapterId, sourceName: event.sourceName,
            status: .needsAttention,
            title: "Approval expired · \(base)",
            message: "Approval expired — answer in the terminal",
            rawOutput: event.rawOutput, appBundleIds: event.appBundleIds, actionURL: event.actionURL,
            priority: .normal, timestamp: Date(), summarizedByAI: event.summarizedByAI,
            approvalId: nil, parentSessionId: event.parentSessionId, isSubagent: event.isSubagent,
            suppressAlert: event.suppressAlert, workspacePath: event.workspacePath, transcriptPath: event.transcriptPath
        )
    }

    private func applyResolvedEvent(_ updated: AgentEvent, original event: AgentEvent, approvalId: UUID) {
        sessions[event.sessionId] = updated
        if let idx = events.firstIndex(where: { $0.id == event.id || $0.approvalId == approvalId }) {
            events[idx] = updated
        }
    }

    public func resolveApproval(for event: AgentEvent, decision: ApprovalDecision) {
        guard let approvalId = event.approvalId else { return }
        // A click on an approval whose broker window already closed cannot reach Claude: say so, don't fake it.
        let expired = !ApprovalAlertGuard.isPending(event)
        Task { [approvalBroker] in
            await approvalBroker.resolve(id: approvalId, decision: decision)
        }

        let resolvedStatus: AgentStatus
        let resolvedTitle: String
        let resolvedMessage: String
        if expired {
            let e = expiredApprovalEvent(from: event)
            resolvedStatus = e.status
            resolvedTitle = e.title
            resolvedMessage = e.message
        } else {
            switch decision {
            case .allow:
                resolvedStatus = .working
                resolvedTitle = "Approved · \(event.title)"
                resolvedMessage = "Continuing in \(event.sourceName)"
            case .deny:
                // Claude keeps going after a deny (it just won't run that tool), so the session is not done.
                resolvedStatus = .working
                resolvedTitle = "Denied · \(event.title)"
                resolvedMessage = "Denied from Vela Notch"
            case .fallback:
                resolvedStatus = event.status
                resolvedTitle = event.title
                resolvedMessage = event.message
            }
        }

        let updatedEvent = AgentEvent(
            id: event.id,
            sessionId: event.sessionId,
            adapterId: event.adapterId,
            sourceName: event.sourceName,
            status: resolvedStatus,
            title: resolvedTitle,
            message: resolvedMessage,
            rawOutput: event.rawOutput,
            appBundleIds: event.appBundleIds,
            actionURL: event.actionURL,
            priority: event.priority,
            timestamp: Date(),
            startedAt: event.startedAt,
            summarizedByAI: event.summarizedByAI,
            approvalId: nil,
            parentSessionId: event.parentSessionId,
            isSubagent: event.isSubagent,
            suppressAlert: event.suppressAlert,
            workspacePath: event.workspacePath,
            transcriptPath: event.transcriptPath
        )

        applyResolvedEvent(updatedEvent, original: event, approvalId: approvalId)

        if activeAlert?.id == event.id || activeAlert?.approvalId == approvalId {
            autoDismissTask?.cancel()
            activeAlert = nil
            if displayMode == .compactAlert {
                displayMode = .collapsed
            }
            if expired && !isDoNotDisturb && !isNotchHidden {
                // Make the expiry visible instead of silently vanishing.
                activeAlert = updatedEvent
                if displayMode != .expandedHub {
                    displayMode = .compactAlert
                    scheduleAutoDismiss(for: updatedEvent)
                }
            } else {
                presentNextAfterApproval()
            }
        }
    }

    /// After an approval resolves: surface the next queued approval, else an alert held back meanwhile.
    private func presentNextAfterApproval() {
        let held = deferredAlert
        deferredAlert = nil
        // A queued approval that is about to lapse (or already did) is closed out as expired, not shown for a blink.
        for stale in events.filter({ $0.approvalId != nil && !ApprovalAlertGuard.isActionable($0) }) {
            if let id = stale.approvalId {
                Task { [approvalBroker] in await approvalBroker.resolve(id: id, decision: .fallback) }
                applyResolvedEvent(expiredApprovalEvent(from: stale), original: stale, approvalId: id)
            }
        }
        let next = events.last(where: { ApprovalAlertGuard.isActionable($0) }) ?? held
        guard let next, !isDoNotDisturb, !isNotchHidden else { return }
        activeAlert = next
        if displayMode != .expandedHub {
            displayMode = .compactAlert
            scheduleAutoDismiss(for: next)
        }
        if let held, held.id != next.id { deferredAlert = held }
    }

    /// Number of agent permission requests still waiting for a decision (the notch acts on the first).
    public var pendingApprovalCount: Int {
        var ids = Set(events.filter { ApprovalAlertGuard.isPending($0) }.compactMap(\.approvalId))
        if ApprovalAlertGuard.isPending(activeAlert), let id = activeAlert?.approvalId { ids.insert(id) }
        return ids.count
    }

    public func dismissActiveAlert() {
        if let pending = activeAlert, pending.approvalId != nil {
            resolveApproval(for: pending, decision: .fallback)
            return
        }
        autoDismissTask?.cancel()
        activeAlert = nil
        if displayMode == .compactAlert {
            displayMode = .collapsed
        }
    }

    public func clearHistory() {
        deferredAlert = nil
        events.removeAll()
        sessions.removeAll()
        dismissActiveAlert()
    }

    public func hideNotch() {
        autoDismissTask?.cancel()
        displayMode = .collapsed
        isNotchHidden = true
    }

    public func showNotch(expandHub: Bool = false) {
        isNotchHidden = false
        if expandHub {
            expand()
        }
    }

    public func toggleNotchVisibility() {
        if isNotchHidden {
            showNotch(expandHub: false)
        } else {
            hideNotch()
        }
    }

    public func toggleHub() {
        autoDismissTask?.cancel()
        if isNotchHidden {
            isNotchHidden = false
            displayMode = .expandedHub
            if selectedTab == .browsers && activeTabPeekEnabled {
                refreshActiveTabsOnDemand()
            }
            return
        }
        if displayMode == .expandedHub {
            collapse()
        } else {
            displayMode = .expandedHub
            if selectedTab == .browsers && activeTabPeekEnabled {
                refreshActiveTabsOnDemand()
            }
        }
    }

    public func collapse() {
        autoDismissTask?.cancel()
        activeInlineDrawer = .none
        // An alert that was opened has been seen. Left in place it kept the notch on "Input", "Err" or "Done".
        if activeAlert?.approvalId == nil { activeAlert = nil }
        displayMode = .collapsed
    }

    // MARK: - Notch Appearance, Resizing & First-Run Guided Tour

    private func loadNotchAppearanceSettings() {
        let defaults = UserDefaults.standard
        if let rawStyle = defaults.string(forKey: "vela.notch.shapeStyle"),
           let style = NotchShapeStyle(rawValue: rawStyle) {
            self.notchShapeStyle = style
        }
        if defaults.object(forKey: "vela.notch.widthOffset") != nil {
            self.notchWidthOffset = defaults.double(forKey: "vela.notch.widthOffset")
        }
        if defaults.object(forKey: "vela.notch.heightOffset") != nil {
            self.notchHeightOffset = defaults.double(forKey: "vela.notch.heightOffset")
        }
        if defaults.object(forKey: "vela.haptics.enabled") != nil {
            self.hapticsEnabled = defaults.bool(forKey: "vela.haptics.enabled")
        }
        self.hoverAction = NotchHoverAction.load(from: defaults)
        if defaults.bool(forKey: "vela.away.enabled") { self.awayModeEnabled = true }
        if defaults.object(forKey: "vela.header.deviceBatteries") != nil {
            self.showHeaderBatteries = defaults.bool(forKey: "vela.header.deviceBatteries")
        }
        if defaults.object(forKey: "vela.plugins.experimental") != nil {
            self.showExperimentalPlugins = defaults.bool(forKey: "vela.plugins.experimental")
        }
        if defaults.object(forKey: "vela.dictation.aiPolishEnabled") != nil {
            self.dictationAIPolishEnabled = defaults.bool(forKey: "vela.dictation.aiPolishEnabled")
        }
        if let raw = defaults.string(forKey: "vela.nowPlaying.wingLayout"), let v = NowPlayingWingLayout(rawValue: raw) {
            self.nowPlayingWingLayout = v
        }
        if let raw = defaults.string(forKey: "vela.nowPlaying.style"), let v = NowPlayingStyle(rawValue: raw) {
            self.nowPlayingStyle = v
        }
        if let raw = defaults.string(forKey: "vela.nowPlaying.indicator"), let v = NowPlayingIndicator(rawValue: raw) {
            self.nowPlayingIndicator = v
        }
        self.approvalPromptStyle = ApprovalPromptStyle.load(from: defaults)
        self.hasCompletedOnboardingTour = defaults.bool(forKey: "vela.onboarding.completed")
    }

    public var activeNotchSizePreset: NotchSizePreset? {
        for preset in NotchSizePreset.allCases {
            if abs(notchWidthOffset - preset.widthOffset) < 1 && abs(notchHeightOffset - preset.heightOffset) < 1 {
                return preset
            }
        }
        return nil
    }

    public func applyNotchSizePreset(_ preset: NotchSizePreset) {
        notchWidthOffset = preset.widthOffset
        notchHeightOffset = preset.heightOffset
    }

    public func adjustNotchSize(widthDelta: Double, heightDelta: Double) {
        notchWidthOffset = min(max(notchWidthOffset + widthDelta, -60), 340)
        notchHeightOffset = min(max(notchHeightOffset + heightDelta, -30), 280)
    }

    public func resetNotchSize() {
        applyNotchSizePreset(.standard)
    }

    public func toggleInlineDrawer(_ drawer: NotchInlineDrawer) {
        if activeInlineDrawer == drawer {
            activeInlineDrawer = .none
        } else {
            activeInlineDrawer = drawer
            if displayMode != .expandedHub {
                expand()
            }
        }
    }

    public func startOnboardingTour() {
        onboardingStep = 0
        isShowingOnboardingTour = true
        activeInlineDrawer = .none
        isNotchHidden = false
        expand(tab: .activity)
    }

    public func advanceOnboardingTour() {
        if onboardingStep < 2 {
            onboardingStep += 1
        } else {
            completeOnboardingTour()
        }
    }

    public func completeOnboardingTour() {
        isShowingOnboardingTour = false
        hasCompletedOnboardingTour = true
        UserDefaults.standard.set(true, forKey: "vela.onboarding.completed")
    }

    // MARK: - Opt-In Agent Handoff Actions (`vela-handoff`)

    public func refreshAvailableHandoffTargets() {
        availableHandoffTargets = handoffService.detectAvailableTargets()
    }

    public func isRateLimitEvent(_ event: AgentEvent) -> Bool {
        AgentHandoffService.isRateLimitEvent(event)
    }

    public func hasActivePeerWorkingInWorkspace(_ workspacePath: String?, excludingSessionId: String? = nil) -> Bool {
        guard let workspacePath, !workspacePath.isEmpty else { return false }
        return sessions.values.contains { session in
            session.status == .working
                && session.workspacePath == workspacePath
                && session.sessionId != excludingSessionId
                && !session.sessionId.hasPrefix("handoff:")
        }
    }

    public func triggerHandoff(
        from sourceEvent: AgentEvent?,
        mode: HandoffMode,
        target: HandoffTarget,
        workspaceOverride: String? = nil,
        customInstruction: String? = nil
    ) {
        guard isHandoffPluginInstalled else { return }

        let runId = UUID()
        let sessionId = "handoff:\(target.rawValue):\(runId.uuidString.prefix(6))"
        let workspace = workspaceOverride ?? sourceEvent?.workspacePath ?? lastWorkspacePath
        if let workspaceOverride, !workspaceOverride.isEmpty {
            lastWorkspacePath = workspaceOverride
        }
        activeHandoffTask?.cancel()
        activeHandoffRunId = runId
        activeHandoffSessionId = sessionId
        handoffStatusMessage = "\(mode.displayName) via \(target.displayName)…"

        // Collapse Notch immediately on GUI or interactive Terminal launches so the target window isn't covered
        if !target.isCLI || mode == .continueWork {
            collapse()
        }

        let workingEvent = AgentEvent(
            sessionId: sessionId,
            adapterId: target.rawValue,
            sourceName: "\(target.displayName) Handoff",
            status: .working,
            title: "\(mode.displayName) · \(sourceEvent?.sourceName ?? "Workspace") → \(target.displayName)",
            message: mode.isReadOnly && target.isCLI
                ? "Running read-only \(mode.displayName.lowercased()) in \(target.displayName)…"
                : "Preparing interactive handoff brief…",
            priority: .normal,
            suppressAlert: true,
            workspacePath: workspace
        )

        activeHandoffTask = Task { [weak self] in
            guard let self else { return }
            await self.ingest(event: workingEvent)
            let context = await self.handoffService.collectContext(
                for: sourceEvent,
                fallbackWorkspace: self.lastWorkspacePath,
                workspaceOverride: workspaceOverride
            )
            if let detected = context.workspacePath, !detected.isEmpty {
                self.lastWorkspacePath = detected
            }
            guard !Task.isCancelled else { return }

            let result = await self.handoffService.dispatch(
                runId: runId,
                context: context,
                mode: mode,
                target: target,
                customInstruction: customInstruction,
                onOutputChunk: { [weak self] chunk in
                    Task { @MainActor [weak self] in
                        self?.liveHandoffOutputBySessionId[sessionId] = chunk
                    }
                }
            )
            guard !Task.isCancelled else { return }

            self.liveHandoffOutputBySessionId.removeValue(forKey: sessionId)
            self.handoffResultsBySessionId[sessionId] = result
            if self.activeHandoffRunId == runId {
                self.activeHandoffRunId = nil
                self.activeHandoffSessionId = nil
                self.handoffStatusMessage = nil
            }

            let previewLine = result.output
                .split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? result.output

            let finalEvent = AgentEvent(
                sessionId: sessionId,
                adapterId: target.rawValue,
                sourceName: "\(target.displayName) Handoff",
                status: result.succeeded ? .done : .error,
                title: result.succeeded
                    ? "\(mode.displayName) ready · \(target.displayName)"
                    : "\(mode.displayName) failed · \(target.displayName)",
                message: String(previewLine.prefix(160)),
                rawOutput: result.output,
                priority: result.succeeded ? .normal : .urgent,
                suppressAlert: result.isInteractiveLaunch && result.succeeded,
                workspacePath: workspace
            )
            await self.ingest(event: finalEvent)
        }
    }

    public func cancelActiveHandoff() {
        let runId = activeHandoffRunId
        let sessionId = activeHandoffSessionId
        activeHandoffTask?.cancel()
        activeHandoffTask = nil
        activeHandoffRunId = nil
        activeHandoffSessionId = nil
        handoffStatusMessage = nil
        if let runId {
            Task { [handoffService] in
                await handoffService.cancel(runId: runId)
            }
        }
        if let sessionId {
            sessions.removeValue(forKey: sessionId)
        }
    }

    public func cancelAllHandoffs() {
        activeHandoffTask?.cancel()
        activeHandoffTask = nil
        activeHandoffRunId = nil
        activeHandoffSessionId = nil
        handoffStatusMessage = nil
        Task { [handoffService] in
            await handoffService.cancelAll()
        }
    }

    public func copyHandoffResult(for sessionId: String) {
        guard let result = handoffResultsBySessionId[sessionId] else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(result.output, forType: .string)
    }

    public func resumeHandoffInTerminal(for sessionId: String) {
        guard let result = handoffResultsBySessionId[sessionId] else { return }
        collapse()
        Task { [handoffService] in
            await handoffService.resumeInTerminal(result: result)
        }
    }

    /// Direct Prompt Dispatch from the Notch Ask/Dispatch bar (supports Auto-Mode when `target == nil`).
    @discardableResult
    public func dispatchDirectPrompt(
        _ prompt: String,
        target: HandoffTarget?,
        workspaceOverride: String? = nil
    ) -> (target: HandoffTarget, mode: HandoffMode)? {
        guard isHandoffPluginInstalled else { return nil }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if availableHandoffTargets.isEmpty {
            refreshAvailableHandoffTargets()
        }

        let resolved: (target: HandoffTarget, mode: HandoffMode)
        if let target {
            let inferredMode = AgentHandoffService.routeAutoTarget(for: trimmed, availableTargets: [target])?.mode ?? .verify
            resolved = (target, inferredMode)
        } else if let auto = AgentHandoffService.routeAutoTarget(for: trimmed, availableTargets: availableHandoffTargets) {
            resolved = auto
        } else {
            return nil
        }

        selectedTab = .activity
        triggerHandoff(
            from: nil,
            mode: resolved.mode,
            target: resolved.target,
            workspaceOverride: workspaceOverride,
            customInstruction: trimmed
        )
        return resolved
    }

    // MARK: - 1-Click In-App Self-Updater

    public func installAvailableUpdate() {
        guard let info = updateInfo, info.isUpdateAvailable, !isInstallingUpdate else { return }
        isInstallingUpdate = true
        updateInstallProgressMessage = "Starting update…"
        Task { [weak self] in
            guard let self else { return }
            let result = await self.lifecycleService.downloadAndInstallUpdate(info) { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.updateInstallProgressMessage = progress
                }
            }
            switch result {
            case .success(let msg):
                self.updateInstallProgressMessage = msg
            case .failure(let err):
                self.updateInstallProgressMessage = "Update failed: \(err.localizedDescription)"
            }
            self.isInstallingUpdate = false
        }
    }

    // MARK: - Sleep & Low-Power Mode Awareness

    private func installPowerAndSleepObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isDisplayAsleep = true
            }
        }
        wsCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isDisplayAsleep = false
                if self?.isGitPluginInstalled == true {
                    await self?.refreshOpenPullRequests()
                }
            }
        }
        NotificationCenter.default.addObserver(forName: NSNotification.Name.NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        }
    }

    // MARK: - Meeting -> Apple Reminders & Agent Handoff Bridge

    public func exportLastMeetingActionItemsToReminders() async {
        guard let note = lastSavedMeetingNote else { return }
        let items = note.actionItems.isEmpty ? [note.summary] : note.actionItems
        meetingStatusMessage = "Adding \(items.count) item(s) to Apple Reminders…"
        let res = await MeetingTranscriberService.exportActionItemsToAppleReminders(
            meetingTitle: note.title,
            items: items
        )
        if let err = res.error {
            meetingStatusMessage = "Reminders: \(err)"
        } else {
            meetingStatusMessage = "Added \(res.createdCount) action item(s) to Apple Reminders (Vela Meetings)."
        }
    }

    public func handOffLastMeetingToAgent(target: HandoffTarget) {
        guard isHandoffPluginInstalled, let note = lastSavedMeetingNote else { return }
        let actionLines = note.actionItems.map { "- \($0)" }.joined(separator: "\n")
        let instruction = """
        Follow up on meeting "\(note.title)" (\(note.meetingApp)).
        Summary: \(note.summary)
        Action items:
        \(actionLines.isEmpty ? "- Review meeting notes and propose next technical steps." : actionLines)
        """
        selectedTab = .activity
        triggerHandoff(
            from: nil,
            mode: .continueWork,
            target: target,
            workspaceOverride: lastWorkspacePath,
            customInstruction: instruction
        )
    }

    // MARK: - Opt-In Ambient Focus / Pomodoro Timer (`vela-focus`)

    public var formattedFocusRemaining: String {
        let mins = max(0, focusRemainingSeconds) / 60
        let secs = max(0, focusRemainingSeconds) % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    public func startFocusTimer(minutes: Int = 25, isBreak: Bool = false) {
        guard isFocusPluginInstalled else { return }
        isFocusBreakMode = isBreak
        focusTotalSeconds = max(1, minutes) * 60
        focusRemainingSeconds = focusTotalSeconds
        isFocusTimerRunning = true
        runFocusTimerLoop()
    }

    public func toggleFocusTimer() {
        guard isFocusPluginInstalled else { return }
        if isFocusTimerRunning {
            isFocusTimerRunning = false
            focusTimerTask?.cancel()
            focusTimerTask = nil
        } else {
            if focusRemainingSeconds <= 0 {
                focusRemainingSeconds = focusTotalSeconds
            }
            isFocusTimerRunning = true
            runFocusTimerLoop()
        }
    }

    public func resetFocusTimer() {
        isFocusTimerRunning = false
        focusTimerTask?.cancel()
        focusTimerTask = nil
        focusRemainingSeconds = focusTotalSeconds
    }

    public func stopFocusTimer() {
        isFocusTimerRunning = false
        focusTimerTask?.cancel()
        focusTimerTask = nil
    }

    private func runFocusTimerLoop() {
        focusTimerTask?.cancel()
        focusTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { break }
                guard self.isFocusTimerRunning else { break }
                if self.focusRemainingSeconds > 1 {
                    self.focusRemainingSeconds -= 1
                } else {
                    self.focusRemainingSeconds = 0
                    self.isFocusTimerRunning = false
                    NSSound(named: NSSound.Name("Glass"))?.play()
                    let doneEvent = AgentEvent(
                        sessionId: "vela-focus:\(UUID().uuidString.prefix(6))",
                        adapterId: "terminal",
                        sourceName: "Vela Focus",
                        status: .done,
                        title: self.isFocusBreakMode ? "Break finished — back to focus" : "Focus session complete!",
                        message: self.isFocusBreakMode
                            ? "Ready to start your next 25m focus sprint."
                            : "Great work! Take a 5-minute break.",
                        priority: .normal
                    )
                    await self.commitIngestedEvent(doneEvent)
                    break
                }
            }
        }
    }

    public func dismissActivityEvent(_ event: AgentEvent) {
        events.removeAll { $0.id == event.id || $0.sessionId == event.sessionId }
        sessions.removeValue(forKey: event.sessionId)
        handoffResultsBySessionId.removeValue(forKey: event.sessionId)
        liveHandoffOutputBySessionId.removeValue(forKey: event.sessionId)
        if activeAlert?.id == event.id {
            dismissActiveAlert()
        }
    }

    /// A sample event on the real notch: a finished task, or a permission request with Allow and Deny.
    public func sendDemoAlert(approval: Bool = false) {
        let demo = approval ? AgentEvent(
            sessionId: "demo-\(UUID().uuidString.prefix(6))",
            adapterId: "claude-code",
            sourceName: "Claude Code",
            status: .needsAttention,
            title: "Demo: Run npm test?",
            message: "Claude Code wants to run a command",
            commandPreview: "npm test",
            priority: .urgent,
            approvalId: UUID()
        ) : AgentEvent(
            sessionId: "demo-\(UUID().uuidString.prefix(6))",
            adapterId: "claude-code",
            sourceName: "Claude Code",
            status: .done,
            title: "Demo: Auth refactor finished",
            message: "All 24 tests passed. Click the notch anytime to inspect live sessions.",
            actionURL: URL(string: "https://rhl-ai.com/products/vela"),
            priority: .normal
        )
        Task {
            await ingest(event: demo)
        }
    }

    public func expand(tab: HubTab? = nil) {
        autoDismissTask?.cancel()
        if let tab { selectedTab = tab }
        displayMode = .expandedHub
        if selectedTab == .browsers && activeTabPeekEnabled {
            refreshActiveTabsOnDemand()
        } else if selectedTab == .ports {
            Task { await refreshListeningPorts() }
        }
    }

    public func selectTab(_ tab: HubTab) {
        guard visibleTabs.contains(tab) else { return }
        selectedTab = tab
        if tab == .browsers && activeTabPeekEnabled {
            refreshActiveTabsOnDemand()
        } else if tab == .ports {
            Task { await refreshListeningPorts() }
        }
    }

    public func selectTab(at index: Int) {
        let tabs = visibleTabs
        guard tabs.indices.contains(index) else { return }
        selectTab(tabs[index])
    }

    public func selectNextTab() {
        let tabs = visibleTabs
        guard let idx = tabs.firstIndex(of: selectedTab), tabs.count > 1 else { return }
        let nextIdx = (idx + 1) % tabs.count
        selectTab(tabs[nextIdx])
    }

    public func selectPreviousTab() {
        let tabs = visibleTabs
        guard let idx = tabs.firstIndex(of: selectedTab), tabs.count > 1 else { return }
        let prevIdx = (idx - 1 + tabs.count) % tabs.count
        selectTab(tabs[prevIdx])
    }

    // MARK: - Actions
    public func focusSource(of event: AgentEvent) {
        if event.approvalId != nil {
            resolveApproval(for: event, decision: .fallback)
        }
        if let url = event.actionURL, let browser = selectedBrowser {
            browserService.open(url: url, in: browser)
            collapse()
            return
        }
        _ = browserService.focusApp(bundleIds: event.appBundleIds, fallbackName: event.sourceName)
        collapse()
    }

    /// Silences non-approval alerts from this session for 10 minutes.
    public func snoozeAlerts(for event: AgentEvent) {
        alertSnooze.prune()
        alertSnooze.snooze(event.sessionId)
        if activeAlert?.id == event.id, event.approvalId == nil { dismissActiveAlert() }
    }

    public func isSnoozed(_ event: AgentEvent) -> Bool { alertSnooze.isSnoozed(event.sessionId) }

    public func openEventURL(_ url: URL, in browser: InstalledBrowser? = nil) {
        if let target = browser ?? selectedBrowser {
            browserService.open(url: url, in: target)
        } else {
            NSWorkspace.shared.open(url)
        }
        collapse()
    }

    public func refreshBrowsers() {
        installedBrowsers = browserService.discoverInstalledBrowsers()
        if selectedBrowserId == nil {
            selectedBrowserId = installedBrowsers.first?.id
        }
    }

    public func refreshActiveTabsOnDemand() {
        guard activeTabPeekEnabled else { return }
        var updated: [String: ActiveBrowserTab] = [:]
        for browser in installedBrowsers where browser.supportsTabPeek {
            if let tab = browserService.fetchActiveTab(for: browser) {
                updated[browser.id] = tab
            }
        }
        activeTabsByBrowser = updated
    }

    public func runAskCommand() async {
        let query = askPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !isAskRunning else { return }

        isAskRunning = true
        askReply = nil
        let browserNames = installedBrowsers.map(\.name)

        let reply = await aiService.interpretCommand(query, installedBrowserNames: browserNames) { [weak self] action in
            guard let self else { return "Unavailable" }
            return await self.executeCommandAction(action)
        }

        askReply = reply
        askPrompt = ""
        isAskRunning = false
    }

    private func executeCommandAction(_ action: AICommandAction) -> String {
        switch action {
        case .openBrowser(let browserName, let input):
            let targetBrowser: InstalledBrowser?
            if let browserName, !browserName.isEmpty {
                targetBrowser = browserService.findBrowser(matching: browserName, in: installedBrowsers) ?? selectedBrowser
            } else {
                targetBrowser = selectedBrowser
            }
            guard let browser = targetBrowser else {
                return "No browser found."
            }
            if let input, !input.isEmpty {
                browserService.openInput(input, in: browser)
                return "Opened in \(browser.name)."
            } else {
                browserService.launchOrFocus(browser)
                return "Focused \(browser.name)."
            }

        case .focusApp(let appName):
            let matchedAdapter = adapterDescriptors.first {
                $0.displayName.lowercased().contains(appName.lowercased()) || $0.id == appName.lowercased()
            }
            let ok = browserService.focusApp(
                bundleIds: matchedAdapter?.appBundleIds ?? [],
                fallbackName: appName
            )
            return ok ? "Focused \(appName)." : "Could not find running app \"\(appName)\"."

        case .message(let text):
            return text
        }
    }

    public func statusSnapshot() -> LocalEventServer.StatusSnapshot {
        LocalEventServer.StatusSnapshot(
            status: overallStatus,
            eventCount: events.count,
            latestEvent: events.first,
            isAway: isAway
        )
    }

    /// Populates in-memory preview state for visual snapshot rendering (never touches disk).
    public func seedPreviewState(
        activeAlert: AgentEvent?,
        sessions list: [AgentEvent],
        pullRequests: [GitPRSummary] = [],
        plugins: [VelaPluginManifest] = []
    ) {
        self.activeAlert = activeAlert
        self.sessions = Dictionary(uniqueKeysWithValues: list.map { ($0.sessionId, $0) })
        self.events = list
        if !pullRequests.isEmpty { self.openPullRequests = pullRequests }
        if !plugins.isEmpty { self.installedPlugins = plugins }
    }

    public func seedPreviewPorts(_ ports: [ListeningPort]) {
        self.listeningPorts = ports
    }

    // MARK: - Private
    private func scheduleAutoDismiss(for event: AgentEvent) {
        autoDismissTask?.cancel()
        // Interactive approval prompts stay visible until answered (or broker timeout);
        // other `needsAttention` alerts stay visible 14s.
        let duration: UInt64
        if event.approvalId != nil {
            // Never outlive the broker: a promoted queued approval only gets what is left of its window.
            duration = UInt64(max(1, ApprovalAlertGuard.remaining(event) - 1) * 1_000_000_000)
        } else if event.status == .needsAttention || event.status == .error {
            duration = 14_000_000_000
        } else {
            duration = 6_000_000_000
        }
        autoDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: duration)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.displayMode == .compactAlert else { return }
                if self.activeAlert?.approvalId != nil {
                    // Approval timed out unanswered: release the waiting hook and move on.
                    self.dismissActiveAlert()
                    return
                }
                self.activeAlert = nil
                self.displayMode = .collapsed
            }
        }
    }

    private func updateIdleMonitoring() {
        if awayModeEnabled {
            idleMonitor.start { [weak self] away in
                self?.isAway = away
            }
        } else {
            idleMonitor.stop()
            isAway = false
        }
    }
}
