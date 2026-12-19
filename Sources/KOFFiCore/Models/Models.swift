import Foundation
import SwiftUI
import AppKit

public enum KoffiFormat {
    /// Быстрое форматирование размера файла без аллокаций ByteCountFormatter / ICU (критично для 120 FPS скролла).
    public static func fileSize(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "" }
        let d = Double(bytes)
        if bytes >= 1_000_000_000 {
            return String(format: "%.2f ГБ", d / 1_000_000_000.0).replacingOccurrences(of: ".", with: ",")
        } else if bytes >= 1_000_000 {
            let mb = d / 1_000_000.0
            if mb >= 100 {
                return "\(Int(mb.rounded())) МБ"
            }
            return String(format: "%.1f МБ", mb).replacingOccurrences(of: ".", with: ",")
        } else if bytes >= 1_000 {
            return "\(Int((d / 1_000.0).rounded())) КБ"
        } else {
            return "\(bytes) Б"
        }
    }
}

public enum KoffiPalette {
    public static let successText = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.systemGreen
            : NSColor(srgbRed: 0.08, green: 0.48, blue: 0.20, alpha: 1.0)
    })

    public static let warningText = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.systemOrange
            : NSColor(srgbRed: 0.72, green: 0.36, blue: 0.0, alpha: 1.0)
    })

    public static let dangerText = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.systemRed
            : NSColor(srgbRed: 0.76, green: 0.12, blue: 0.14, alpha: 1.0)
    })
}

public struct AppleAccountProfile: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID = UUID()
    public var label: String
    public var email: String
    public var region: String
    public var hasStoredToken: Bool = false
    public var keychainService: String = "ipatool-rs"
    public var keychainAccount: String = "account"
    public var lastUsed: Date = Date()

    public init(
        id: UUID = UUID(),
        label: String,
        email: String,
        region: String,
        hasStoredToken: Bool = false,
        keychainService: String = "ipatool-rs",
        keychainAccount: String = "account",
        lastUsed: Date = Date()
    ) {
        self.id = id
        self.label = label
        self.email = email
        self.region = region
        self.hasStoredToken = hasStoredToken
        self.keychainService = keychainService
        self.keychainAccount = keychainAccount
        self.lastUsed = lastUsed
    }
}

public struct AccountLibraryItem: Identifiable, Codable, Hashable, Sendable {
    public var id: String { appId.isEmpty ? bundleId.lowercased() : appId }
    public var name: String
    public var editionTitle: String
    public var appId: String
    public var bundleId: String
    public var category: String
    public var catalogAppId: String?
    public var versionsCount: Int
    public var checkedAt: Date
    public var purchaseDate: String = ""
    public var iconUrl: String? = nil

    enum CodingKeys: String, CodingKey {
        case name, editionTitle, appId, bundleId, category, catalogAppId, versionsCount, checkedAt, purchaseDate, iconUrl
    }

    public init(
        name: String,
        editionTitle: String,
        appId: String,
        bundleId: String,
        category: String,
        catalogAppId: String?,
        versionsCount: Int,
        checkedAt: Date,
        purchaseDate: String = "",
        iconUrl: String? = nil
    ) {
        self.name = name
        self.editionTitle = editionTitle
        self.appId = appId
        self.bundleId = bundleId
        self.category = category
        self.catalogAppId = catalogAppId
        self.versionsCount = versionsCount
        self.checkedAt = checkedAt
        self.purchaseDate = purchaseDate
        self.iconUrl = iconUrl
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? c.decode(String.self, forKey: .name)) ?? "Приложение"
        editionTitle = (try? c.decode(String.self, forKey: .editionTitle)) ?? "App Store"
        appId = (try? c.decode(String.self, forKey: .appId)) ?? ""
        bundleId = (try? c.decode(String.self, forKey: .bundleId)) ?? ""
        category = (try? c.decode(String.self, forKey: .category)) ?? "Покупки"
        catalogAppId = try? c.decode(String.self, forKey: .catalogAppId)
        versionsCount = (try? c.decode(Int.self, forKey: .versionsCount)) ?? 1
        checkedAt = (try? c.decode(Date.self, forKey: .checkedAt)) ?? Date()
        purchaseDate = (try? c.decode(String.self, forKey: .purchaseDate)) ?? ""
        iconUrl = try? c.decode(String.self, forKey: .iconUrl)
    }
}

public enum OwnershipCheckState: Equatable, Sendable {
    case unknown
    case checking
    case owned
    case notOwned
}

public struct AppEdition: Identifiable, Codable, Hashable, Sendable {
    public var id: String = UUID().uuidString
    public var title: String
    public var appId: String
    public var bundleId: String
    public var version: String = ""
    public var addedDate: String = ""
    public var isAvailableInStore: Bool = false
    public var fileSizeBytes: Int64 = 0
    public var minOS: String = ""

    public var formattedSize: String {
        KoffiFormat.fileSize(fileSizeBytes)
    }

    enum CodingKeys: String, CodingKey {
        case id, title, appId, bundleId, version, addedDate, isAvailableInStore, fileSizeBytes, minOS
    }

    public init(
        id: String = UUID().uuidString,
        title: String,
        appId: String,
        bundleId: String = "",
        version: String = "",
        addedDate: String = "",
        isAvailableInStore: Bool = false,
        fileSizeBytes: Int64 = 0,
        minOS: String = ""
    ) {
        self.id = id
        self.title = title
        self.appId = appId
        self.bundleId = bundleId
        self.version = version
        self.addedDate = addedDate
        self.isAvailableInStore = isAvailableInStore
        self.fileSizeBytes = fileSizeBytes
        self.minOS = minOS
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        title = (try? c.decode(String.self, forKey: .title)) ?? "Основная версия"
        appId = (try? c.decode(String.self, forKey: .appId)) ?? ""
        bundleId = (try? c.decode(String.self, forKey: .bundleId)) ?? ""
        version = (try? c.decode(String.self, forKey: .version)) ?? ""
        addedDate = (try? c.decode(String.self, forKey: .addedDate)) ?? ""
        isAvailableInStore = (try? c.decode(Bool.self, forKey: .isAvailableInStore)) ?? false
        fileSizeBytes = (try? c.decode(Int64.self, forKey: .fileSizeBytes)) ?? 0
        minOS = (try? c.decode(String.self, forKey: .minOS)) ?? ""
    }
}

public struct CatalogApp: Identifiable, Codable, Hashable, Sendable {
    public var id: String = UUID().uuidString
    public var name: String
    public var category: String
    public var iconUrl: String?
    public var editions: [AppEdition]
    public var preferredAccountId: UUID?
    public var iconSymbol: String?
    public var accentName: String?
    public var searchKeywords: String = ""

    public var latestEdition: AppEdition? { editions.first }
    public var hasAvailableEdition: Bool { editions.contains(where: { $0.isAvailableInStore }) }
    public var latestAddedDate: String {
        editions.map(\.addedDate).filter { !$0.isEmpty }.max() ?? ""
    }

    public var displaySymbol: String {
        if let iconSymbol, !iconSymbol.isEmpty { return iconSymbol }
        let cat = category.lowercased()
        if cat.contains("банк") || cat.contains("финанс") { return "building.columns.fill" }
        if cat.contains("игр") { return "gamecontroller.fill" }
        if cat.contains("связ") || cat.contains("соц") || cat.contains("мессендж") { return "bubble.left.and.bubble.right.fill" }
        if cat.contains("сервис") || cat.contains("транспорт") { return "sparkles" }
        return "app.fill"
    }

    public var displayColor: Color {
        switch accentName ?? "" {
        case "green": return .green
        case "yellow": return .yellow
        case "red": return .red
        case "blue": return .blue
        case "indigo": return .indigo
        case "orange": return .orange
        case "mint": return .mint
        case "purple": return .purple
        default:
            let palette: [Color] = [.blue, .indigo, .mint, .orange, .purple, .teal, .green]
            let hash = abs(name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) })
            return palette[hash % palette.count]
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, name, category, iconUrl, editions, preferredAccountId, iconSymbol, accentName, searchKeywords
        case appId, bundleId
    }

    public init(
        id: String = UUID().uuidString,
        name: String,
        category: String,
        iconUrl: String? = nil,
        editions: [AppEdition],
        preferredAccountId: UUID? = nil,
        iconSymbol: String? = nil,
        accentName: String? = nil,
        searchKeywords: String = ""
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.iconUrl = iconUrl
        self.editions = editions
        self.preferredAccountId = preferredAccountId
        self.iconSymbol = iconSymbol
        self.accentName = accentName
        self.searchKeywords = searchKeywords
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let strId = try? c.decode(String.self, forKey: .id) {
            id = strId
        } else if let uuidId = try? c.decode(UUID.self, forKey: .id) {
            id = uuidId.uuidString
        } else {
            id = UUID().uuidString
        }
        name = (try? c.decode(String.self, forKey: .name)) ?? "Приложение"
        category = (try? c.decode(String.self, forKey: .category)) ?? "Разное"
        iconUrl = try? c.decode(String.self, forKey: .iconUrl)
        preferredAccountId = try? c.decode(UUID.self, forKey: .preferredAccountId)
        iconSymbol = try? c.decode(String.self, forKey: .iconSymbol)
        accentName = try? c.decode(String.self, forKey: .accentName)
        searchKeywords = (try? c.decode(String.self, forKey: .searchKeywords)) ?? ""

        if let decodedEditions = try? c.decode([AppEdition].self, forKey: .editions), !decodedEditions.isEmpty {
            editions = decodedEditions
        } else {
            let legacyAppId = (try? c.decode(String.self, forKey: .appId)) ?? ""
            let legacyBundleId = (try? c.decode(String.self, forKey: .bundleId)) ?? ""
            editions = [AppEdition(id: "legacy_\(legacyAppId)_\(legacyBundleId)", title: "Классическая версия", appId: legacyAppId, bundleId: legacyBundleId)]
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(category, forKey: .category)
        try c.encodeIfPresent(iconUrl, forKey: .iconUrl)
        try c.encode(editions, forKey: .editions)
        try c.encodeIfPresent(preferredAccountId, forKey: .preferredAccountId)
        try c.encodeIfPresent(iconSymbol, forKey: .iconSymbol)
        try c.encodeIfPresent(accentName, forKey: .accentName)
        try c.encode(searchKeywords, forKey: .searchKeywords)
    }
}

public struct AppVersionItem: Identifiable, Hashable, Sendable {
    public var id: String { versionId }
    public let versionId: String
    public var displayVersion: String
    public var releaseDate: String = ""

    public var pickerLabel: String {
        var parts: [String] = []
        if !displayVersion.isEmpty {
            parts.append("v\(displayVersion)")
        } else {
            parts.append("Сборка \(versionId)")
        }
        if !displayVersion.isEmpty {
            parts.append("(\(versionId))")
        }
        if !releaseDate.isEmpty {
            parts.append("• \(String(releaseDate.prefix(10)))")
        }
        return parts.joined(separator: " ")
    }

    public init(versionId: String, displayVersion: String = "", releaseDate: String = "") {
        self.versionId = versionId
        self.displayVersion = displayVersion
        self.releaseDate = releaseDate
    }
}

public struct AppStoreSearchResult: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let bundleId: String
    public let developer: String
    public let version: String
    public let genre: String
    public let artworkURL: URL?
}

public struct InspectedIPAInfo: Sendable {
    public let path: String
    public let name: String
    public let bundleId: String
    public let version: String
    public let minOS: String
    public let fileSizeBytes: Int64
    public let isFairPlayEncrypted: Bool
}

public struct LocalIPAFile: Identifiable, Codable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let fileName: String
    public let appName: String
    public let bundleId: String
    public let version: String
    public let minOS: String
    public let fileSizeBytes: Int64
    public let modifiedDate: Date

    public var iconCacheKey: String {
        let base = bundleId.isEmpty ? fileName : bundleId
        return "local_\(base)"
    }

    public var formattedSize: String {
        KoffiFormat.fileSize(fileSizeBytes)
    }
}

public struct ConnectedDevice: Identifiable, Hashable, Sendable {
    public var id: String { udid }
    public let udid: String
    public let name: String
    public let connectionType: String
    public let iosVersion: String
}

public struct DeviceStorageInfo: Equatable, Sendable {
    public let totalBytes: Int64
    public let availableBytes: Int64

    public var usedBytes: Int64 { max(0, totalBytes - availableBytes) }
    public var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }
    public var formattedAvailable: String {
        ByteCountFormatter.string(fromByteCount: availableBytes, countStyle: .decimal)
    }
    public var formattedTotal: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .decimal)
    }
}

public struct DeviceInstalledApp: Identifiable, Hashable, Sendable {
    public var id: String { bundleId }
    public let name: String
    public let bundleId: String
    public let version: String
    public var appId: String = ""
    public var externalVersionId: String = ""
    public var appleAccountEmail: String = ""
}

public struct DeviceAppUpdateInfo: Equatable, Sendable {
    public let latestVersion: String
    public let appId: String
}

public struct TransferReadyApp: Identifiable, Hashable, Sendable {
    public var id: String { ipaPath }
    public let name: String
    public let bundleId: String
    public let ipaPath: String
    public let sourceDeviceName: String
    public let exportedAt: Date
}

public enum InstallMode: String, CaseIterable, Identifiable, Sendable {
    case appStoreRestore = "Из App Store"
    case freeAppleID = "На 7 дней (бесплатно)"
    case certificateP12 = "Свой сертификат"
    case paidDeveloper = "Разработчик (1 год)"

    public var id: String { rawValue }

    public var subtitle: String {
        switch self {
        case .appStoreRestore: return "Оригинальный файл. Не слетает."
        case .freeAppleID: return "Обычный Apple Account. До 3 приложений."
        case .certificateP12: return "Файлы .p12 и .mobileprovision."
        case .paidDeveloper: return "Платный аккаунт Apple Developer."
        }
    }

    public var icon: String {
        switch self {
        case .appStoreRestore: return "checkmark.seal.fill"
        case .freeAppleID: return "clock.fill"
        case .certificateP12: return "key.fill"
        case .paidDeveloper: return "star.circle.fill"
        }
    }
}

public struct SignedAppRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID = UUID()
    public var appName: String
    public var ipaPath: String
    public var accountEmail: String
    public var isPaidDev: Bool
    public var signedAt: Date
    public var expiresAt: Date

    public var isExpired: Bool {
        expiresAt.timeIntervalSinceNow <= 0
    }

    public var daysLeft: Int {
        let remaining = expiresAt.timeIntervalSinceNow
        guard remaining > 0 else { return 0 }
        return Int(ceil(remaining / 86_400.0))
    }

    public var isExpiringSoon: Bool {
        expiresAt.timeIntervalSinceNow <= 2 * 86_400
    }

    public var expirationStatusText: String {
        let remaining = expiresAt.timeIntervalSinceNow
        guard remaining > 0 else { return "Истекла" }
        if remaining < 86_400 {
            let hours = max(1, Int(ceil(remaining / 3_600.0)))
            return "Осталось \(hours) ч."
        }
        let days = Int(ceil(remaining / 86_400.0))
        return "Осталось \(days) дн."
    }
}

public struct PendingResignRequest: Equatable, Sendable {
    public let id: UUID
    public let ipaPath: String
    public let accountEmail: String
    public let isPaidDev: Bool

    public init(id: UUID = UUID(), ipaPath: String, accountEmail: String, isPaidDev: Bool) {
        self.id = id
        self.ipaPath = ipaPath
        self.accountEmail = accountEmail
        self.isPaidDev = isPaidDev
    }
}

public struct QueuedOperationSummary: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let subtitle: String
}

public enum StoreFilterOption: String, CaseIterable, Identifiable, Sendable {
    case all = "Все"
    case inAppStore = "В App Store"
    case ownedInLibrary = "В покупках"

    public var id: String { rawValue }
}

public enum StoreSortOption: String, CaseIterable, Identifiable, Sendable {
    case defaultOrder = "По умолчанию"
    case nameAsc = "По названию (А–Я)"
    case availableFirst = "Сначала в App Store"
    case newestFirst = "Сначала свежие"

    public var id: String { rawValue }

    public var shortTitle: String {
        switch self {
        case .defaultOrder: return "Сортировка"
        case .nameAsc: return "А–Я"
        case .availableFirst: return "В App Store"
        case .newestFirst: return "Свежие"
        }
    }
}

public enum LibrarySortOption: String, CaseIterable, Identifiable, Sendable {
    case newest = "По дате"
    case largest = "По размеру"
    case name = "По имени"

    public var id: String { rawValue }
}

public struct AppSettingsStore: Codable, Sendable {
    public var anisetteServerURL: String = "https://new.ani.sidestore.io"
    public var installAfterDownload: Bool = true
    public var lastCatalogSync: Date? = nil
    public var activeAccountId: UUID? = nil
    public var customIpatoolPath: String? = nil
    public var customZsignPath: String? = nil
    public var customPymobiledevice3Path: String? = nil
    public var customSideloadCLIPath: String? = nil
    public var customDownloadsDir: String? = nil

    enum CodingKeys: String, CodingKey {
        case anisetteServerURL, installAfterDownload, lastCatalogSync, activeAccountId
        case customIpatoolPath, customZsignPath, customPymobiledevice3Path, customSideloadCLIPath
        case customDownloadsDir
    }

    public init(
        anisetteServerURL: String = "https://new.ani.sidestore.io",
        installAfterDownload: Bool = true,
        lastCatalogSync: Date? = nil,
        activeAccountId: UUID? = nil,
        customIpatoolPath: String? = nil,
        customZsignPath: String? = nil,
        customPymobiledevice3Path: String? = nil,
        customSideloadCLIPath: String? = nil,
        customDownloadsDir: String? = nil
    ) {
        self.anisetteServerURL = anisetteServerURL
        self.installAfterDownload = installAfterDownload
        self.lastCatalogSync = lastCatalogSync
        self.activeAccountId = activeAccountId
        self.customIpatoolPath = customIpatoolPath
        self.customZsignPath = customZsignPath
        self.customPymobiledevice3Path = customPymobiledevice3Path
        self.customSideloadCLIPath = customSideloadCLIPath
        self.customDownloadsDir = customDownloadsDir
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        anisetteServerURL = (try? c.decode(String.self, forKey: .anisetteServerURL)) ?? "https://new.ani.sidestore.io"
        installAfterDownload = (try? c.decode(Bool.self, forKey: .installAfterDownload)) ?? true
        lastCatalogSync = try? c.decode(Date.self, forKey: .lastCatalogSync)
        activeAccountId = try? c.decode(UUID.self, forKey: .activeAccountId)
        customIpatoolPath = try? c.decode(String.self, forKey: .customIpatoolPath)
        customZsignPath = try? c.decode(String.self, forKey: .customZsignPath)
        customPymobiledevice3Path = try? c.decode(String.self, forKey: .customPymobiledevice3Path)
        customSideloadCLIPath = try? c.decode(String.self, forKey: .customSideloadCLIPath)
        customDownloadsDir = try? c.decode(String.self, forKey: .customDownloadsDir)
    }
}

public struct DumpAccountEntry: Codable, Sendable {
    public var id: UUID
    public var label: String
    public var email: String
    public var region: String
}

public struct DumpSignedRecord: Codable, Sendable {
    public var appName: String
    public var accountEmail: String
    public var isPaidDev: Bool
    public var signedAt: Date
    public var expiresAt: Date
}

public struct KoffiConfigDump: Codable, Sendable {
    public var schemaVersion: Int = 2
    public var appName: String = "KOFFi"
    public var exportedAt: Date = Date()
    public var securityNote: String = "Безопасный дамп KOFFi: пароли, токены авторизации и сертификаты (.p12 / .mobileprovision) не сохраняются."
    public var settings: AppSettingsStore
    public var accounts: [DumpAccountEntry]
    public var catalog: [CatalogApp]
    public var signedHistory: [DumpSignedRecord]
}

public enum SidebarTab: String, CaseIterable, Identifiable, Sendable {
    case store = "Магазин"
    case library = "Скачанные"
    case installFile = "Установить файл"
    case myDevice = "Мой iPhone"
    case accounts = "Аккаунты"
    case settings = "Настройки"

    public var id: String { rawValue }

    public var icon: String {
        switch self {
        case .store: return "square.grid.2x2.fill"
        case .library: return "tray.and.arrow.down.fill"
        case .installFile: return "arrow.down.doc.fill"
        case .myDevice: return "iphone.gen3"
        case .accounts: return "person.crop.circle.fill"
        case .settings: return "gearshape.fill"
        }
    }
}
