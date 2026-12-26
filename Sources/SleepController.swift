import Foundation
import AppKit
import IOKit.pwr_mgt
import ServiceManagement

enum HelperSetupState: Equatable, Sendable {
    case ready
    case notRegistered
    case requiresApproval
    case error(String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

@MainActor
final class SleepController: ObservableObject {
    private static let autoRestoreGraceSeconds: TimeInterval = 10.0

    @Published private(set) var isSleepDisabled: Bool = false
    @Published private(set) var isTransitioning: Bool = false
    @Published private(set) var helperState: HelperSetupState = .notRegistered
    @Published private(set) var battery: BatteryStatus = PowerMonitor.fetchBatteryStatus()
    @Published private(set) var remainingSeconds: Int? = nil
    @Published private(set) var activeAgents: [DetectedAgent] = []
    @Published private(set) var isAutoManagedSession: Bool = false
    @Published private(set) var autoCooldownRemainingSeconds: Int? = nil
    @Published private(set) var isAutoSuppressedForCurrentRun: Bool = false
    @Published var statusBanner: String? = nil
    @Published var isBannerWarning: Bool = false

    @Published var autoEnableForAgents: Bool {
        didSet {
            UserDefaults.standard.set(autoEnableForAgents, forKey: Keys.autoEnableForAgents)
            if autoEnableForAgents {
                isAutoSuppressedForCurrentRun = false
                if statusBanner == Self.pausedAutoBannerText {
                    statusBanner = nil
                }
                Task {
                    await pollAgentsAndEvaluateLifecycle()
                }
            } else {
                autoCooldownEndDate = nil
                autoCooldownRemainingSeconds = nil
                isAutoSuppressedForCurrentRun = false
                if isSleepDisabled && isAutoManagedSession {
                    Task {
                        await disableSleepPrevention(banner: nil, isWarning: false)
                    }
                } else {
                    onStateChange?()
                }
            }
        }
    }

    @Published var selectedDuration: WakeDuration {
        didSet {
            UserDefaults.standard.set(selectedDuration.rawValue, forKey: Keys.selectedDuration)
            if isSleepDisabled {
                if isAutoManagedSession && selectedDuration != .indefinite {
                    // Explicit timer selection promotes an auto session into a user-timed session
                    isAutoManagedSession = false
                    autoCooldownEndDate = nil
                    autoCooldownRemainingSeconds = nil
                }
                if !isAutoManagedSession {
                    applySelectedDurationToActiveSession()
                }
            }
        }
    }

    @Published var lowBatteryCutoff: LowBatteryCutoff {
        didSet {
            UserDefaults.standard.set(lowBatteryCutoff.rawValue, forKey: Keys.lowBatteryCutoff)
        }
    }

    @Published var keepDisplayOnWhenLidOpen: Bool {
        didSet {
            UserDefaults.standard.set(keepDisplayOnWhenLidOpen, forKey: Keys.keepDisplayOn)
            if isSleepDisabled {
                updateIOPMAssertions(enabled: true)
            }
        }
    }

    @Published var showTimerInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(showTimerInMenuBar, forKey: Keys.showTimerInMenuBar)
            onStateChange?()
        }
    }

    @Published var launchAtLogin: Bool = false

    var onStateChange: (() -> Void)?

    private static let pausedAutoBannerText = "Auto-wake paused until current agent run finishes."

    private enum Keys {
        static let autoEnableForAgents = "autoEnableForAgents"
        static let selectedDuration = "selectedDuration"
        static let lowBatteryCutoff = "lowBatteryCutoff"
        static let keepDisplayOn = "keepDisplayOnWhenLidOpen"
        static let showTimerInMenuBar = "showTimerInMenuBar"
    }

    private let daemonService = SMAppService.daemon(plistName: HelperConstants.daemonPlistName)
    private var pendingEnableAfterApproval: Bool = false
    private var sessionEndDate: Date? = nil
    private var autoCooldownEndDate: Date? = nil

    private var systemSleepAssertionID: IOPMAssertionID = IOPMAssertionID(0)
    private var hasSystemSleepAssertion: Bool = false
    private var displaySleepAssertionID: IOPMAssertionID = IOPMAssertionID(0)
    private var hasDisplaySleepAssertion: Bool = false

    private var tickTimer: Timer?
    private var pollCounter: Int = 0
    private var agentPollCounter: Int = 0
    private var isPollingAgents: Bool = false

    init() {
        if UserDefaults.standard.object(forKey: Keys.autoEnableForAgents) != nil {
            self.autoEnableForAgents = UserDefaults.standard.bool(forKey: Keys.autoEnableForAgents)
        } else {
            self.autoEnableForAgents = true
        }

        let savedDuration = UserDefaults.standard.string(forKey: Keys.selectedDuration) ?? ""
        self.selectedDuration = WakeDuration(rawValue: savedDuration) ?? .indefinite

        if UserDefaults.standard.object(forKey: Keys.lowBatteryCutoff) != nil {
            let rawCutoff = UserDefaults.standard.integer(forKey: Keys.lowBatteryCutoff)
            self.lowBatteryCutoff = LowBatteryCutoff(rawValue: rawCutoff) ?? .percent10
        } else {
            self.lowBatteryCutoff = .percent10
        }

        self.keepDisplayOnWhenLidOpen = UserDefaults.standard.bool(forKey: Keys.keepDisplayOn)

        if UserDefaults.standard.object(forKey: Keys.showTimerInMenuBar) != nil {
            self.showTimerInMenuBar = UserDefaults.standard.bool(forKey: Keys.showTimerInMenuBar)
        } else {
            self.showTimerInMenuBar = true
        }

        self.launchAtLogin = Self.isLaunchAgentInstalled()

        refreshHelperRegistrationState(autoRegisterIfNeeded: true)
        startMonitoring()
    }

    var helperNeedsSetup: Bool {
        !helperState.isReady
    }

    var activeAgentsSummary: String {
        activeAgents.map(\.displayName).joined(separator: ", ")
    }

    // MARK: - Helper Registration (SMAppService.daemon)

    func refreshHelperRegistrationState(autoRegisterIfNeeded: Bool = false) {
        switch daemonService.status {
        case .enabled:
            let wasWaiting = !helperState.isReady
            helperState = .ready
            if wasWaiting {
                if pendingEnableAfterApproval {
                    pendingEnableAfterApproval = false
                    Task {
                        await enableSleepPrevention(triggeredAutomatically: false)
                    }
                } else if autoEnableForAgents && !activeAgents.isEmpty && !isSleepDisabled {
                    Task {
                        await evaluateAutoAgentLifecycle()
                    }
                }
            }
        case .requiresApproval:
            helperState = .requiresApproval
        case .notRegistered, .notFound:
            if autoRegisterIfNeeded {
                do {
                    try daemonService.register()
                    refreshHelperRegistrationState(autoRegisterIfNeeded: false)
                } catch {
                    // When user approval is pending in System Settings, register() can throw launchDeniedByUser
                    if daemonService.status == .requiresApproval {
                        helperState = .requiresApproval
                    } else if daemonService.status == .enabled {
                        helperState = .ready
                    } else {
                        helperState = .notRegistered
                    }
                }
            } else {
                helperState = .notRegistered
            }
        @unknown default:
            helperState = .notRegistered
        }
    }

    func setupHelperAndOpenSettings() {
        statusBanner = nil
        if daemonService.status == .notRegistered || daemonService.status == .notFound {
            do {
                try daemonService.register()
            } catch {
                if daemonService.status != .requiresApproval && daemonService.status != .enabled {
                    helperState = .error(error.localizedDescription)
                }
            }
        }
        refreshHelperRegistrationState(autoRegisterIfNeeded: false)
        if !helperState.isReady {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    // MARK: - Monitoring Loop

    func startMonitoring() {
        Task {
            await refreshSystemState()
            await pollAgentsAndEvaluateLifecycle()
        }

        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.handleTick()
            }
        }
    }

    func refreshSystemState() async {
        refreshHelperRegistrationState(autoRegisterIfNeeded: false)
        battery = PowerMonitor.fetchBatteryStatus()
        if !isTransitioning {
            let liveDisabled = await PowerMonitor.fetchSleepDisabled()
            if liveDisabled != isSleepDisabled {
                isSleepDisabled = liveDisabled
                if liveDisabled {
                    updateIOPMAssertions(enabled: true)
                    if !isAutoManagedSession, sessionEndDate == nil, let secs = selectedDuration.seconds {
                        sessionEndDate = Date().addingTimeInterval(secs)
                        remainingSeconds = Int(secs)
                    }
                } else {
                    updateIOPMAssertions(enabled: false)
                    isAutoManagedSession = false
                    sessionEndDate = nil
                    remainingSeconds = nil
                    autoCooldownEndDate = nil
                    autoCooldownRemainingSeconds = nil
                }
                onStateChange?()
            }
        }
    }

    private func handleTick() async {
        // Check helper approval every second while waiting for System Settings toggle
        if !helperState.isReady {
            refreshHelperRegistrationState(autoRegisterIfNeeded: false)
        }

        // Update manual countdown every second if active
        if isSleepDisabled, !isAutoManagedSession, let endDate = sessionEndDate {
            let left = Int(ceil(endDate.timeIntervalSinceNow))
            if left <= 0 {
                remainingSeconds = 0
                onStateChange?()
                await disableSleepPrevention(
                    banner: "Timer finished — normal Mac sleep restored.",
                    isWarning: false
                )
                return
            } else {
                let previousCompact = remainingSeconds.map(TimeFormatter.formatCompactMenuBar)
                remainingSeconds = left
                let nextCompact = TimeFormatter.formatCompactMenuBar(left)
                if previousCompact != nextCompact {
                    onStateChange?()
                }
            }
        }

        // Update auto-agent grace countdown when all agents have finished
        if isSleepDisabled, isAutoManagedSession, let cooldownEnd = autoCooldownEndDate {
            let left = Int(ceil(cooldownEnd.timeIntervalSinceNow))
            if left <= 0 {
                autoCooldownEndDate = nil
                autoCooldownRemainingSeconds = nil
                onStateChange?()
                await disableSleepPrevention(
                    banner: "AI agents finished — normal Mac sleep restored.",
                    isWarning: false
                )
                return
            } else if autoCooldownRemainingSeconds != left {
                autoCooldownRemainingSeconds = left
                onStateChange?()
            }
        }

        // Poll AI agents every 2 seconds
        agentPollCounter += 1
        if agentPollCounter >= 2 {
            agentPollCounter = 0
            await pollAgentsAndEvaluateLifecycle()
        }

        // Poll power & pmset every 4 seconds
        pollCounter += 1
        if pollCounter >= 4 {
            pollCounter = 0
            await refreshSystemState()

            if isSleepDisabled && !isTransitioning && shouldTriggerLowBatteryCutoff() {
                let pct = battery.percentage
                await disableSleepPrevention(
                    banner: "Auto-stopped at \(pct)% battery to prevent full drain.",
                    isWarning: true
                )
            }
        }
    }

    func pollAgentsAndEvaluateLifecycle() async {
        guard !isPollingAgents else { return }
        isPollingAgents = true
        defer { isPollingAgents = false }

        let detected = await AgentMonitor.shared.detectActiveAgents()
        if detected != activeAgents {
            activeAgents = detected
            onStateChange?()
        }
        await evaluateAutoAgentLifecycle()
    }

    private func evaluateAutoAgentLifecycle() async {
        if !activeAgents.isEmpty {
            // Agents are actively running — cancel any pending auto-off countdown
            if autoCooldownEndDate != nil || autoCooldownRemainingSeconds != nil {
                autoCooldownEndDate = nil
                autoCooldownRemainingSeconds = nil
                onStateChange?()
            }

            if autoEnableForAgents &&
                !isSleepDisabled &&
                !isTransitioning &&
                !isAutoSuppressedForCurrentRun &&
                helperState.isReady &&
                !shouldTriggerLowBatteryCutoff() {
                await enableSleepPrevention(triggeredAutomatically: true)
            }
        } else {
            // All agents are now idle — lift any temporary manual Turn-Off suppression
            if isAutoSuppressedForCurrentRun {
                isAutoSuppressedForCurrentRun = false
                if statusBanner == Self.pausedAutoBannerText {
                    statusBanner = nil
                }
            }

            if isSleepDisabled && isAutoManagedSession && autoCooldownEndDate == nil && !isTransitioning {
                autoCooldownEndDate = Date().addingTimeInterval(Self.autoRestoreGraceSeconds)
                autoCooldownRemainingSeconds = Int(Self.autoRestoreGraceSeconds)
                onStateChange?()
            }
        }
    }

    private func shouldTriggerLowBatteryCutoff() -> Bool {
        guard lowBatteryCutoff != .off else { return false }
        guard battery.hasBattery && !battery.isOnACPower && !battery.isCharging else { return false }
        return battery.percentage <= lowBatteryCutoff.rawValue
    }

    // MARK: - Sleep Toggle via XPC Helper

    func toggle() {
        guard !isTransitioning else { return }
        refreshHelperRegistrationState(autoRegisterIfNeeded: false)

        if !helperState.isReady {
            pendingEnableAfterApproval = true
            setupHelperAndOpenSettings()
            return
        }

        Task {
            if isSleepDisabled {
                let shouldSuppressAuto = autoEnableForAgents && !activeAgents.isEmpty
                isAutoSuppressedForCurrentRun = shouldSuppressAuto
                await disableSleepPrevention(
                    banner: shouldSuppressAuto ? Self.pausedAutoBannerText : nil,
                    isWarning: false
                )
            } else {
                isAutoSuppressedForCurrentRun = false
                await enableSleepPrevention(triggeredAutomatically: false)
            }
        }
    }

    func enableSleepPrevention(triggeredAutomatically: Bool = false) async {
        guard !isTransitioning else { return }
        statusBanner = nil
        isBannerWarning = false

        refreshHelperRegistrationState(autoRegisterIfNeeded: false)
        guard helperState.isReady else {
            if !triggeredAutomatically {
                pendingEnableAfterApproval = true
                setupHelperAndOpenSettings()
            }
            return
        }

        battery = PowerMonitor.fetchBatteryStatus()
        if shouldTriggerLowBatteryCutoff() {
            if !triggeredAutomatically {
                statusBanner = "Battery is at \(battery.percentage)% (at or below \(lowBatteryCutoff.label) guard). Plug in power or lower Battery Guard."
                isBannerWarning = true
            }
            return
        }

        isTransitioning = true
        onStateChange?()

        let appPID = ProcessInfo.processInfo.processIdentifier
        let xpcResult = await Self.callHelperSetSleepDisabled(true, clientPID: appPID)

        if !xpcResult.succeeded {
            statusBanner = xpcResult.errorMessage ?? "Could not communicate with DisableSleep helper."
            isBannerWarning = true
            isTransitioning = false
            onStateChange?()
            return
        }

        let verified = await PowerMonitor.fetchSleepDisabled()
        isSleepDisabled = verified
        if verified {
            isAutoManagedSession = triggeredAutomatically
            autoCooldownEndDate = nil
            autoCooldownRemainingSeconds = nil
            updateIOPMAssertions(enabled: true)
            if triggeredAutomatically {
                sessionEndDate = nil
                remainingSeconds = nil
            } else {
                applySelectedDurationToActiveSession()
            }
        } else {
            statusBanner = "pmset did not report SleepDisabled = 1."
            isBannerWarning = true
        }

        isTransitioning = false
        onStateChange?()
    }

    func disableSleepPrevention(banner: String?, isWarning: Bool) async {
        guard !isTransitioning else { return }
        isTransitioning = true
        onStateChange?()

        updateIOPMAssertions(enabled: false)
        isAutoManagedSession = false
        sessionEndDate = nil
        remainingSeconds = nil
        autoCooldownEndDate = nil
        autoCooldownRemainingSeconds = nil

        if helperState.isReady {
            let appPID = ProcessInfo.processInfo.processIdentifier
            let xpcResult = await Self.callHelperSetSleepDisabled(false, clientPID: appPID)
            if !xpcResult.succeeded {
                statusBanner = xpcResult.errorMessage ?? "Could not restore normal sleep."
                isBannerWarning = true
            }
        }

        isSleepDisabled = await PowerMonitor.fetchSleepDisabled()
        if !isSleepDisabled {
            statusBanner = banner
            isBannerWarning = isWarning
        }

        isTransitioning = false
        onStateChange?()
    }

    private func applySelectedDurationToActiveSession() {
        if let secs = selectedDuration.seconds {
            sessionEndDate = Date().addingTimeInterval(secs)
            remainingSeconds = Int(secs)
        } else {
            sessionEndDate = nil
            remainingSeconds = nil
        }
        onStateChange?()
    }

    // MARK: - XPC Client Call

    nonisolated private static func callHelperSetSleepDisabled(
        _ disabled: Bool,
        clientPID: Int32
    ) async -> (succeeded: Bool, errorMessage: String?) {
        await withCheckedContinuation { continuation in
            final class ResumeGate: @unchecked Sendable {
                private let lock = NSLock()
                private var resumed = false
                private let cont: CheckedContinuation<(succeeded: Bool, errorMessage: String?), Never>
                private let connection: NSXPCConnection

                init(
                    _ cont: CheckedContinuation<(succeeded: Bool, errorMessage: String?), Never>,
                    connection: NSXPCConnection
                ) {
                    self.cont = cont
                    self.connection = connection
                }

                func resumeOnce(_ value: (succeeded: Bool, errorMessage: String?), invalidate: Bool = true) {
                    lock.lock()
                    let shouldResume = !resumed
                    resumed = true
                    lock.unlock()
                    guard shouldResume else { return }
                    cont.resume(returning: value)
                    if invalidate {
                        connection.invalidate()
                    }
                }
            }

            let connection = NSXPCConnection(machServiceName: HelperConstants.machServiceName, options: .privileged)
            connection.setCodeSigningRequirement(HelperConstants.helperRequirement)
            connection.remoteObjectInterface = NSXPCInterface(with: DisableSleepHelperProtocol.self)

            let gate = ResumeGate(continuation, connection: connection)

            connection.invalidationHandler = {
                gate.resumeOnce(
                    (false, "Helper connection closed. Ensure DisableSleep is allowed in System Settings → Login Items & Extensions."),
                    invalidate: false
                )
            }

            connection.resume()

            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                gate.resumeOnce((false, error.localizedDescription))
            } as? DisableSleepHelperProtocol

            guard let proxy else {
                gate.resumeOnce((false, "Failed to create XPC helper proxy."))
                return
            }

            proxy.setSleepDisabled(disabled, clientPID: clientPID) { ok, errMsg in
                gate.resumeOnce((ok, errMsg))
            }
        }
    }

    // MARK: - Clean Termination

    func cleanupBeforeTermination() {
        tickTimer?.invalidate()
        tickTimer = nil
        updateIOPMAssertions(enabled: false)
        // Note: DisableSleepHelper also monitors this app's PID via kernel kqueue (NOTE_EXIT)
        // and automatically restores `pmset -a disablesleep 0` the instant this process exits.
    }

    // MARK: - IOPMAssertions (CPU / Network / Optional Display Awake)

    private func updateIOPMAssertions(enabled: Bool) {
        if enabled {
            if !hasSystemSleepAssertion {
                var id = IOPMAssertionID(0)
                let kr = IOPMAssertionCreateWithName(
                    "PreventUserIdleSystemSleep" as CFString,
                    IOPMAssertionLevel(kIOPMAssertionLevelOn),
                    "DisableSleep — Keep Agents Working" as CFString,
                    &id
                )
                if kr == kIOReturnSuccess {
                    systemSleepAssertionID = id
                    hasSystemSleepAssertion = true
                }
            }

            if keepDisplayOnWhenLidOpen && !hasDisplaySleepAssertion {
                var id = IOPMAssertionID(0)
                let kr = IOPMAssertionCreateWithName(
                    "PreventUserIdleDisplaySleep" as CFString,
                    IOPMAssertionLevel(kIOPMAssertionLevelOn),
                    "DisableSleep — Keep Display Awake" as CFString,
                    &id
                )
                if kr == kIOReturnSuccess {
                    displaySleepAssertionID = id
                    hasDisplaySleepAssertion = true
                }
            } else if !keepDisplayOnWhenLidOpen && hasDisplaySleepAssertion {
                IOPMAssertionRelease(displaySleepAssertionID)
                hasDisplaySleepAssertion = false
            }
        } else {
            if hasSystemSleepAssertion {
                IOPMAssertionRelease(systemSleepAssertionID)
                hasSystemSleepAssertion = false
            }
            if hasDisplaySleepAssertion {
                IOPMAssertionRelease(displaySleepAssertionID)
                hasDisplaySleepAssertion = false
            }
        }
    }

    // MARK: - Launch at Login (Per-User LaunchAgent)

    private static let launchAgentLabel = "com.filipbukovina.DisableSleep"

    private static func launchAgentURL() -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(launchAgentLabel).plist")
    }

    private static func isLaunchAgentInstalled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentURL().path)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        let plistURL = Self.launchAgentURL()
        if enabled {
            do {
                try FileManager.default.createDirectory(
                    at: plistURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let executablePath = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments[0]
                let plist: [String: Any] = [
                    "Label": Self.launchAgentLabel,
                    "ProgramArguments": [executablePath, "--launched-at-login"],
                    "RunAtLoad": true,
                    "KeepAlive": false,
                    "ProcessType": "Interactive"
                ]
                let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                try data.write(to: plistURL, options: .atomic)
                launchAtLogin = true
            } catch {
                statusBanner = "Could not enable Launch at Login: \(error.localizedDescription)"
                isBannerWarning = true
                launchAtLogin = false
            }
        } else {
            try? FileManager.default.removeItem(at: plistURL)
            launchAtLogin = false
        }
    }
}
