import Cocoa
import SwiftUI
import ServiceManagement
import LocalAuthentication
import UserNotifications

// MARK: - Localization

/// Languages of the interface. Texts live in `Strings/<code>.json`, one flat file per language.
enum AppLanguage: String, CaseIterable {
    case system
    case en
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case es, ja, ko

    /// Written in the language itself, so it can be found whatever the current language is.
    var nativeName: String {
        switch self {
        case .system: return L("language.system")
        case .en: return "English"
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .es: return "Español"
        case .ja: return "日本語"
        case .ko: return "한국어"
        }
    }

    /// First supported entry of the user's language list, English if there is none.
    static func matching(_ preferred: [String]) -> AppLanguage {
        for identifier in preferred {
            let parts = identifier.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
            switch parts.first?.lowercased() {
            case "zh", "yue":
                if parts.contains("Hant") { return .zhHant }
                if parts.contains("Hans") { return .zhHans }
                return parts.contains(where: ["TW", "HK", "MO"].contains) ? .zhHant : .zhHans
            case "en": return .en
            case "es": return .es
            case "ja": return .ja
            case "ko": return .ko
            default: continue
            }
        }
        return .en
    }
}

/// Main thread only.
final class Localizer {
    static let shared = Localizer()
    private static let settingKey = "appLanguage"

    private(set) var choice: AppLanguage
    private var texts: [String: String] = [:]
    private let english: [String: String]

    private init() {
        choice = UserDefaults.standard.string(forKey: Self.settingKey).flatMap(AppLanguage.init) ?? .system
        english = Self.load(.en)
        texts = Self.load(resolved)
    }

    private var resolved: AppLanguage {
        choice == .system ? AppLanguage.matching(Locale.preferredLanguages) : choice
    }

    var appName: String {
        switch resolved {
        case .zhHans: return "防休眠开关"
        case .zhHant: return "防睡眠開關"
        default: return "ShutAwake"
        }
    }

    func choose(_ language: AppLanguage) {
        choice = language
        UserDefaults.standard.set(language.rawValue, forKey: Self.settingKey)
        texts = Self.load(resolved)
    }

    func text(_ key: String, _ values: [String: Any]) -> String {
        Self.fill(texts[key] ?? english[key] ?? key, values)
    }

    /// Single pass, so a value that happens to contain braces is never expanded again.
    static func fill(_ template: String, _ values: [String: Any]) -> String {
        guard !values.isEmpty else { return template }
        var result = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            let name = String(rest[rest.index(after: open)..<close])
            result += rest[..<open]
            if let value = values[name] {
                result += "\(value)"
            } else {
                result += rest[open...close]
            }
            rest = rest[rest.index(after: close)...]
        }
        return result + rest
    }

    private static func load(_ language: AppLanguage) -> [String: String] {
        guard let url = Bundle.main.url(forResource: language.rawValue, withExtension: "json", subdirectory: "Strings"),
              let data = try? Data(contentsOf: url),
              let texts = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return [:] }
        return texts
    }
}

/// Text for the current language; `{name}` in the text is replaced by `values["name"]`.
func L(_ key: String, _ values: [String: Any] = [:]) -> String {
    Localizer.shared.text(key, values)
}

// MARK: - Banner Model

struct Banner: Equatable {
    /// `.declined`: fingerprint cancelled or not accepted; the banner offers the password instead.
    enum Kind { case info, success, error, declined }
    let text: String
    let kind: Kind
}

struct SystemMetrics: Equatable {
    var cpuTempCelsius: Double? = nil
    var fanCount: Int = 0
    var fanStopped: Bool = true
    var fanRPM: Int = 0
    var fanPercent: Int = 0
    var systemWatts: Double? = nil
    var isOnACPower: Bool = false
    var batteryPercent: Double? = nil
    var memoryUsedGB: Double? = nil
    var memoryTotalGB: Double? = nil
    var memoryPercent: Int? = nil

    static func from(_ snap: HardwareSnapshot) -> SystemMetrics {
        SystemMetrics(
            cpuTempCelsius: snap.cpuTempValid ? snap.cpuTempCelsius : nil,
            fanCount: Int(snap.fanCount),
            fanStopped: snap.fanStopped,
            fanRPM: Int(snap.fanRPM.rounded()),
            fanPercent: Int(snap.fanPercent.rounded()),
            systemWatts: snap.powerValid ? snap.systemWatts : nil,
            isOnACPower: snap.isOnACPower,
            batteryPercent: snap.batteryValid ? snap.batteryPercent : nil,
            memoryUsedGB: snap.memoryValid ? snap.memoryUsedGB : nil,
            memoryTotalGB: snap.memoryValid ? snap.memoryTotalGB : nil,
            memoryPercent: snap.memoryValid ? Int(snap.memoryPercent.rounded()) : nil
        )
    }
}

// MARK: - Auto Protection

/// The two values the user can set in the panel.
struct GuardLimits: Equatable {
    /// Below this charge, while running on battery.
    var batteryPercent = 20
    /// Above this temperature (hottest sensor).
    var celsius = 85

    static let batteryRange = 10...50
    static let celsiusRange = 50...95
    static let step = 5

    private static let batteryKey = "guardBatteryPercent"
    private static let celsiusKey = "guardCelsius"

    /// Nearest step inside the range.
    static func snap(_ value: Double, to range: ClosedRange<Int>) -> Int {
        let stepped = Int((value / Double(step)).rounded()) * step
        return min(max(stepped, range.lowerBound), range.upperBound)
    }

    static func load(from store: UserDefaults = .standard) -> GuardLimits {
        var limits = GuardLimits()
        if let saved = store.object(forKey: batteryKey) as? Int {
            limits.batteryPercent = snap(Double(saved), to: batteryRange)
        }
        if let saved = store.object(forKey: celsiusKey) as? Int {
            limits.celsius = snap(Double(saved), to: celsiusRange)
        }
        return limits
    }

    func save(to store: UserDefaults = .standard) {
        store.set(batteryPercent, forKey: Self.batteryKey)
        store.set(celsius, forKey: Self.celsiusKey)
    }
}

/// Decides when "stay awake with the lid closed" has to be switched off by itself.
struct GuardPolicy {
    /// The temperature has to stay above the limit this long, so a short burst of work does not trigger it.
    static let hotSeconds: TimeInterval = 60
    static let checkInterval: TimeInterval = 15

    enum Reason: Equatable, Codable {
        case lowBattery(percent: Int, limit: Int)
        case tooHot(celsius: Int, limit: Int)

        var text: String {
            switch self {
            case .lowBattery(let percent, let limit):
                return L("reason.battery", ["percent": percent, "limit": limit])
            case .tooHot(let celsius, let limit):
                return L("reason.heat", ["celsius": celsius, "limit": limit])
            }
        }
    }

    private var hotSince: TimeInterval?

    static func isBatteryLow(_ metrics: SystemMetrics, limits: GuardLimits) -> Bool {
        guard !metrics.isOnACPower, let percent = metrics.batteryPercent else { return false }
        return percent < Double(limits.batteryPercent)
    }

    /// `now` is any clock in seconds that only moves forward.
    mutating func evaluate(_ metrics: SystemMetrics, limits: GuardLimits, now: TimeInterval) -> Reason? {
        if Self.isBatteryLow(metrics, limits: limits), let percent = metrics.batteryPercent {
            return .lowBattery(percent: Int(percent), limit: limits.batteryPercent)
        }
        // A failed reading says nothing either way: keep the current countdown.
        guard let celsius = metrics.cpuTempCelsius else { return nil }
        guard celsius > Double(limits.celsius) else {
            hotSince = nil
            return nil
        }
        let start = hotSince ?? now
        hotSince = start
        return now - start >= Self.hotSeconds ? .tooHot(celsius: Int(celsius.rounded()), limit: limits.celsius) : nil
    }
}

/// Why and when the protection last switched itself off. Stored as data, so it follows the language.
struct AutoOffRecord: Codable, Equatable {
    let date: Date
    let reason: GuardPolicy.Reason

    private static let key = "lastAutoOff"

    var text: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d HH:mm"
        return L("guard.log", ["time": formatter.string(from: date), "reason": reason.text])
    }

    static func load() -> AutoOffRecord? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(AutoOffRecord.self, from: $0) }
    }

    static func save(_ record: AutoOffRecord?) {
        UserDefaults.standard.set(record.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }
}

enum ScreenSaverReading: Equatable {
    case minutes(Int)
    /// Never configured: macOS uses its own default.
    case unset
    case failed

    var minutes: Int? {
        if case .minutes(let value) = self { return value }
        return nil
    }
}

struct TopMemoryApp: Identifiable, Equatable {
    let id: String
    let displayName: String
    let bundlePath: String
    let bytes: UInt64
    let procCount: Int
    let pids: [pid_t]
    var canQuit: Bool = false

    var formattedMemory: String {
        let gib = Double(bytes) / (1024.0 * 1024.0 * 1024.0)
        if gib >= 10.0 {
            return String(format: "%.1f GB", gib)
        } else if gib >= 1.0 {
            return String(format: "%.2f GB", gib)
        } else {
            let mib = Double(bytes) / (1024.0 * 1024.0)
            return String(format: "%.0f MB", max(1.0, mib))
        }
    }

    static func parseList(_ cList: TopMemoryList) -> [TopMemoryApp] {
        let count = Int(min(cList.count, SG_TOP_MEMORY_MAX))
        guard count > 0 else { return [] }

        return withUnsafeBytes(of: cList.items) { raw -> [TopMemoryApp] in
            let itemsPtr = raw.bindMemory(to: TopMemoryItem.self)
            var result: [TopMemoryApp] = []
            result.reserveCapacity(count)

            for i in 0..<count {
                let item = itemsPtr[i]
                let rawName = cString(from: item.name)
                let bundlePath = cString(from: item.bundlePath)
                let pids = pidArray(from: item.pids, count: Int(item.pidCount))

                var localizedName = rawName
                if !bundlePath.isEmpty {
                    let dn = FileManager.default.displayName(atPath: bundlePath)
                    if !dn.isEmpty {
                        localizedName = dn.hasSuffix(".app") ? String(dn.dropLast(4)) : dn
                    }
                }

                let id = bundlePath.isEmpty ? rawName : bundlePath
                result.append(TopMemoryApp(
                    id: id,
                    displayName: localizedName,
                    bundlePath: bundlePath,
                    bytes: item.bytes,
                    procCount: Int(item.procCount),
                    pids: pids
                ))
            }
            return result
        }
    }

    /// Running instances that may receive a normal quit request. Empty for bare processes
    /// (node, virtual machines...), system components, input methods and this app itself.
    func quitTargets(in running: [NSRunningApplication]) -> [NSRunningApplication] {
        guard !bundlePath.isEmpty,
              bundlePath != Bundle.main.bundlePath,
              !pids.contains(getpid()),
              !bundlePath.contains("/System/Library/"),
              !bundlePath.contains("/Input Methods/") else { return [] }

        let bundleName = (bundlePath as NSString).lastPathComponent
        return running.filter { candidate in
            guard candidate.activationPolicy != .prohibited,
                  let path = candidate.bundleURL?.path else { return false }
            if path == bundlePath { return true }
            // Same app reached through another path (e.g. Safari lives in a cryptex volume).
            return pids.contains(candidate.processIdentifier)
                && !path.contains(".app/")
                && (path as NSString).lastPathComponent == bundleName
        }
    }

    /// Call on the main thread: reads NSWorkspace.
    static func resolvingQuittable(_ apps: [TopMemoryApp]) -> [TopMemoryApp] {
        let running = NSWorkspace.shared.runningApplications
        return apps.map { app in
            var resolved = app
            resolved.canQuit = !app.quitTargets(in: running).isEmpty
            return resolved
        }
    }

    private static func cString<T>(from tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return "" }
            return String(cString: base)
        }
    }

    private static func pidArray<T>(from tuple: T, count: Int) -> [pid_t] {
        withUnsafeBytes(of: tuple) { raw in
            let buf = raw.bindMemory(to: Int32.self)
            let n = min(max(0, count), buf.count)
            return (0..<n).map { pid_t(buf[$0]) }
        }
    }
}

// MARK: - SleepManager

final class SleepManager: ObservableObject {
    // Global lid-closed sleep prevention (`pmset -a disablesleep`)
    @Published var isSleepDisabled: Bool = false
    // True when the last read failed: the values shown are the last known ones.
    @Published var sleepReadFailed: Bool = false
    @Published var timersReadFailed: Bool = false

    // Applied system values (minutes; 0 = Never)
    @Published var screenSaver: ScreenSaverReading = .unset
    @Published var batteryDisplayMinutes: Int = 10
    @Published var acDisplayMinutes: Int = 10

    // Editable drafts bound to pickers
    @Published var draftScreenSaverMinutes: Int? = nil
    @Published var draftBatteryDisplayMinutes: Int = 10
    @Published var draftACDisplayMinutes: Int = 10

    @Published var isBusy: Bool = false
    // sudo accepts Touch ID on this Mac.
    @Published var isTouchIDReady: Bool = false
    // There is a sensor with enrolled fingers, and it can be reached right now.
    @Published var isFingerprintUsable: Bool = false
    @Published var launchAtLogin: Bool = false
    @Published var loginNeedsApproval: Bool = false
    @Published var showTouchIDGuide: Bool = false
    @Published var copiedCommand: Bool = false
    @Published var banner: Banner? = nil
    @Published var metrics: SystemMetrics = SystemMetrics()
    @Published var showTopMemory: Bool = false
    @Published var topMemoryApps: [TopMemoryApp] = []
    @Published var armedQuitAppID: String? = nil
    // The passwordless rule that lets the protection restore sleep while nobody is there.
    @Published var isGuardRuleInstalled: Bool = false
    @Published private(set) var guardLimits = GuardLimits.load()
    @Published var showGuardLimits: Bool = false
    // Kept until dismissed.
    @Published private(set) var autoOffRecord: AutoOffRecord? = AutoOffRecord.load()
    @Published private(set) var language: AppLanguage = Localizer.shared.choice

    var onStateChange: (() -> Void)?
    var onErrorWhilePanelClosed: (() -> Void)?
    var onQuitRequest: (() -> Void)?

    private var refreshTimer: Timer?
    private var hardwareTimer: Timer?
    private var bannerClearWork: DispatchWorkItem?
    private var armClearWork: DispatchWorkItem?
    private var iconCache: [String: NSImage] = [:]
    private let workQueue = DispatchQueue(label: "io.github.alaricmakes.ShutAwake.work", qos: .userInitiated)
    private let hardwareQueue = DispatchQueue(label: "io.github.alaricmakes.ShutAwake.hardware", qos: .utility)
    // Separate from workQueue, which stays blocked while a password dialog is open.
    private let guardQueue = DispatchQueue(label: "io.github.alaricmakes.ShutAwake.guard", qos: .userInitiated)
    private var guardTimer: Timer?
    private var guardPolicy = GuardPolicy()
    private var guardActivity: NSObjectProtocol?
    private var isAutoRestoring = false
    private var hasReportedGuardFailure = false
    private var passwordRetry: (() -> Void)?
    private var hasInitializedTimers = false
    private(set) var isPanelOpen = false
    // Bumped on every open, so results from an earlier panel session are dropped.
    private var panelSession = 0

    static let standardMinutePresets: [Int] = [1, 2, 5, 10, 20, 30, 60, 120, 180, 0]

    static let touchIDCommand = "sudo cp /etc/pam.d/sudo_local.template /etc/pam.d/sudo_local && sudo sed -i '' 's/^#\\(auth.*pam_tid\\.so\\)/\\1/' /etc/pam.d/sudo_local"

    var usesFingerprint: Bool { isTouchIDReady && isFingerprintUsable }
    /// Nothing to offer on a Mac without a sensor, or once it is set up.
    var canSetUpTouchID: Bool { !isTouchIDReady && isFingerprintUsable }

    func setLanguage(_ language: AppLanguage) {
        guard language != self.language else { return }
        Localizer.shared.choose(language)
        // A finished message would stay in the old language; one still in progress is replaced soon anyway.
        if !isBusy { clearBanner() }
        self.language = language
        onStateChange?()
    }

    func setGuardLimits(_ limits: GuardLimits) {
        guard limits != guardLimits else { return }
        guardLimits = limits
        limits.save()
    }

    var screenSaverMinutes: Int? { screenSaver.minutes }

    var hasPendingTimerChanges: Bool {
        draftScreenSaverMinutes != screenSaverMinutes
            || draftBatteryDisplayMinutes != batteryDisplayMinutes
            || draftACDisplayMinutes != acDisplayMinutes
    }

    var pendingDisplaySleepNeedsAuth: Bool {
        draftBatteryDisplayMinutes != batteryDisplayMinutes
            || draftACDisplayMinutes != acDisplayMinutes
    }

    init() {
        refreshLaunchAtLoginStatus()
        refreshStatus()

        // No background polling: refresh only on wake and when the panel is visible.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshStatus()
        }
    }

    deinit {
        refreshTimer?.invalidate()
        hardwareTimer?.invalidate()
        guardTimer?.invalidate()
    }

    // MARK: Panel Lifecycle

    func panelDidOpen() {
        isPanelOpen = true
        panelSession += 1
        refreshStatus()
        refreshHardware()
        refreshLaunchAtLoginStatus()
        startPolling()
        // A result that arrived while the panel was closed starts its countdown now.
        if let kind = banner?.kind, kind != .info { scheduleBannerClear(kind) }
    }

    func panelDidClose() {
        isPanelOpen = false
        stopPolling()
        showTouchIDGuide = false
        showTopMemory = false
        showGuardLimits = false
        clearTopMemoryCache()
    }

    // MARK: Polling (only while panel is open)

    private func startPolling() {
        if refreshTimer == nil {
            refreshTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
                guard let self = self, !self.isBusy else { return }
                self.refreshStatus()
            }
        }
        if hardwareTimer == nil {
            hardwareTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                self.refreshHardware()
                if self.showTopMemory {
                    self.refreshTopMemory()
                }
            }
        }
    }

    private func stopPolling() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        hardwareTimer?.invalidate()
        hardwareTimer = nil
    }

    func refreshHardware() {
        let session = panelSession
        hardwareQueue.async { [weak self] in
            let snap = sg_read_hardware_snapshot()
            let updated = SystemMetrics.from(snap)
            DispatchQueue.main.async {
                guard let self = self, self.isPanelOpen, self.panelSession == session else { return }
                self.metrics = updated
            }
        }
    }

    func toggleTopMemory() {
        if showTopMemory {
            showTopMemory = false
            clearTopMemoryCache()
        } else {
            // Fetch (~7ms) before expanding so the popover resizes once directly to final height.
            let session = panelSession
            hardwareQueue.async { [weak self] in
                let raw = sg_read_top_memory_apps(5)
                let parsed = TopMemoryApp.parseList(raw)
                DispatchQueue.main.async {
                    guard let self = self, self.isPanelOpen, self.panelSession == session else { return }
                    self.topMemoryApps = TopMemoryApp.resolvingQuittable(parsed)
                    self.showTopMemory = true
                }
            }
        }
    }

    func refreshTopMemory() {
        let session = panelSession
        hardwareQueue.async { [weak self] in
            let raw = sg_read_top_memory_apps(5)
            let parsed = TopMemoryApp.parseList(raw)
            DispatchQueue.main.async {
                guard let self = self, self.isPanelOpen, self.panelSession == session,
                      self.showTopMemory else { return }
                self.topMemoryApps = TopMemoryApp.resolvingQuittable(parsed)
            }
        }
    }

    func clearTopMemoryCache() {
        armClearWork?.cancel()
        armedQuitAppID = nil
        topMemoryApps = []
        iconCache.removeAll()
    }

    func appIcon(for app: TopMemoryApp) -> NSImage? {
        guard !app.bundlePath.isEmpty else { return nil }
        if let cached = iconCache[app.bundlePath] {
            return cached
        }
        let icon = NSWorkspace.shared.icon(forFile: app.bundlePath)
        icon.size = NSSize(width: 18, height: 18)
        iconCache[app.bundlePath] = icon
        return icon
    }

    func armQuit(_ app: TopMemoryApp) {
        guard app.canQuit else { return }
        armClearWork?.cancel()
        armedQuitAppID = app.id
        let work = DispatchWorkItem { [weak self] in
            if self?.armedQuitAppID == app.id {
                self?.armedQuitAppID = nil
            }
        }
        armClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: work)
    }

    func confirmQuit(_ app: TopMemoryApp) {
        armClearWork?.cancel()
        armedQuitAppID = nil
        guard app.canQuit else { return }

        // Only the normal quit request, so apps can still ask to save. Never signal processes.
        var sentTerminate = false
        for target in app.quitTargets(in: NSWorkspace.shared.runningApplications) where target.terminate() {
            sentTerminate = true
        }

        if sentTerminate {
            showBanner(L("memory.quit_sent", ["app": app.displayName]), .success)
            let session = panelSession
            for delay in [0.8, 2.2] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self = self, self.isPanelOpen, self.panelSession == session else { return }
                    self.refreshHardware()
                    if self.showTopMemory { self.refreshTopMemory() }
                }
            }
        } else {
            showBanner(L("memory.quit_failed", ["app": app.displayName]), .error)
        }
    }

    func openActivityMonitor() {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Banner

    func showBanner(_ text: String, _ kind: Banner.Kind, autoHide: Bool = true) {
        bannerClearWork?.cancel()
        banner = Banner(text: text, kind: kind)
        guard autoHide else { return }
        if kind == .error && !isPanelOpen {
            // The auth dialog closes the panel: keep the error and let the app reopen it.
            onErrorWhilePanelClosed?()
            return
        }
        scheduleBannerClear(kind)
    }

    private func scheduleBannerClear(_ kind: Banner.Kind) {
        bannerClearWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.banner = nil
        }
        bannerClearWork = work
        let seconds: Double
        switch kind {
        case .declined: seconds = 12.0
        case .error: seconds = 6.0
        case .info, .success: seconds = 3.5
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func clearBanner() {
        bannerClearWork?.cancel()
        banner = nil
    }

    // MARK: Fingerprint Declined

    /// Cancelling means cancelling: nothing else pops up. The password stays one click away.
    private func handleCancelled(_ result: PrivilegedResult, panelWasOpen: Bool, retryWithPassword: @escaping () -> Void) {
        guard result.canUsePassword else {
            clearBanner()
            return
        }
        passwordRetry = retryWithPassword
        showBanner(L("auth.declined"), .declined)
        // The fingerprint dialog closes the panel: bring it back so the button can be used.
        if panelWasOpen && !isPanelOpen { onErrorWhilePanelClosed?() }
    }

    func retryWithPassword() {
        let retry = passwordRetry
        passwordRetry = nil
        clearBanner()
        retry?()
    }

    // MARK: Helpers

    static func formatMinutes(_ minutes: Int) -> String {
        if minutes <= 0 { return L("time.never") }
        if minutes % 60 == 0 { return L("time.hours", ["hours": minutes / 60]) }
        if minutes > 60 { return L("time.hours_minutes", ["hours": minutes / 60, "minutes": minutes % 60]) }
        return L("time.minutes", ["minutes": minutes])
    }

    func optionsIncluding(_ currentValue: Int) -> [Int] {
        if Self.standardMinutePresets.contains(currentValue) {
            return Self.standardMinutePresets
        }
        var nonZero = Self.standardMinutePresets.filter { $0 > 0 }
        if currentValue > 0 { nonZero.append(currentValue) }
        nonZero.sort()
        nonZero.append(0)
        return nonZero
    }

    func revertTimerDrafts() {
        draftScreenSaverMinutes = screenSaverMinutes
        draftBatteryDisplayMinutes = batteryDisplayMinutes
        draftACDisplayMinutes = acDisplayMinutes
    }

    func refreshLaunchAtLoginStatus() {
        let status = SMAppService.mainApp.status
        launchAtLogin = (status == .enabled)
        loginNeedsApproval = (status == .requiresApproval)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshLaunchAtLoginStatus()
            if enabled && loginNeedsApproval { promptLoginApproval() }
        } catch {
            refreshLaunchAtLoginStatus()
            if enabled && loginNeedsApproval {
                promptLoginApproval()
                return
            }
            showBanner(L("banner.login_failed", ["error": error.localizedDescription]), .error)
        }
    }

    private func promptLoginApproval() {
        showBanner(L("banner.login_allow"), .error)
        SMAppService.openSystemSettingsLoginItems()
    }

    func openSystemLockScreenSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func refreshStatus() {
        workQueue.async { [weak self] in
            guard let self = self else { return }
            let disabled = Self.querySleepDisabled()
            let display = Self.queryDisplaySleepMinutes()
            let screenSaver = Self.queryScreenSaver()
            let ruleInstalled = Self.guardRuleExists()
            let tidReady = Self.checkTouchIDForSudoEnabled()
            let fingerprintUsable = Self.isFingerprintAvailable()

            DispatchQueue.main.async {
                let wasEditing = self.hasInitializedTimers && self.hasPendingTimerChanges

                self.applySleepReading(disabled)
                self.applyDisplayReading(display)
                self.screenSaver = screenSaver
                self.isGuardRuleInstalled = ruleInstalled
                self.isFingerprintUsable = fingerprintUsable
                if tidReady && self.showTouchIDGuide {
                    self.showTouchIDGuide = false
                    self.showBanner(L("banner.touchid_done"), .success)
                }
                self.isTouchIDReady = tidReady

                if !wasEditing {
                    self.revertTimerDrafts()
                    self.hasInitializedTimers = true
                }
                self.onStateChange?()
            }
        }
    }

    private func applySleepReading(_ disabled: Bool?) {
        if let disabled = disabled { isSleepDisabled = disabled }
        sleepReadFailed = (disabled == nil)
        updateGuardMonitoring()
    }

    private func applyDisplayReading(_ display: DisplaySleep?) {
        if let battery = display?.battery { batteryDisplayMinutes = battery }
        if let ac = display?.ac { acDisplayMinutes = ac }
        timersReadFailed = (display == nil)
    }

    /// Re-reads the switch right now (~10ms), for decisions that must not use a stale value.
    func syncSleepState() {
        applySleepReading(Self.querySleepDisabled())
        onStateChange?()
    }

    // MARK: Toggle Lid-Closed Sleep

    func setSleepDisabled(_ targetDisabled: Bool, usePassword: Bool = false, completion: ((Bool) -> Void)? = nil) {
        guard !isBusy else { completion?(false); return }
        guard targetDisabled != isSleepDisabled else { completion?(true); return }
        isBusy = true
        let panelWasOpen = isPanelOpen
        if !targetDisabled && isGuardRuleInstalled {
            showBanner(L("banner.restoring"), .info, autoHide: false)
        } else {
            showAuthBanner(usePassword: usePassword)
        }

        let cmd = "/usr/bin/pmset -a disablesleep \(targetDisabled ? "1" : "0")"
        let limits = guardLimits

        workQueue.async { [weak self] in
            guard let self = self else { return }

            // The protection would switch it straight back off, so say so before asking for a fingerprint.
            if targetDisabled, Self.guardRuleExists(), GuardPolicy.isBatteryLow(SystemMetrics.from(sg_read_hardware_snapshot()), limits: limits) {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.showBanner(L("banner.battery_low", ["limit": limits.batteryPercent]), .error)
                    completion?(false)
                }
                return
            }

            let result: PrivilegedResult
            if !targetDisabled, Self.guardRuleExists(), Self.restoreSleepWithoutPassword() {
                result = .succeeded
            } else {
                result = Self.runPrivilegedShellCommand(cmd, usePassword: usePassword)
            }
            let actual = Self.querySleepDisabled()

            DispatchQueue.main.async { [self] in
                self.isBusy = false
                self.applySleepReading(actual)

                let confirmed = result.success && actual == targetDisabled
                if confirmed {
                    if targetDisabled { self.dismissAutoOffRecord() }
                    self.showBanner(targetDisabled ? L("banner.turned_on") : L("banner.turned_off"), .success)
                } else if result.cancelled {
                    self.handleCancelled(result, panelWasOpen: panelWasOpen) { [weak self] in
                        self?.setSleepDisabled(targetDisabled, usePassword: true, completion: completion)
                    }
                } else if result.success && actual == nil {
                    self.showBanner(L("banner.state_unknown"), .error)
                } else {
                    self.showBanner(result.error ?? L("banner.switch_failed"), .error)
                }
                self.onStateChange?()
                completion?(confirmed)
            }
        }
    }

    private func showAuthBanner(usePassword: Bool) {
        showBanner(usesFingerprint && !usePassword ? L("auth.touchid") : L("auth.password"), .info, autoHide: false)
    }

    // MARK: Auto Protection

    /// Runs only while the switch is on, also with the panel closed.
    private func updateGuardMonitoring() {
        if isSleepDisabled {
            guard guardTimer == nil else { return }
            guardPolicy = GuardPolicy()
            hasReportedGuardFailure = false
            // Without this, macOS may slow the timer of a menu bar app that nobody is looking at.
            guardActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "ShutAwake: checking battery and temperature"
            )
            let timer = Timer(timeInterval: GuardPolicy.checkInterval, repeats: true) { [weak self] _ in
                self?.runGuardCheck()
            }
            RunLoop.main.add(timer, forMode: .common)
            guardTimer = timer
            runGuardCheck()
        } else {
            guardTimer?.invalidate()
            guardTimer = nil
            if let activity = guardActivity { ProcessInfo.processInfo.endActivity(activity) }
            guardActivity = nil
        }
    }

    private func runGuardCheck() {
        hardwareQueue.async { [weak self] in
            let metrics = SystemMetrics.from(sg_read_hardware_snapshot())
            DispatchQueue.main.async {
                guard let self = self, self.isSleepDisabled, !self.isAutoRestoring else { return }
                if let reason = self.guardPolicy.evaluate(
                    metrics, limits: self.guardLimits, now: ProcessInfo.processInfo.systemUptime
                ) {
                    self.autoRestoreSleep(because: reason)
                }
            }
        }
    }

    private func autoRestoreSleep(because reason: GuardPolicy.Reason) {
        isAutoRestoring = true
        guardQueue.async { [weak self] in
            let ruleInstalled = Self.guardRuleExists()
            if ruleInstalled { _ = Self.restoreSleepWithoutPassword() }
            let actual = Self.querySleepDisabled()

            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isAutoRestoring = false
                self.isGuardRuleInstalled = ruleInstalled
                self.applySleepReading(actual)

                if actual == false {
                    self.setAutoOffRecord(AutoOffRecord(date: Date(), reason: reason))
                    Self.notify(L("notify.off_title"), reason.text)
                    self.sleepNowIfLidClosed()
                } else if !self.hasReportedGuardFailure {
                    // Checked again every few seconds, but reported once.
                    self.hasReportedGuardFailure = true
                    Self.notify(L("notify.manual_title"),
                                L(ruleInstalled ? "notify.failed_body" : "notify.no_guard_body", ["reason": reason.text]))
                }
                self.onStateChange?()
            }
        }
    }

    /// Shutting the lid is what normally starts sleep. If it was shut before the switch went off,
    /// that moment has passed, so ask for sleep here.
    private func sleepNowIfLidClosed() {
        guardQueue.asyncAfter(deadline: .now() + 3.0) {
            guard Self.querySleepDisabled() == false, sg_lid_closed_should_sleep() else { return }
            _ = Self.runSimpleCommand("/usr/bin/pmset", args: ["sleepnow"])
        }
    }

    private func setAutoOffRecord(_ record: AutoOffRecord?) {
        autoOffRecord = record
        AutoOffRecord.save(record)
    }

    func dismissAutoOffRecord() {
        setAutoOffRecord(nil)
    }

    private static func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        // If notifications are not allowed this does nothing; the panel still shows the note.
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        )
    }

    // MARK: Passwordless Rule

    /// The only command that may run without a password: going back to normal sleep.
    static let restoreArguments = ["/usr/bin/pmset", "-a", "disablesleep", "0"]
    static let guardRulePath = "/private/etc/sudoers.d/shutawake"

    static func guardRuleInstallCommand(uid: uid_t) -> String {
        let rule = "#\(uid) ALL=(root) NOPASSWD: " + restoreArguments.joined(separator: " ")
        // sudo ignores names containing a dot, so the file has no effect until it is checked and renamed.
        return "f=$(/usr/bin/mktemp /private/etc/sudoers.d/.shutawake.XXXXXX) || exit 1; "
            + "if /usr/bin/printf '%s\\n' '\(rule)' > \"$f\" "
            + "&& /usr/sbin/visudo -cf \"$f\" >/dev/null "
            + "&& /usr/sbin/chown root:wheel \"$f\" && /bin/chmod 0440 \"$f\" "
            + "&& /bin/mv -f \"$f\" \(guardRulePath); then exit 0; fi; "
            + "/bin/rm -f \"$f\"; exit 1"
    }

    private static func guardRuleExists() -> Bool {
        var info = stat()
        return lstat(guardRulePath, &info) == 0
    }

    private static func restoreSleepWithoutPassword() -> Bool {
        runSimpleCommand("/usr/bin/sudo", args: ["-n"] + restoreArguments) != nil
    }

    func setGuardRuleInstalled(_ install: Bool, usePassword: Bool = false) {
        guard !isBusy else { return }
        isBusy = true
        let panelWasOpen = isPanelOpen
        showAuthBanner(usePassword: usePassword)
        let cmd = install ? Self.guardRuleInstallCommand(uid: getuid()) : "/bin/rm -f \(Self.guardRulePath)"

        workQueue.async { [weak self] in
            guard let self = self else { return }
            let result = Self.runPrivilegedShellCommand(cmd, usePassword: usePassword)
            let exists = Self.guardRuleExists()

            DispatchQueue.main.async { [self] in
                self.isBusy = false
                self.isGuardRuleInstalled = exists
                if result.success && exists == install {
                    self.showBanner(install ? L("banner.guard_on") : L("banner.guard_off"), .success)
                    if install {
                        self.hasReportedGuardFailure = false
                        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
                    }
                } else if result.cancelled {
                    self.handleCancelled(result, panelWasOpen: panelWasOpen) { [weak self] in
                        self?.setGuardRuleInstalled(install, usePassword: true)
                    }
                } else {
                    self.showBanner(result.error ?? L("banner.guard_failed"), .error)
                }
            }
        }
    }

    // MARK: Apply Lock Screen & Display Sleep Timers

    func applyTimerChanges(usePassword: Bool = false) {
        guard !isBusy, hasPendingTimerChanges else { return }

        let targetSS = draftScreenSaverMinutes
        let targetBat = draftBatteryDisplayMinutes
        let targetAC = draftACDisplayMinutes

        let ssChanged = targetSS != screenSaverMinutes
        let batChanged = targetBat != batteryDisplayMinutes
        let acChanged = targetAC != acDisplayMinutes
        let needsRoot = batChanged || acChanged

        isBusy = true
        let panelWasOpen = isPanelOpen
        if needsRoot { showAuthBanner(usePassword: usePassword) }

        workQueue.async { [weak self] in
            guard let self = self else { return }

            var auth = PrivilegedResult.succeeded
            if needsRoot {
                var cmds: [String] = []
                if batChanged { cmds.append("/usr/bin/pmset -b displaysleep \(max(0, targetBat))") }
                if acChanged { cmds.append("/usr/bin/pmset -c displaysleep \(max(0, targetAC))") }
                auth = Self.runPrivilegedShellCommand(cmds.joined(separator: " && "), usePassword: usePassword)
            }

            var ssSaved = true
            if ssChanged, auth.success, let minutes = targetSS {
                ssSaved = Self.writeScreenSaverMinutes(max(0, minutes))
            }

            let display = Self.queryDisplaySleepMinutes()
            let actualSS = Self.queryScreenSaver()

            DispatchQueue.main.async { [self] in
                self.isBusy = false
                self.applyDisplayReading(display)
                self.screenSaver = actualSS

                if auth.cancelled {
                    self.handleCancelled(auth, panelWasOpen: panelWasOpen) { [weak self] in
                        self?.applyTimerChanges(usePassword: true)
                    }
                } else if !auth.success {
                    self.showBanner(auth.error ?? L("banner.display_failed"), .error)
                } else if !ssSaved || (ssChanged && actualSS.minutes != targetSS) {
                    self.showBanner(L("banner.saver_failed"), .error)
                } else if needsRoot && display == nil {
                    self.showBanner(L("banner.display_unknown"), .error)
                } else {
                    self.revertTimerDrafts()
                    self.showBanner(L("banner.display_done"), .success)
                }
                self.onStateChange?()
            }
        }
    }

    // MARK: System Queries

    /// nil when the state could not be read.
    private static func querySleepDisabled() -> Bool? {
        guard let output = runSimpleCommand("/usr/bin/pmset", args: ["-g"]) else { return nil }
        return parseSleepDisabled(output)
    }

    static func parseSleepDisabled(_ output: String) -> Bool? {
        for rawLine in output.components(separatedBy: .newlines) {
            let parts = rawLine.split(whereSeparator: { $0.isWhitespace })
            if parts.count >= 2, parts[0] == "SleepDisabled" {
                switch parts[1] {
                case "1": return true
                case "0": return false
                default: return nil
                }
            }
        }
        // A Mac where this was never changed has no such line at all, which means normal sleep.
        return output.contains("Currently in use:") ? false : nil
    }

    struct DisplaySleep: Equatable {
        var battery: Int?
        var ac: Int?
    }

    /// nil when neither value could be read.
    private static func queryDisplaySleepMinutes() -> DisplaySleep? {
        guard let output = runSimpleCommand("/usr/bin/pmset", args: ["-g", "custom"]) else { return nil }
        return parseDisplaySleep(output)
    }

    static func parseDisplaySleep(_ output: String) -> DisplaySleep? {
        var section = ""
        var result = DisplaySleep()
        for rawLine in output.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Battery Power:") {
                section = "battery"
            } else if trimmed.hasPrefix("AC Power:") {
                section = "ac"
            } else if trimmed.hasPrefix("displaysleep") {
                let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 2, let mins = Int(parts[1]) {
                    if section == "battery" { result.battery = mins }
                    else if section == "ac" { result.ac = mins }
                }
            }
        }
        return result == DisplaySleep() ? nil : result
    }

    private static func queryScreenSaver() -> ScreenSaverReading {
        CFPreferencesAppSynchronize("com.apple.screensaver" as CFString)
        if let val = CFPreferencesCopyValue(
            "idleTime" as CFString,
            "com.apple.screensaver" as CFString,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        ) as? NSNumber {
            return .minutes(screenSaverMinutes(fromSeconds: val.doubleValue))
        }

        // No value above: ask `defaults`, which can tell "never set" apart from a real failure.
        let task = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        task.arguments = ["-currentHost", "read", "com.apple.screensaver", "idleTime"]
        task.standardOutput = outPipe
        task.standardError = errPipe
        do {
            try task.run()
        } catch {
            return .failed
        }
        let output = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let errors = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        task.waitUntilExit()
        return parseScreenSaver(status: task.terminationStatus, output: output, errors: errors)
    }

    static func parseScreenSaver(status: Int32, output: String, errors: String) -> ScreenSaverReading {
        if status == 0, let seconds = Double(output.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return .minutes(screenSaverMinutes(fromSeconds: seconds))
        }
        return errors.contains("does not exist") ? .unset : .failed
    }

    private static func screenSaverMinutes(fromSeconds seconds: Double) -> Int {
        seconds <= 0 ? 0 : max(1, Int((seconds / 60.0).rounded()))
    }

    private static func writeScreenSaverMinutes(_ minutes: Int) -> Bool {
        let seconds = max(0, minutes * 60)
        CFPreferencesSetValue(
            "idleTime" as CFString,
            NSNumber(value: seconds),
            "com.apple.screensaver" as CFString,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        )
        let synced = CFPreferencesSynchronize(
            "com.apple.screensaver" as CFString,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        )

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        task.arguments = ["-currentHost", "write", "com.apple.screensaver", "idleTime", "-int", "\(seconds)"]
        task.standardOutput = Pipe()
        task.standardError = Pipe()
        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            return synced
        }

        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("com.apple.screensaver.didchange"),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        return synced || task.terminationStatus == 0
    }

    /// nil when the command could not run or exited with an error.
    private static func runSimpleCommand(_ path: String, args: [String]) -> String? {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = args
        task.standardOutput = pipe
        task.standardError = Pipe()
        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0 else { return nil }
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    static func checkTouchIDForSudoEnabled() -> Bool {
        for path in ["/etc/pam.d/sudo_local", "/etc/pam.d/sudo"] {
            guard let content = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            for rawLine in content.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("#") { continue }
                if line.contains("pam_tid.so") { return true }
            }
        }
        return false
    }

    // MARK: Privileged Execution (Touch ID via sudo_local, AppleScript password fallback)

    private struct PrivilegedResult {
        let success: Bool
        let cancelled: Bool
        let error: String?
        /// The fingerprint was declined, but the password dialog has not been shown yet.
        var canUsePassword = false

        static let succeeded = PrivilegedResult(success: true, cancelled: false, error: nil)
    }

    /// False with the lid closed, after too many wrong fingers, or without enrolled fingers.
    private static func isFingerprintAvailable() -> Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    private static func runPrivilegedShellCommand(_ shellCommand: String, usePassword: Bool) -> PrivilegedResult {
        if !usePassword, checkTouchIDForSudoEnabled(), isFingerprintAvailable() {
            switch runSudoWithTouchID(shellCommand: shellCommand) {
            case .success:
                return .succeeded
            case .declined:
                return PrivilegedResult(success: false, cancelled: true, error: nil, canUsePassword: true)
            case .failed(let msg):
                let r = runAdminViaAppleScript(shellCommand: shellCommand)
                return PrivilegedResult(success: r.success, cancelled: r.cancelled, error: r.error ?? msg)
            }
        }
        return runAdminViaAppleScript(shellCommand: shellCommand)
    }

    private enum TouchIDRunResult {
        case success
        /// Cancelled, not recognised, or no answer in time: sudo moved on to asking for a password.
        case declined
        case failed(String)
    }

    private static func runSudoWithTouchID(shellCommand: String) -> TouchIDRunResult {
        let task = Process()
        let stdinPipe = Pipe()
        let outputPipe = Pipe()

        task.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        task.arguments = [
            "-q", "/dev/null",
            "/usr/bin/sudo", "-p", "__SG_PASS_PROMPT__",
            "/bin/sh", "-c", shellCommand
        ]
        task.standardInput = stdinPipe
        task.standardOutput = outputPipe
        task.standardError = outputPipe

        let lock = NSLock()
        var accumulated = ""
        var triggeredFallback = false

        outputPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            lock.lock()
            accumulated += chunk
            let needsFallback = accumulated.contains("__SG_PASS_PROMPT__")
                || accumulated.contains("Password:")
                || accumulated.contains("Sorry, try again")
            if needsFallback && !triggeredFallback {
                triggeredFallback = true
                lock.unlock()
                try? stdinPipe.fileHandleForWriting.close()
                if task.isRunning { task.terminate() }
            } else {
                lock.unlock()
            }
        }

        do {
            try task.run()
        } catch {
            outputPipe.fileHandleForReading.readabilityHandler = nil
            return .failed(error.localizedDescription)
        }

        let timeout = DispatchWorkItem {
            lock.lock()
            if !triggeredFallback && task.isRunning {
                triggeredFallback = true
                lock.unlock()
                try? stdinPipe.fileHandleForWriting.close()
                task.terminate()
            } else {
                lock.unlock()
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 45.0, execute: timeout)

        task.waitUntilExit()
        timeout.cancel()
        outputPipe.fileHandleForReading.readabilityHandler = nil
        try? stdinPipe.fileHandleForWriting.close()

        lock.lock()
        let didFallback = triggeredFallback
        let log = accumulated
        lock.unlock()

        if didFallback { return .declined }
        if task.terminationStatus == 0 { return .success }
        return .failed(log.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func runAdminViaAppleScript(shellCommand: String) -> PrivilegedResult {
        let escaped = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")

        let task = Process()
        let errPipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", "do shell script \"\(escaped)\" with administrator privileges"]
        task.standardOutput = Pipe()
        task.standardError = errPipe

        do {
            try task.run()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            if task.terminationStatus == 0 {
                return .succeeded
            }
            let errText = String(data: errData, encoding: .utf8) ?? ""
            if errText.contains("-128") || errText.localizedCaseInsensitiveContains("cancel") || errText.contains("取消") {
                return PrivilegedResult(success: false, cancelled: true, error: nil)
            }
            return PrivilegedResult(success: false, cancelled: false, error: errText.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            return PrivilegedResult(success: false, cancelled: false, error: error.localizedDescription)
        }
    }
}

// MARK: - Design Tokens

enum Palette {
    static let amber = Color(red: 1.00, green: 0.60, blue: 0.12)
    static let awakeGradient = LinearGradient(
        colors: [Color(red: 1.00, green: 0.74, blue: 0.28), Color(red: 0.98, green: 0.48, blue: 0.10)],
        startPoint: .top, endPoint: .bottom
    )
    static let sleepGradient = LinearGradient(
        colors: [Color(red: 0.42, green: 0.46, blue: 0.70), Color(red: 0.24, green: 0.27, blue: 0.46)],
        startPoint: .top, endPoint: .bottom
    )
}

/// The app icon's laptop as a one-color glyph: light in the gap while the switch is on, none while off.
enum LidGlyph {
    static func image(side: CGFloat, color: NSColor, lit: Bool) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            // Drawn on an 18-point grid: hinge on the left, lid raised by 38 degrees.
            let unit = side / 18
            let length: CGFloat = 13
            let angle = CGFloat.pi * 38 / 180
            let hinge = NSPoint(x: 2.5 * unit, y: 5 * unit)
            let baseEnd = NSPoint(x: hinge.x + length * unit, y: hinge.y)
            let lidEnd = NSPoint(x: hinge.x + length * cos(angle) * unit, y: hinge.y + length * sin(angle) * unit)

            if lit {
                let light = NSBezierPath()
                light.move(to: hinge)
                light.line(to: lidEnd)
                light.line(to: baseEnd)
                light.close()
                color.withAlphaComponent(0.5).setFill()
                light.fill()
            }

            let laptop = NSBezierPath()
            laptop.move(to: lidEnd)
            laptop.line(to: hinge)
            laptop.line(to: baseEnd)
            laptop.lineWidth = 2.1 * unit
            laptop.lineCapStyle = .round
            laptop.lineJoinStyle = .round
            color.setStroke()
            laptop.stroke()
            return true
        }
    }
}

// MARK: - Reusable Components

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 4)
    }
}

struct GroupCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(spacing: 0) { content }
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.045))
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
            )
    }
}

struct SettingRow<Trailing: View>: View {
    let icon: String
    let title: String
    let caption: String?
    let trailing: Trailing

    init(icon: String, title: String, caption: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.icon = icon
        self.title = title
        self.caption = caption
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if let caption = caption {
                    Text(caption)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            Spacer(minLength: 4)
            trailing
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 38)
    }
}

/// The knob follows the pointer smoothly; only the reported value moves in steps.
struct LimitSlider: View {
    let title: String
    let value: String
    let now: String?
    let range: ClosedRange<Int>
    let onChange: (Int) -> Void
    // Kept apart from the stepped value, which would otherwise pull the knob from step to step.
    @State private var position: Double

    init(title: String, value: String, now: String?, current: Int,
         range: ClosedRange<Int>, onChange: @escaping (Int) -> Void) {
        self.title = title
        self.value = value
        self.now = now
        self.range = range
        self.onChange = onChange
        _position = State(initialValue: Double(current))
    }

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                Spacer(minLength: 4)
                if let now = now {
                    Text(now)
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            Slider(
                value: Binding(
                    get: { position },
                    set: {
                        position = $0
                        onChange(GuardLimits.snap($0, to: range))
                    }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound)
            )
            .controlSize(.small)
            .tint(Palette.amber)
        }
    }
}

struct RowDivider: View {
    var body: some View {
        Divider().padding(.leading, 38)
    }
}

// MARK: - Panel View

struct PanelView: View {
    @ObservedObject var m: SleepManager

    var body: some View {
        VStack(spacing: 12) {
            heroCard

            if let banner = m.banner {
                bannerView(banner)
            }

            VStack(spacing: 6) {
                SectionLabel(text: L("section.status"))
                hardwareGrid
            }

            VStack(spacing: 6) {
                SectionLabel(text: L("section.display"))
                displayGroup
                if m.timersReadFailed {
                    Text(L("display.tip_off_failed"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.amber)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let tip = orderTip {
                    Text(tip)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(spacing: 6) {
                SectionLabel(text: L("section.general"))
                generalGroup
                if m.showTouchIDGuide && m.canSetUpTouchID {
                    touchIDGuide
                }
            }

            footer
        }
        .padding(14)
        .frame(width: 330)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Hero

    private var heroCard: some View {
        let on = m.isSleepDisabled
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(on ? Palette.awakeGradient : Palette.sleepGradient)
                        .frame(width: 40, height: 40)
                    Image(nsImage: LidGlyph.image(side: 28, color: .white, lit: on))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(L("hero.title"))
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Text(m.sleepReadFailed
                         ? L("hero.unknown")
                         : (on ? L("hero.on") : L("hero.off")))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                // Takes all the room up to the switch: the longer languages need it.
                .frame(maxWidth: .infinity, alignment: .leading)

                if m.isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 38)
                } else {
                    Toggle("", isOn: Binding(
                        get: { m.isSleepDisabled },
                        set: { m.setSleepDisabled($0) }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(Palette.amber)
                }
            }
            .padding(12)

            if on {
                Divider().opacity(0.6)
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.amber)
                    Text(m.isGuardRuleInstalled
                         ? L("hero.warn")
                         : L("hero.warn_no_guard"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            } else if let record = m.autoOffRecord {
                Divider().opacity(0.6)
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Text(record.text)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button {
                        m.dismissAutoOffRecord()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help(L("common.dismiss"))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(on ? Palette.amber.opacity(0.09) : Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(on ? Palette.amber.opacity(0.30) : Color.primary.opacity(0.07), lineWidth: on ? 1 : 0.5)
        )
    }

    // MARK: Banner

    private func bannerView(_ b: Banner) -> some View {
        HStack(spacing: 7) {
            switch b.kind {
            case .info:
                ProgressView().controlSize(.mini)
            case .success:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .error:
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
            case .declined:
                Image(systemName: "touchid").foregroundStyle(.secondary)
            }
            Text(b.text)
                .font(.system(size: 11.5))
                .foregroundStyle(b.kind == .error ? Color.red : Color.secondary)
                .lineLimit(3)
            Spacer(minLength: 0)
            if b.kind == .declined {
                Button(L("auth.use_password")) { m.retryWithPassword() }
                    .controlSize(.small)
                    .disabled(m.isBusy)
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }

    // MARK: Hardware Metrics (2x2 Grid)

    private var hardwareGrid: some View {
        let info = m.metrics

        let tempValue: String = info.cpuTempCelsius.map { String(format: "%.0f °C", $0) } ?? "--"
        let tempSub: String = {
            guard let t = info.cpuTempCelsius else { return L("metric.loading") }
            if t >= 90 { return L("temp.hot") }
            if t >= 75 { return L("temp.warm") }
            return L("temp.normal")
        }()
        let tempTint: Color = {
            guard let t = info.cpuTempCelsius else { return .primary }
            if t >= 90 { return .red }
            if t >= 75 { return Palette.amber }
            return .primary
        }()

        let fanValue: String = {
            if info.fanCount <= 0 { return L("fan.none") }
            if info.fanStopped { return L("fan.stopped") }
            return "\(Self.formatRPM(info.fanRPM)) RPM"
        }()
        let fanSub: String = {
            if info.fanCount <= 0 { return L("fan.passive") }
            if info.fanStopped { return "0 RPM · 0%" }
            return L("fan.load", ["percent": info.fanPercent])
        }()

        let powerValue: String = info.systemWatts.map { String(format: "%.1f W", $0) } ?? "--"
        let powerSub: String = info.systemWatts == nil ? L("metric.loading") : (info.isOnACPower ? L("power.ac") : L("power.battery"))

        let memValue: String = info.memoryPercent.map { "\($0)%" } ?? "--"
        let memSub: String = {
            guard let used = info.memoryUsedGB, let total = info.memoryTotalGB else { return L("metric.loading") }
            return String(format: "%.1f / %.0f GB", used, total)
        }()
        let memTint: Color = {
            guard let pct = info.memoryPercent else { return .primary }
            if pct >= 92 { return .red }
            if pct >= 85 { return Palette.amber }
            return .primary
        }()

        return GroupCard {
            HStack(spacing: 0) {
                metricCell(icon: "thermometer.medium", label: L("metric.cpu"), value: tempValue, sub: tempSub, valueColor: tempTint)
                Divider()
                metricCell(icon: "fan", label: L("metric.fan"), value: fanValue, sub: fanSub, valueColor: .primary)
            }
            .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack(spacing: 0) {
                metricCell(icon: "bolt", label: L("metric.power"), value: powerValue, sub: powerSub, valueColor: .primary)
                Divider()
                Button {
                    m.toggleTopMemory()
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Image(systemName: "memorychip")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 13)
                            Text(L("metric.memory"))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Spacer(minLength: 4)
                            Image(systemName: m.showTopMemory ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        Text(memValue)
                            .font(.system(size: 16, weight: .semibold).monospacedDigit())
                            .foregroundStyle(memTint)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Text(memSub)
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                    .background(m.showTopMemory ? Color.primary.opacity(0.05) : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("memory.help"))
            }
            .fixedSize(horizontal: false, vertical: true)

            if m.showTopMemory {
                Divider()
                topMemorySection
            }
        }
    }

    private var topMemorySection: some View {
        VStack(spacing: 0) {
            if m.topMemoryApps.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(L("memory.scanning"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 10)
            } else {
                ForEach(Array(m.topMemoryApps.enumerated()), id: \.element.id) { idx, app in
                    if idx > 0 {
                        Divider().padding(.leading, 36)
                    }
                    topMemoryRow(app)
                }
            }

            Divider().opacity(0.6)

            HStack {
                Text(L("memory.footer"))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer()
                Button {
                    m.openActivityMonitor()
                } label: {
                    HStack(spacing: 3) {
                        Text(L("memory.monitor"))
                        Image(systemName: "arrow.up.forward")
                            .font(.system(size: 8.5, weight: .semibold))
                    }
                }
                .buttonStyle(.borderless)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
        }
    }

    private func topMemoryRow(_ app: TopMemoryApp) -> some View {
        let isArmed = (m.armedQuitAppID == app.id)
        return HStack(spacing: 8) {
            if let icon = m.appIcon(for: app) {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 18, height: 18)
            } else {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
            }

            VStack(alignment: .leading, spacing: 0.5) {
                Text(app.displayName)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if app.procCount > 1 {
                    Text(L("memory.procs", ["count": app.procCount]))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 6)

            Text(app.formattedMemory)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)

            if app.canQuit {
                if isArmed {
                    Button {
                        m.confirmQuit(app)
                    } label: {
                        Text(L("memory.quit"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule().fill(Color.red)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(L("memory.quit_confirm_help", ["app": app.displayName]))
                } else {
                    Button {
                        m.armQuit(app)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help(L("memory.quit_help", ["app": app.displayName]))
                }
            }
        }
        .padding(.horizontal, 11)
        .frame(minHeight: 34)
    }

    private func metricCell(icon: String, label: String, value: String, sub: String, valueColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 13)
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Text(value)
                .font(.system(size: 16, weight: .semibold).monospacedDigit())
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Text(sub)
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
    }

    private static let rpmFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()

    private static func formatRPM(_ rpm: Int) -> String {
        return rpmFormatter.string(from: NSNumber(value: rpm)) ?? "\(rpm)"
    }

    // MARK: Display Group

    private var displayGroup: some View {
        GroupCard {
            SettingRow(icon: "lock.display", title: L("display.saver"), caption: L("display.saver_caption")) {
                timePicker(m.draftScreenSaverMinutes, emptyText: m.screenSaver == .failed ? L("display.failed") : L("display.unset")) {
                    m.draftScreenSaverMinutes = $0
                }
            }
            RowDivider()
            SettingRow(icon: "battery.75percent", title: L("display.off"), caption: L("display.off_battery")) {
                timePicker(m.draftBatteryDisplayMinutes) { m.draftBatteryDisplayMinutes = $0 }
            }
            RowDivider()
            SettingRow(icon: "powerplug", title: L("display.off"), caption: L("display.off_ac")) {
                timePicker(m.draftACDisplayMinutes) { m.draftACDisplayMinutes = $0 }
            }

            if m.hasPendingTimerChanges {
                Divider()
                HStack(spacing: 8) {
                    Text(L("display.pending"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L("display.revert")) { m.revertTimerDrafts() }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .disabled(m.isBusy)
                    Button {
                        m.applyTimerChanges()
                    } label: {
                        HStack(spacing: 4) {
                            if m.pendingDisplaySleepNeedsAuth {
                                Image(systemName: m.usesFingerprint ? "touchid" : "lock.fill")
                                    .font(.system(size: 10))
                            }
                            Text(L("display.apply"))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(m.isBusy)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
        }
    }

    /// `current` is nil when the system has no value to show; `emptyText` says why.
    private func timePicker(_ current: Int?, emptyText: String = "--", onSelect: @escaping (Int) -> Void) -> some View {
        Menu {
            ForEach(m.optionsIncluding(current ?? 0), id: \.self) { mins in
                Button {
                    onSelect(mins)
                } label: {
                    if mins == current {
                        Label(SleepManager.formatMinutes(mins), systemImage: "checkmark")
                    } else {
                        Text(SleepManager.formatMinutes(mins))
                    }
                }
            }
        } label: {
            Text(current.map(SleepManager.formatMinutes) ?? emptyText)
                .font(.system(size: 12.5))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .foregroundStyle(.secondary)
        .fixedSize()
        .disabled(m.isBusy)
    }

    private var orderTip: String? {
        guard let ss = m.draftScreenSaverMinutes else {
            return m.screenSaver == .failed
                ? L("display.tip_saver_failed")
                : L("display.tip_saver_unset")
        }
        let bat = m.draftBatteryDisplayMinutes
        let ac = m.draftACDisplayMinutes
        if ss == 0 { return L("display.tip_skip") }
        let batSkips = bat > 0 && ss >= bat
        let acSkips = ac > 0 && ss >= ac
        if batSkips && acSkips { return L("display.tip_skip") }
        if batSkips { return L("display.tip_skip_battery") }
        if acSkips { return L("display.tip_skip_ac") }
        return nil
    }

    // MARK: General Group

    private var generalGroup: some View {
        GroupCard {
            SettingRow(icon: "checkmark.shield", title: L("guard.title"),
                       caption: L("guard.caption")) {
                HStack(spacing: 4) {
                    Button {
                        m.showGuardLimits.toggle()
                    } label: {
                        Image(systemName: m.showGuardLimits ? "chevron.up" : "slider.horizontal.3")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("guard.adjust_help"))

                    Toggle("", isOn: Binding(
                        get: { m.isGuardRuleInstalled },
                        set: { m.setGuardRuleInstalled($0) }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.mini)
                    .disabled(m.isBusy)
                    .help(L("guard.switch_help"))
                }
            }
            if m.showGuardLimits {
                guardLimitsEditor
            }
            RowDivider()
            SettingRow(icon: "power", title: L("login.title"),
                       caption: m.loginNeedsApproval ? L("login.caption") : nil) {
                Toggle("", isOn: Binding(
                    get: { m.launchAtLogin },
                    set: { m.setLaunchAtLogin($0) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.mini)
            }
            RowDivider()
            SettingRow(icon: "globe", title: L("language.title")) {
                Menu {
                    ForEach(AppLanguage.allCases, id: \.self) { language in
                        Button {
                            m.setLanguage(language)
                        } label: {
                            if language == m.language {
                                Label(language.nativeName, systemImage: "checkmark")
                            } else {
                                Text(language.nativeName)
                            }
                        }
                    }
                } label: {
                    Text(m.language.nativeName)
                        .font(.system(size: 12.5))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.visible)
                .foregroundStyle(.secondary)
                .fixedSize()
            }
            // Only when there is something to do: a Mac without a sensor simply uses the password.
            if m.canSetUpTouchID {
                RowDivider()
                SettingRow(icon: "touchid", title: L("touchid.title"), caption: L("touchid.caption")) {
                    Button(m.showTouchIDGuide ? L("touchid.collapse") : L("touchid.setup")) {
                        m.showTouchIDGuide.toggle()
                        m.copiedCommand = false
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.accentColor)
                }
            }
        }
    }

    private var guardLimitsEditor: some View {
        let battery = m.metrics.batteryPercent.map { L("guard.now", ["value": "\(Int($0))%"]) }
        let celsius = m.metrics.cpuTempCelsius.map { L("guard.now", ["value": "\(Int($0.rounded())) °C"]) }
        return VStack(spacing: 8) {
            LimitSlider(title: L("guard.battery"), value: "\(m.guardLimits.batteryPercent)%", now: battery,
                        current: m.guardLimits.batteryPercent, range: GuardLimits.batteryRange) {
                var limits = m.guardLimits
                limits.batteryPercent = $0
                m.setGuardLimits(limits)
            }
            LimitSlider(title: L("guard.heat"), value: "\(m.guardLimits.celsius) °C", now: celsius,
                        current: m.guardLimits.celsius, range: GuardLimits.celsiusRange) {
                var limits = m.guardLimits
                limits.celsius = $0
                m.setGuardLimits(limits)
            }
            Text(L("guard.note"))
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 38)
        .padding(.trailing, 10)
        .padding(.top, 2)
        .padding(.bottom, 10)
    }

    private var touchIDGuide: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("touchid.guide"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(SleepManager.touchIDCommand)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.primary.opacity(0.85))
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
                .textSelection(.enabled)

            HStack(spacing: 8) {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(SleepManager.touchIDCommand, forType: .string)
                    m.copiedCommand = true
                } label: {
                    Label(m.copiedCommand ? L("touchid.copied") : L("touchid.copy"),
                          systemImage: m.copiedCommand ? "checkmark" : "doc.on.doc")
                }
                .controlSize(.small)

                Button(L("touchid.recheck")) { m.refreshStatus() }
                    .controlSize(.small)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Button {
                m.openSystemLockScreenSettings()
            } label: {
                Label(L("footer.lock_settings"), systemImage: "arrow.up.forward.app")
            }
            .buttonStyle(.borderless)

            Spacer()

            Button(L("common.quit")) { m.onQuitRequest?() }
                .buttonStyle(.borderless)
                .disabled(m.isBusy)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
    }
}

// MARK: - AppDelegate (Menu Bar Popover)

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let manager = SleepManager()
    private var launchedAtLogin = false
    private var outsideClickMonitor: Any?

    func applicationWillFinishLaunching(_ notification: Notification) {
        if let event = NSAppleEventManager.shared().currentAppleEvent,
           event.eventID == AEEventID(kAEOpenApplication),
           event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem) {
            launchedAtLogin = true
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if manager.launchAtLogin && ProcessInfo.processInfo.systemUptime < 180 {
            launchedAtLogin = true
        }

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleStatusClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        manager.onStateChange = { [weak self] in
            self?.updateStatusIcon()
        }
        manager.onErrorWhilePanelClosed = { [weak self] in
            DispatchQueue.main.async { self?.showPopover() }
        }
        manager.onQuitRequest = { [weak self] in
            DispatchQueue.main.async { self?.requestQuit() }
        }
        updateStatusIcon()

        if !launchedAtLogin {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.showPopover()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPopover()
        return true
    }

    // MARK: Status Icon

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        if manager.isSleepDisabled {
            let image = LidGlyph.image(side: 18, color: .systemOrange, lit: true)
            image.accessibilityDescription = L("status.on", ["app": Localizer.shared.appName])
            image.isTemplate = false
            button.image = image
            button.toolTip = L("status.on", ["app": Localizer.shared.appName])
        } else {
            let image = LidGlyph.image(side: 18, color: .black, lit: false)
            image.accessibilityDescription = L("status.off", ["app": Localizer.shared.appName])
            // Template: the menu bar picks black or white to suit its background.
            image.isTemplate = true
            button.image = image
            button.toolTip = L("status.off", ["app": Localizer.shared.appName])
        }
        if manager.sleepReadFailed {
            button.toolTip = L("status.unknown", ["app": Localizer.shared.appName])
        }
    }

    // MARK: Clicks

    @objc private func handleStatusClick(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem?.button else { return }
        if popover.isShown { return }

        let hosting = NSHostingController(rootView: PanelView(m: manager))
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting

        manager.panelDidOpen()

        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        startOutsideClickMonitor()
    }

    // MARK: Outside Clicks

    /// `.transient` closes the popover when this app loses active status. Activation is asynchronous
    /// and may not be granted, leaving the previous app frontmost: clicking its window then changes
    /// nothing and the popover stays. So watch clicks in other apps directly while the panel is open.
    private func startOutsideClickMonitor() {
        stopOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            self?.handleOutsideClick(at: NSEvent.mouseLocation)
        }
    }

    private func stopOutsideClickMonitor() {
        if let monitor = outsideClickMonitor { NSEvent.removeMonitor(monitor) }
        outsideClickMonitor = nil
    }

    private func handleOutsideClick(at point: NSPoint) {
        guard popover.isShown else { return }
        // Our own icon toggles the panel on mouse-up; closing here as well would reopen it.
        if let iconFrame = statusItem?.button?.window?.frame, iconFrame.contains(point) { return }
        popover.close()
    }

    func popoverDidClose(_ notification: Notification) {
        stopOutsideClickMonitor()
        manager.panelDidClose()
        // Release the SwiftUI view tree to keep idle memory minimal.
        popover.contentViewController = nil
    }

    private func showContextMenu() {
        let menu = NSMenu()
        // Otherwise AppKit re-enables items and ignores isEnabled below.
        menu.autoenablesItems = false

        let toggleTitle = manager.isSleepDisabled ? L("menu.turn_off") : L("menu.turn_on")
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(handleToggleFromMenu), keyEquivalent: "")
        toggleItem.target = self
        toggleItem.isEnabled = !manager.isBusy
        menu.addItem(toggleItem)

        let panelItem = NSMenuItem(title: L("menu.open_panel"), action: #selector(handleOpenPanel), keyEquivalent: "")
        panelItem.target = self
        menu.addItem(panelItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: L("common.quit"), action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        quitItem.isEnabled = !manager.isBusy
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func handleToggleFromMenu() {
        manager.setSleepDisabled(!manager.isSleepDisabled)
    }

    @objc private func handleOpenPanel() {
        DispatchQueue.main.async { [weak self] in
            self?.showPopover()
        }
    }

    @objc private func handleQuit() {
        DispatchQueue.main.async { [weak self] in self?.requestQuit() }
    }

    // MARK: Quit

    /// `disablesleep` is system-wide and outlives this app, so never leave it on silently.
    /// Only for quits from our own UI: logout and shutdown must not be held up by an alert.
    private func requestQuit() {
        guard !manager.isBusy else { return }
        manager.syncSleepState()
        guard manager.isSleepDisabled else {
            NSApp.terminate(nil)
            return
        }

        if popover.isShown { popover.performClose(nil) }
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("quit.title")
        alert.informativeText = L("quit.body")
        alert.addButton(withTitle: L("quit.restore"))
        alert.addButton(withTitle: L("quit.keep"))
        alert.addButton(withTitle: L("common.cancel"))

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            manager.setSleepDisabled(false) { restored in
                if restored { NSApp.terminate(nil) }
            }
        case .alertSecondButtonReturn:
            NSApp.terminate(nil)
        default:
            break
        }
    }
}

// MARK: - Entry Point

@main
struct ShutAwakeMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
