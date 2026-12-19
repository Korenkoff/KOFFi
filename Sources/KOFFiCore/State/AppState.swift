import Foundation
import SwiftUI
import AppKit
import Observation

public enum LoginOutcome: Sendable {
    case success
    case needsTwoFactor
    case failed(String)
}

@MainActor
@Observable
public final class AppState {
    public static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.27"
    }

    @ObservationIgnored private static let logTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    @ObservationIgnored private static let dumpDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    // Аккаунты и каталог
    public var accounts: [AppleAccountProfile] = []
    public var activeAccountId: UUID? {
        didSet {
            if oldValue != activeAccountId {
                saveSettings()
                if !isInitializing { rebuildDisplayedCatalog() }
            }
        }
    }
    public var catalog: [CatalogApp] = [] {
        didSet {
            if !isInitializing {
                rebuildCategories()
                rebuildDisplayedCatalog()
            }
        }
    }
    public var categories: [String] = ["Все"]
    public internal(set) var displayedCatalog: [CatalogApp] = []
    public internal(set) var ownedCatalogAppIds: Set<String> = []
    public var devices: [ConnectedDevice] = []
    public var selectedDeviceUDID: String?
    public var signedRecords: [SignedAppRecord] = []

    // Библиотеки аккаунтов и кэш проверки наличия
    public var accountLibraries: [String: [AccountLibraryItem]] = [:] {
        didSet {
            rebuildAccountLibraryIndices()
            if !isInitializing {
                rebuildOwnedCatalogAppIds()
                if storeFilter == .ownedInLibrary {
                    rebuildDisplayedCatalog()
                }
            }
        }
    }
    public var ownershipCache: [String: Bool] = [:] {
        didSet {
            if !isInitializing {
                rebuildOwnedCatalogAppIds()
                if storeFilter == .ownedInLibrary {
                    rebuildDisplayedCatalog()
                }
            }
        }
    }
    public var checkingOwnershipKeys: Set<String> = []
    public var accountLibraryError: String = ""

    // Локальная библиотека .ipa и перенос
    public var localIPAs: [LocalIPAFile] = [] {
        didSet {
            localBundleIds = Set(localIPAs.compactMap {
                let b = $0.bundleId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return b.isEmpty ? nil : b
            })
            oldDuplicateLocalIPACount = oldDuplicateLocalIPAs().count
        }
    }
    public private(set) var localBundleIds: Set<String> = []
    public private(set) var oldDuplicateLocalIPACount: Int = 0
    public var isScanningLibrary: Bool = false
    public var transferQueue: [TransferReadyApp] = []
    public var downloadsDir: URL

    // Устройство
    public var deviceStorage: DeviceStorageInfo?
    public var deviceApps: [DeviceInstalledApp] = [] {
        didSet { rebuildDeviceUpdatesIndex() }
    }
    public internal(set) var deviceUpdatesByBundleId: [String: DeviceAppUpdateInfo] = [:]
    public var isLoadingDeviceInfo: Bool = false

    // Поиск и фильтры Магазина
    public var searchResults: [AppStoreSearchResult] = []
    public var isSearchingStore: Bool = false
    public var isSyncingCatalog: Bool = false
    public var lastCatalogSync: Date? = nil
    public var storeSearchQuery: String = "" {
        didSet {
            if oldValue != storeSearchQuery && !isInitializing {
                rebuildDisplayedCatalog()
            }
        }
    }
    public var selectedStoreCategory: String = "Все" {
        didSet {
            if oldValue != selectedStoreCategory && !isInitializing {
                rebuildDisplayedCatalog()
            }
        }
    }
    public var storeFilter: StoreFilterOption = .all {
        didSet {
            if oldValue != storeFilter && !isInitializing {
                rebuildDisplayedCatalog()
            }
        }
    }
    public var storeSort: StoreSortOption = .defaultOrder {
        didSet {
            if oldValue != storeSort && !isInitializing {
                rebuildDisplayedCatalog()
            }
        }
    }

    // Инструменты
    public var ipatoolPath: String = "" {
        didSet { if oldValue != ipatoolPath { saveSettings() } }
    }
    public var zsignPath: String = "" {
        didSet { if oldValue != zsignPath { saveSettings() } }
    }
    public var pymobiledevice3Path: String = "" {
        didSet { if oldValue != pymobiledevice3Path { saveSettings() } }
    }
    public var sideloadCLIPath: String = "" {
        didSet { if oldValue != sideloadCLIPath { saveSettings() } }
    }

    // Навигация и модальные окна
    public var selectedTab: SidebarTab = .store
    public var pendingInstallFilePath: String? = nil
    public var pendingResignRequest: PendingResignRequest? = nil
    public var showLoginSheet: Bool = false
    public var prefillAccountForLogin: AppleAccountProfile? = nil
    public var showSafetyGuideSheet: Bool = false
    public var openLogsSignal: Int = 0
    public var openProToolsSignal: Int = 0
    public var showManualAddSheet: Bool = false

    // Настройки
    public var anisetteServerURL: String = "https://new.ani.sidestore.io" {
        didSet { if oldValue != anisetteServerURL { saveSettings() } }
    }
    public var installAfterDownload: Bool = true {
        didSet { if oldValue != installAfterDownload { saveSettings() } }
    }
    public var customDownloadsPath: String? = nil {
        didSet { if oldValue != customDownloadsPath { saveSettings() } }
    }

    // Статус, прогресс, очередь и логи
    public var isBusy: Bool = false {
        didSet { if oldValue != isBusy { scheduleStatusAutoDismiss() } }
    }
    public var statusText: String = "Готов к работе" {
        didSet { if oldValue != statusText { scheduleStatusAutoDismiss() } }
    }
    public var progressValue: Double? = nil
    public var progressDetail: String = ""
    public var logs: [String] = []
    public var queuedOperations: [QueuedOperationSummary] = []
    public var currentOperationTitle: String = ""
    public var batchCompletedCount: Int = 0
    public var batchTotalCount: Int = 0
    public var canCancelCurrentOperation: Bool = false

    // Индексы (не требуют наблюдения при записи целиком, перестраиваются при изменении каталога/библиотек)
    @ObservationIgnored internal var catalogSearchIndex: [String: String] = [:]
    @ObservationIgnored internal var availabilityByAppId: [String: AvailabilityMeta] = [:]
    @ObservationIgnored internal var availabilityByBundleId: [String: (appId: String, meta: AvailabilityMeta)] = [:]
    @ObservationIgnored internal var ownedAppIdsByAccount: [String: Set<String>] = [:]
    @ObservationIgnored internal var ownedBundleIdsByAccount: [String: Set<String>] = [:]
    @ObservationIgnored internal let ioQueue = DispatchQueue(label: "com.koffi.io", qos: .utility)
    @ObservationIgnored internal let supportDir: URL
    @ObservationIgnored internal let defaultDownloadsDir: URL
    @ObservationIgnored internal var isInitializing = true
    @ObservationIgnored internal let usbMonitor = USBDeviceMonitor()
    @ObservationIgnored internal nonisolated(unsafe) var fallbackPollTask: Task<Void, Never>?
    @ObservationIgnored internal nonisolated(unsafe) var statusDismissTask: Task<Void, Never>?
    @ObservationIgnored internal var currentOperationTask: Task<Void, Never>? {
        didSet { canCancelCurrentOperation = (currentOperationTask != nil) }
    }
    @ObservationIgnored internal var pendingWorkQueue: [QueuedWorkItem] = []
    @ObservationIgnored internal var isProcessingOperationQueue = false
    @ObservationIgnored internal var isLoggingInAccount = false
    @ObservationIgnored internal var isRefreshingDevices = false
    @ObservationIgnored internal var needsReloadDeviceDetails = false
    @ObservationIgnored internal var needsRescanLibrary = false
    @ObservationIgnored internal var detailsAttemptedForUDID: String?
    @ObservationIgnored internal var localIPACache: [String: LocalIPAFile] = [:]
    @ObservationIgnored internal var searchGeneration: Int = 0
    @ObservationIgnored internal var lastLogLineWasProgress = false
    @ObservationIgnored internal var lastProgressLogUptimeNs: UInt64 = 0

    internal struct QueuedWorkItem {
        let id: UUID
        let title: String
        let subtitle: String
        let run: @MainActor () async -> Void
    }

    internal let openCatalogURLs = [
        "https://raw.githubusercontent.com/krohoborapp/krohobor/main/catalog.txt",
        "https://cdn.jsdelivr.net/gh/krohoborapp/krohobor@main/catalog.txt",
        "https://fastly.jsdelivr.net/gh/krohoborapp/krohobor@main/catalog.txt"
    ]
    internal let openAppsListURLs = [
        "https://raw.githubusercontent.com/kda2495/IPA_Downloader/main/Files/AppsList.txt",
        "https://cdn.jsdelivr.net/gh/kda2495/IPA_Downloader@main/Files/AppsList.txt",
        "https://fastly.jsdelivr.net/gh/kda2495/IPA_Downloader@main/Files/AppsList.txt"
    ]
    internal let openAvailabilityURLs = [
        "https://raw.githubusercontent.com/krohoborapp/krohobor/data/availability.json",
        "https://cdn.jsdelivr.net/gh/krohoborapp/krohobor@data/availability.json",
        "https://fastly.jsdelivr.net/gh/krohoborapp/krohobor@data/availability.json"
    ]

    public var missingRequiredTools: [String] {
        var missing: [String] = []
        if ipatoolPath.isEmpty { missing.append("ipatool") }
        if zsignPath.isEmpty { missing.append("zsign") }
        if pymobiledevice3Path.isEmpty { missing.append("pymobiledevice3") }
        return missing
    }

    public var expiringSignedCount: Int {
        signedRecords.filter { !$0.isPaidDev && $0.isExpiringSoon }.count
    }

    public let toolsInstallCommand = """
    brew install zsign && brew trust --formula kosthi/tap/ipatool-rs && brew install kosthi/tap/ipatool-rs && curl -LsSf https://astral.sh/uv/install.sh | sh && ~/.local/bin/uv tool install --managed-python pymobiledevice3
    """

    public init() {
        let fm = FileManager.default
        let appSupportBase = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let supDir = appSupportBase.appendingPathComponent("KOFFi", isDirectory: true)
        try? fm.createDirectory(at: supDir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: supDir.path)
        self.supportDir = supDir

        let defDl = (fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true))
            .appendingPathComponent("KOFFi", isDirectory: true)
        try? fm.createDirectory(at: defDl, withIntermediateDirectories: true)
        self.defaultDownloadsDir = defDl
        self.downloadsDir = defDl

        loadData()
        detectTools(forceReset: false)
        rebuildCategories()
        rebuildAvailabilityIndices()
        rebuildAccountLibraryIndices()
        rebuildOwnedCatalogAppIds()
        rebuildDisplayedCatalog()
        isInitializing = false
        startDeviceMonitor()
        NotificationHelper.shared.syncExpiringSignatureNotifications(records: signedRecords)

        let shouldAutoSyncCatalog: Bool = {
            guard let last = lastCatalogSync else { return true }
            return Date().timeIntervalSince(last) >= 6 * 3600
        }()

        Task {
            await KeychainVault.shared.clearOrphanedSlotOnStartup()
            await scanLocalLibrary()
            if shouldAutoSyncCatalog {
                await syncAllCatalogs(silent: true)
            }
        }
    }

    public func shutdown() {
        usbMonitor.stop()
        fallbackPollTask?.cancel()
        statusDismissTask?.cancel()
        currentOperationTask?.cancel()
        ioQueue.sync {}
        KeychainVault.shared.clearActiveIpatoolSlotSync()
    }

    internal func syncBusyState() {
        let nextBusy = isProcessingOperationQueue || isLoggingInAccount
        if isBusy != nextBusy {
            isBusy = nextBusy
        }
    }

    internal func markAccountTokenMissing(accountId: UUID) {
        if let idx = accounts.firstIndex(where: { $0.id == accountId }), accounts[idx].hasStoredToken {
            accounts[idx].hasStoredToken = false
            saveAccounts()
        }
    }

    deinit {
        usbMonitor.stop()
        fallbackPollTask?.cancel()
        statusDismissTask?.cancel()
    }

    private func scheduleStatusAutoDismiss() {
        statusDismissTask?.cancel()
        statusDismissTask = nil
        guard !isBusy, statusText != "Готов к работе" else { return }
        let snapshot = statusText
        statusDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, !Task.isCancelled else { return }
            guard !self.isBusy, self.statusText == snapshot else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self.statusText = "Готов к работе"
            }
        }
    }

    public func log(_ raw: String) {
        let sanitized = Self.sanitizeLogLine(raw)
        lastLogLineWasProgress = false
        logs.append("[\(Self.logTimeFormatter.string(from: Date()))] \(sanitized)")
        if logs.count > 250 { logs.removeFirst(logs.count - 250) }
    }

    /// Логирует поток вывода фоновых утилит, склеивая частые тики прогресса (`\r` 50+ раз/сек),
    /// чтобы они не вытесняли важные диагностические записи и не перегружали `@MainActor`.
    internal func logStreamLine(_ raw: String, isTransientProgress: Bool) {
        if isTransientProgress {
            let nowNs = DispatchTime.now().uptimeNanoseconds
            if lastLogLineWasProgress && !logs.isEmpty && (nowNs &- lastProgressLogUptimeNs) < 120_000_000 {
                return
            }
            lastProgressLogUptimeNs = nowNs
            let sanitized = Self.sanitizeLogLine(raw)
            let formatted = "[\(Self.logTimeFormatter.string(from: Date()))] \(sanitized)"
            if lastLogLineWasProgress && !logs.isEmpty {
                logs[logs.count - 1] = formatted
            } else {
                logs.append(formatted)
                if logs.count > 250 { logs.removeFirst(logs.count - 250) }
            }
            lastLogLineWasProgress = true
        } else {
            log(raw)
        }
    }

    @ObservationIgnored private static let sanitizeRegexes: [(regex: NSRegularExpression, template: String)] = {
        let specs: [(String, NSRegularExpression.Options, String)] = [
            (#"(--password(?:\s+|=))(?:"[^"]*"|'[^']*'|\S+)"#, [], "$1***"),
            (#"((?:^|\s)-p(?:\s+|=))(?:"[^"]*"|'[^']*'|\S+)"#, [], "$1***"),
            (#"((?:--auth-code|--code|--keychain-passphrase)(?:\s+|=))(?:"[^"]*"|'[^']*'|\S+)"#, [], "$1***"),
            (#"((?:passwordToken|password_token)["']?\s*[:=]\s*["']?)([^"'\s,}]+)"#, [], "$1***"),
            (#"("password"\s*:\s*)"(?:\\.|[^"\\])*""#, [], #"$1"***""#),
            (#"((?:X-Apple-GS-Token|X-Apple-I-MD|Set-Cookie|raw_cookie)["']?\s*[:=]\s*["']?)([^"'\r\n,}]+)"#, [.caseInsensitive], "$1***"),
            (#"(Authorization\s*:\s*Bearer\s+)(\S+)"#, [.caseInsensitive], "$1***")
        ]
        return specs.compactMap { pattern, opts, tpl in
            guard let rx = try? NSRegularExpression(pattern: pattern, options: opts) else { return nil }
            return (rx, tpl)
        }
    }()

    public static func sanitizeLogLine(_ raw: String) -> String {
        let low = raw.lowercased()
        // Быстрая проверка: если нет типичных маркеров секретов, пропускаем regex целиком
        guard low.contains("password") || raw.contains("-p ") || raw.contains("-p=")
            || low.contains("auth-code") || low.contains("--code") || low.contains("passphrase")
            || low.contains("authorization") || low.contains("x-apple-")
            || low.contains("set-cookie") || low.contains("raw_cookie") else {
            return raw
        }
        var out = raw
        for (rx, tpl) in sanitizeRegexes {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = rx.stringByReplacingMatches(in: out, range: range, withTemplate: tpl)
        }
        return out
    }

    private func isStaleForeignBundledHelper(_ path: String) -> Bool {
        guard !path.isEmpty, path.contains(".app/Contents/Helpers/") else { return false }
        let currentHelpersPrefix = ShellEngine.shared.bundledHelpersPath + "/"
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        return !standardized.hasPrefix(currentHelpersPrefix)
    }

    public func detectTools(forceReset: Bool = false) {
        let fm = FileManager.default
        if forceReset || ipatoolPath.isEmpty || isStaleForeignBundledHelper(ipatoolPath) || !fm.isExecutableFile(atPath: ipatoolPath) {
            ipatoolPath = ShellEngine.shared.findBinary("ipatool")
        }
        if forceReset || zsignPath.isEmpty || isStaleForeignBundledHelper(zsignPath) || !fm.isExecutableFile(atPath: zsignPath) {
            zsignPath = ShellEngine.shared.findBinary("zsign")
        }
        if forceReset || pymobiledevice3Path.isEmpty || isStaleForeignBundledHelper(pymobiledevice3Path) || !fm.isExecutableFile(atPath: pymobiledevice3Path) {
            pymobiledevice3Path = ShellEngine.shared.findBinary("pymobiledevice3")
        }
        if forceReset || sideloadCLIPath.isEmpty || isStaleForeignBundledHelper(sideloadCLIPath) || !fm.isExecutableFile(atPath: sideloadCLIPath) {
            let emload = ShellEngine.shared.findBinary("emload")
            let splice = ShellEngine.shared.findBinary("splice")
            sideloadCLIPath = !emload.isEmpty ? emload : splice
        }
    }

    public func setDownloadsDirectory(_ url: URL) {
        let std = url.standardizedFileURL
        try? FileManager.default.createDirectory(at: std, withIntermediateDirectories: true)
        downloadsDir = std
        customDownloadsPath = (std.path == defaultDownloadsDir.standardizedFileURL.path) ? nil : std.path
        localIPACache.removeAll()
        statusText = "Папка загрузок: \(std.lastPathComponent)"
        Task { await scanLocalLibrary() }
    }

    public func resetDownloadsDirectory() {
        setDownloadsDirectory(defaultDownloadsDir)
    }

    public func openLogin(prefill: AppleAccountProfile? = nil) {
        prefillAccountForLogin = prefill
        showLoginSheet = true
    }

    public func openIPAFromMenu() {
        if let path = pickFile(extensions: ["ipa"]) {
            openIncomingIPA(path: path)
        }
    }

    public func openIncomingIPA(path: String) {
        guard URL(fileURLWithPath: path).pathExtension.lowercased() == "ipa" else { return }
        pendingInstallFilePath = path
        selectedTab = .installFile
    }

    public func openIncomingIPA(url: URL) {
        openIncomingIPA(path: url.path)
    }

    public func requestResign(record: SignedAppRecord) {
        guard !record.ipaPath.isEmpty, FileManager.default.fileExists(atPath: record.ipaPath) else {
            statusText = "Файл .ipa для «\(record.appName)» не найден на диске — выберите его вручную"
            selectedTab = .installFile
            return
        }
        pendingResignRequest = PendingResignRequest(
            ipaPath: record.ipaPath,
            accountEmail: record.accountEmail,
            isPaidDev: record.isPaidDev
        )
        selectedTab = .installFile
        statusText = "Готово к переподписи «\(record.appName)» — введите пароль Apple Account"
    }

    public func exportDumpFromMenu() {
        if let url = saveDumpFile(defaultName: "KOFFi-dump-\(Self.dumpDateFormatter.string(from: Date())).json") {
            exportSafeDump(to: url)
        }
    }

    public func importDumpFromMenu() {
        if let path = pickFile(extensions: ["json"]) {
            importSafeDump(from: URL(fileURLWithPath: path), replaceExisting: false)
        }
    }

    public func openLogsFromMenu() {
        selectedTab = .settings
        openLogsSignal += 1
    }

    public func openProToolsInSettings() {
        selectedTab = .settings
        openProToolsSignal += 1
    }

    // MARK: - Хранилище

    internal func loadData() {
        let decoder = JSONDecoder()
        var savedActiveId: UUID? = nil

        if let data = try? Data(contentsOf: supportDir.appendingPathComponent("settings.json")),
           let saved = try? decoder.decode(AppSettingsStore.self, from: data) {
            anisetteServerURL = saved.anisetteServerURL
            installAfterDownload = saved.installAfterDownload
            lastCatalogSync = saved.lastCatalogSync
            savedActiveId = saved.activeAccountId
            if let p = saved.customIpatoolPath, !p.isEmpty { ipatoolPath = p }
            if let p = saved.customZsignPath, !p.isEmpty { zsignPath = p }
            if let p = saved.customPymobiledevice3Path, !p.isEmpty { pymobiledevice3Path = p }
            if let p = saved.customSideloadCLIPath, !p.isEmpty { sideloadCLIPath = p }
            if let customDir = saved.customDownloadsDir, !customDir.isEmpty {
                let url = URL(fileURLWithPath: customDir, isDirectory: true)
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    customDownloadsPath = customDir
                    downloadsDir = url
                }
            }
        }

        if let data = try? Data(contentsOf: supportDir.appendingPathComponent("accounts.json")),
           let saved = try? decoder.decode([AppleAccountProfile].self, from: data) {
            accounts = saved
            if let savedActiveId, saved.contains(where: { $0.id == savedActiveId }) {
                activeAccountId = savedActiveId
            } else {
                activeAccountId = saved.first(where: { $0.hasStoredToken })?.id ?? saved.first?.id
            }
        }

        let cachedAvailURL = supportDir.appendingPathComponent("availability_cache.json")
        if let cachedAvail = try? Data(contentsOf: cachedAvailURL), !cachedAvail.isEmpty {
            let parsed = CatalogParser.parseAvailabilityJSON(cachedAvail)
            if !parsed.isEmpty {
                availabilityByAppId = parsed
            }
        }
        if availabilityByAppId.isEmpty, let bundledAvail = loadBundledFile("availability.json") {
            availabilityByAppId = CatalogParser.parseAvailabilityJSON(bundledAvail)
        }

        let defaultIds = Set(Self.defaultRuCatalog.map(\.id))
        if let data = try? Data(contentsOf: supportDir.appendingPathComponent("catalog.json")),
           var saved = try? decoder.decode([CatalogApp].self, from: data),
           !saved.isEmpty,
           !Set(saved.map(\.id)).isSubset(of: defaultIds) {
            if (!saved.contains(where: \.hasAvailableEdition) || !saved.contains(where: { $0.editions.contains(where: { $0.fileSizeBytes > 0 }) })),
               !availabilityByAppId.isEmpty {
                CatalogParser.applyAvailabilityMeta(availabilityByAppId, to: &saved)
            }
            catalog = saved
        } else {
            let bundled = loadBundledCatalog()
            catalog = bundled.isEmpty ? Self.defaultRuCatalog : bundled
            saveCatalog()
        }

        if let data = try? Data(contentsOf: supportDir.appendingPathComponent("signed.json")),
           let saved = try? decoder.decode([SignedAppRecord].self, from: data) {
            signedRecords = saved
        }

        if let data = try? Data(contentsOf: supportDir.appendingPathComponent("account_libraries.json")),
           let saved = try? decoder.decode([String: [AccountLibraryItem]].self, from: data) {
            accountLibraries = saved
        }

        if let data = try? Data(contentsOf: supportDir.appendingPathComponent("ownership_cache.json")),
           let saved = try? decoder.decode([String: Bool].self, from: data) {
            ownershipCache = saved
        }

        if let data = try? Data(contentsOf: supportDir.appendingPathComponent("local_ipa_cache.json")),
           let saved = try? decoder.decode([String: LocalIPAFile].self, from: data) {
            localIPACache = saved
        }
    }

    internal func writeJSONAsync<T: Encodable & Sendable>(_ value: T, filename: String) {
        let target = supportDir.appendingPathComponent(filename)
        ioQueue.async {
            guard let data = try? JSONEncoder().encode(value) else { return }
            try? KeychainVault.writeSecureAtomic(data, to: target)
        }
    }

    internal func writeRawDataAsync(_ data: Data, filename: String) {
        let target = supportDir.appendingPathComponent(filename)
        ioQueue.async {
            try? KeychainVault.writeSecureAtomic(data, to: target)
        }
    }

    public func saveSettings() {
        guard !isInitializing else { return }
        let store = AppSettingsStore(
            anisetteServerURL: anisetteServerURL,
            installAfterDownload: installAfterDownload,
            lastCatalogSync: lastCatalogSync,
            activeAccountId: activeAccountId,
            customIpatoolPath: ipatoolPath.isEmpty ? nil : ipatoolPath,
            customZsignPath: zsignPath.isEmpty ? nil : zsignPath,
            customPymobiledevice3Path: pymobiledevice3Path.isEmpty ? nil : pymobiledevice3Path,
            customSideloadCLIPath: sideloadCLIPath.isEmpty ? nil : sideloadCLIPath,
            customDownloadsDir: customDownloadsPath
        )
        writeJSONAsync(store, filename: "settings.json")
    }

    public func saveAccounts() { writeJSONAsync(accounts, filename: "accounts.json") }
    public func saveCatalog() { writeJSONAsync(catalog, filename: "catalog.json") }
    public func saveSignedRecords() {
        writeJSONAsync(signedRecords, filename: "signed.json")
        NotificationHelper.shared.syncExpiringSignatureNotifications(records: signedRecords)
    }
    public func saveAccountLibraries() { writeJSONAsync(accountLibraries, filename: "account_libraries.json") }
    public func saveOwnershipCache() { writeJSONAsync(ownershipCache, filename: "ownership_cache.json") }
    internal func saveLocalIPACache() { writeJSONAsync(localIPACache, filename: "local_ipa_cache.json") }

    public func removeSignedRecord(_ record: SignedAppRecord) {
        signedRecords.removeAll { $0.id == record.id }
        saveSignedRecords()
    }

    public static let defaultRuCatalog: [CatalogApp] = [
        CatalogApp(id: "sberbank", name: "СберБанк Онлайн", category: "Банки", editions: [AppEdition(id: "ed_492224193", title: "Оригинал", appId: "492224193", bundleId: "ru.sberbank.sberbankonline")], iconSymbol: "creditcard.fill", accentName: "green", searchKeywords: "сбер, sber, сбербанк"),
        CatalogApp(id: "tbank", name: "Т-Банк (Тинькофф)", category: "Банки", editions: [AppEdition(id: "ed_455652438", title: "Оригинал", appId: "455652438", bundleId: "ru.tcsbank.TinkoffBank")], iconSymbol: "shield.fill", accentName: "yellow", searchKeywords: "т-банк, тинькофф, tinkoff, tbank"),
        CatalogApp(id: "alfabank", name: "Альфа-Банк", category: "Банки", editions: [AppEdition(id: "ed_353194635", title: "Оригинал", appId: "353194635", bundleId: "ru.alfabank.oapi")], iconSymbol: "a.circle.fill", accentName: "red", searchKeywords: "альфа, alfa"),
        CatalogApp(id: "vtb", name: "ВТБ Онлайн", category: "Банки", editions: [AppEdition(id: "ed_402323254", title: "Оригинал", appId: "402323254", bundleId: "ru.vtb24.mobilebanking.ios")], iconSymbol: "building.columns.fill", accentName: "blue", searchKeywords: "втб, vtb"),
        CatalogApp(id: "2gis", name: "2ГИС", category: "Сервисы", editions: [AppEdition(id: "ed_481627348", title: "Оригинал", appId: "481627348", bundleId: "ru.dublgis.dgismobile")], iconSymbol: "map.fill", accentName: "mint", searchKeywords: "2гис, 2gis, карты")
    ]
}
