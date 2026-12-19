import Foundation
import AppKit
import CoreGraphics
import ImageIO
import CryptoKit
import Observation

/// Персональный наблюдаемый слот для одной иконки — обновление слота перерисовывает ТОЛЬКО одну карточку,
/// не затрагивая остальные видимые строки списка.
@MainActor
@Observable
public final class IconSlot {
    public var image: NSImage?
}

/// Потокобезопасный индекс файлов дискового кэша IconCacheV2:
/// один раз читает каталог при старте (~1 мс) и полностью убирает лишние stat()/open() на промахах при скролле.
private actor DiskCacheIndex {
    private let cacheDir: URL
    private var filenames: Set<String>?

    init(cacheDir: URL) {
        self.cacheDir = cacheDir
    }

    private func ensureLoaded() -> Set<String> {
        if let filenames { return filenames }
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: cacheDir.path)) ?? []
        let set = Set(entries)
        self.filenames = set
        return set
    }

    func warmUp() {
        _ = ensureLoaded()
    }

    func contains(_ filename: String) -> Bool {
        ensureLoaded().contains(filename)
    }

    func insert(_ filename: String) {
        var set = ensureLoaded()
        set.insert(filename)
        filenames = set
    }

    func reset() {
        filenames = []
    }
}

/// Ограничитель параллельных фоновых декодирований PNG (макс. 4 одновременно),
/// чтобы резкий скролл по 300 элементам не создавал лавину потоков.
private actor DecodeLimiter {
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int = 4) {
        self.limit = limit
    }

    func withPermit<T: Sendable>(_ work: @Sendable () async -> T) async -> T {
        if active < limit {
            active += 1
        } else {
            await withCheckedContinuation { cont in
                waiters.append(cont)
            }
        }
        let result = await work()
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            active = max(0, active - 1)
        }
        return result
    }
}

@MainActor
@Observable
public final class IconManager {
    public static let shared = IconManager()

    public private(set) var cacheGeneration: Int = 0

    @ObservationIgnored private let memoryCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 400
        c.totalCostLimit = 40 * 1024 * 1024 // ~40 МБ для пре-декодированных 128×128 иконок
        return c
    }()
    @ObservationIgnored private var slots: [String: IconSlot] = [:]
    @ObservationIgnored private var populatedSlotOrder: [String] = []
    @ObservationIgnored private let maxPopulatedSlots = 400
    @ObservationIgnored private var inFlightDisk: Set<String> = []
    @ObservationIgnored private var inFlightNetwork: Set<String> = []
    @ObservationIgnored private var attemptedNetworkKeys: Set<String> = []
    @ObservationIgnored private var pendingApps: [String: CatalogApp] = [:]
    @ObservationIgnored private var pendingOrder: [String] = []
    @ObservationIgnored private var isProcessingQueue = false

    private struct IdentifierRequest: Sendable {
        let cacheKey: String
        let appId: String
        let bundleId: String
        let name: String
        let iconUrl: String?
    }
    @ObservationIgnored private var pendingIdentifiers: [String: IdentifierRequest] = [:]
    @ObservationIgnored private var pendingIdentifierOrder: [String] = []
    @ObservationIgnored private var isProcessingIdentifierQueue = false

    @ObservationIgnored private let cacheDir: URL
    @ObservationIgnored private let diskIndex: DiskCacheIndex
    @ObservationIgnored private let decodeLimiter = DecodeLimiter(limit: 4)

    @ObservationIgnored private nonisolated static let iconSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 15
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)"
        ]
        return URLSession(configuration: cfg)
    }()

    private init() {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let dir = base.appendingPathComponent("KOFFi/IconCacheV2", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        self.cacheDir = dir
        let idx = DiskCacheIndex(cacheDir: dir)
        self.diskIndex = idx
        Task.detached(priority: .utility) {
            await idx.warmUp()
        }
    }

    /// Строго O(1) чтение слота без каких-либо аллокаций/фильтров и без мутации уже наблюдаемых @Observable свойств внутри SwiftUI View.body.
    public func slot(for key: String) -> IconSlot {
        if let existing = slots[key] {
            return existing
        }
        let s = IconSlot()
        if let cached = memoryCache.object(forKey: key as NSString) {
            s.image = cached
            recordPopulatedSlotLRU(for: key)
        }
        slots[key] = s
        return s
    }

    private func recordPopulatedSlotLRU(for key: String) {
        if let idx = populatedSlotOrder.firstIndex(of: key) {
            populatedSlotOrder.remove(at: idx)
        }
        populatedSlotOrder.append(key)
        while populatedSlotOrder.count > maxPopulatedSlots {
            let evictedKey = populatedSlotOrder.removeFirst()
            if evictedKey != key {
                slots[evictedKey]?.image = nil
                memoryCache.removeObject(forKey: evictedKey as NSString)
            }
        }
    }

    private nonisolated static func hashedFilename(for key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        return digest.map { String(format: "%02x", $0) }.joined() + ".png"
    }

    private nonisolated static func fileURL(in cacheDir: URL, for key: String) -> URL {
        cacheDir.appendingPathComponent(hashedFilename(for: key))
    }

    public func resetFailedLookups() {
        attemptedNetworkKeys.removeAll()
        cacheGeneration += 1
    }

    public func clearCache() {
        pendingApps.removeAll()
        pendingOrder.removeAll()
        pendingIdentifiers.removeAll()
        pendingIdentifierOrder.removeAll()
        memoryCache.removeAllObjects()
        for slot in slots.values { slot.image = nil }
        populatedSlotOrder.removeAll()
        attemptedNetworkKeys.removeAll()
        inFlightDisk.removeAll()
        inFlightNetwork.removeAll()
        cacheGeneration += 1

        let dir = cacheDir
        let idx = diskIndex
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            await idx.reset()
        }
    }

    /// Отменяемая загрузка иконки для строки каталога (вызывается из SwiftUI `.task`).
    /// - RAM-хит: синхронно 0 мс.
    /// - Диск-хит: мгновенное пре-декодирование в BGRA вне главного потока (макс. 4 параллельно).
    /// - Промах: ждёт 85 мс — если пользователь проскроллил мимо, задача отменяется без сетевых запросов.
    public func prepareIcon(for app: CatalogApp) async {
        let key = app.id
        if let cached = memoryCache.object(forKey: key as NSString) {
            if slots[key]?.image == nil {
                publishInMemory(cached, for: key, generation: cacheGeneration)
            }
            return
        }
        if inFlightDisk.contains(key) || inFlightNetwork.contains(key) {
            return
        }

        let gen = cacheGeneration
        let dir = cacheDir
        let filename = Self.hashedFilename(for: key)

        if await diskIndex.contains(filename) {
            guard !Task.isCancelled, cacheGeneration == gen else { return }
            if memoryCache.object(forKey: key as NSString) != nil || inFlightDisk.contains(key) { return }
            inFlightDisk.insert(key)
            let url = dir.appendingPathComponent(filename)
            let decoded = await decodeLimiter.withPermit {
                await Task.detached(priority: .userInitiated) {
                    Self.decodePreRenderedBGRA(fromURL: url, maxSide: 128)
                }.value
            }
            inFlightDisk.remove(key)
            guard cacheGeneration == gen else { return }
            if let decoded {
                publishInMemory(decoded, for: key, generation: gen)
                return
            }
        }

        guard !attemptedNetworkKeys.contains(key), pendingApps[key] == nil else { return }
        // Задержка 85 мс отсекает строки, пролетающие мимо при быстром скролле
        try? await Task.sleep(for: .milliseconds(85))
        guard !Task.isCancelled, cacheGeneration == gen else { return }
        guard memoryCache.object(forKey: key as NSString) == nil,
              !inFlightNetwork.contains(key),
              !attemptedNetworkKeys.contains(key),
              pendingApps[key] == nil else { return }

        pendingApps[key] = app
        pendingOrder.append(key)
        ensureQueueRunning()
    }

    public func prepareIconForLocalIPA(_ file: LocalIPAFile) async {
        let key = file.iconCacheKey
        if let cached = memoryCache.object(forKey: key as NSString) {
            if slots[key]?.image == nil {
                publishInMemory(cached, for: key, generation: cacheGeneration)
            }
            return
        }
        if inFlightDisk.contains(key) || inFlightNetwork.contains(key) || attemptedNetworkKeys.contains(key) {
            return
        }

        let gen = cacheGeneration
        let dir = cacheDir
        let filename = Self.hashedFilename(for: key)

        if await diskIndex.contains(filename) {
            guard !Task.isCancelled, cacheGeneration == gen else { return }
            if memoryCache.object(forKey: key as NSString) != nil || inFlightDisk.contains(key) { return }
            inFlightDisk.insert(key)
            let url = dir.appendingPathComponent(filename)
            let decoded = await decodeLimiter.withPermit {
                await Task.detached(priority: .userInitiated) {
                    Self.decodePreRenderedBGRA(fromURL: url, maxSide: 128)
                }.value
            }
            inFlightDisk.remove(key)
            guard cacheGeneration == gen else { return }
            if let decoded {
                publishInMemory(decoded, for: key, generation: gen)
                return
            }
        }

        try? await Task.sleep(for: .milliseconds(60))
        guard !Task.isCancelled, cacheGeneration == gen else { return }
        guard memoryCache.object(forKey: key as NSString) == nil,
              !inFlightNetwork.contains(key),
              !attemptedNetworkKeys.contains(key) else { return }
        inFlightNetwork.insert(key)
        defer {
            if cacheGeneration == gen {
                inFlightNetwork.remove(key)
                attemptedNetworkKeys.insert(key)
            }
        }
        await extractAndCacheIcon(fromIPA: file.path, cacheKey: key)
    }

    /// Батчевая подгрузка иконок для «Мой iPhone» и «Библиотека аккаунта» с отменой при быстром скролле.
    public func prepareIconForIdentifier(cacheKey: String, appId: String, bundleId: String, name: String, iconUrl: String? = nil) async {
        if let cached = memoryCache.object(forKey: cacheKey as NSString) {
            if slots[cacheKey]?.image == nil {
                publishInMemory(cached, for: cacheKey, generation: cacheGeneration)
            }
            return
        }
        if inFlightDisk.contains(cacheKey) || inFlightNetwork.contains(cacheKey) {
            return
        }

        let gen = cacheGeneration
        let dir = cacheDir
        let filename = Self.hashedFilename(for: cacheKey)

        if await diskIndex.contains(filename) {
            guard !Task.isCancelled, cacheGeneration == gen else { return }
            if memoryCache.object(forKey: cacheKey as NSString) != nil || inFlightDisk.contains(cacheKey) { return }
            inFlightDisk.insert(cacheKey)
            let url = dir.appendingPathComponent(filename)
            let decoded = await decodeLimiter.withPermit {
                await Task.detached(priority: .userInitiated) {
                    Self.decodePreRenderedBGRA(fromURL: url, maxSide: 128)
                }.value
            }
            inFlightDisk.remove(cacheKey)
            guard cacheGeneration == gen else { return }
            if let decoded {
                publishInMemory(decoded, for: cacheKey, generation: gen)
                return
            }
        }

        guard !attemptedNetworkKeys.contains(cacheKey), pendingIdentifiers[cacheKey] == nil else { return }
        try? await Task.sleep(for: .milliseconds(85))
        guard !Task.isCancelled, cacheGeneration == gen else { return }
        guard memoryCache.object(forKey: cacheKey as NSString) == nil,
              !inFlightNetwork.contains(cacheKey),
              !attemptedNetworkKeys.contains(cacheKey),
              pendingIdentifiers[cacheKey] == nil else { return }

        pendingIdentifiers[cacheKey] = IdentifierRequest(
            cacheKey: cacheKey,
            appId: appId,
            bundleId: bundleId,
            name: name,
            iconUrl: iconUrl
        )
        pendingIdentifierOrder.append(cacheKey)
        ensureIdentifierQueueRunning()
    }

    private func ensureIdentifierQueueRunning() {
        guard !isProcessingIdentifierQueue else { return }
        isProcessingIdentifierQueue = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isProcessingIdentifierQueue = false }
            while !self.pendingIdentifierOrder.isEmpty {
                try? await Task.sleep(for: .milliseconds(70))
                if self.pendingIdentifierOrder.isEmpty { break }
                await self.processNextIdentifierBatch()
            }
        }
    }

    private func processNextIdentifierBatch() async {
        let gen = cacheGeneration
        var batch: [IdentifierRequest] = []
        while batch.count < 16 && !pendingIdentifierOrder.isEmpty {
            let key = pendingIdentifierOrder.removeFirst()
            if let req = pendingIdentifiers.removeValue(forKey: key) {
                batch.append(req)
                inFlightNetwork.insert(key)
            }
        }
        guard !batch.isEmpty else { return }

        var directURLs: [String: String] = [:]
        var appIds: [String] = []
        var seenAppIds = Set<String>()

        for req in batch {
            if let url = req.iconUrl, !url.isEmpty {
                directURLs[req.cacheKey] = url
            } else if !req.appId.isEmpty, req.appId.allSatisfy(\.isNumber), seenAppIds.insert(req.appId).inserted {
                appIds.append(req.appId)
            }
        }

        var artByAppId: [String: String] = [:]
        if !appIds.isEmpty {
            let ru = await Self.batchLookupArtwork(ids: appIds, country: "ru")
            for (k, v) in ru.map { artByAppId[k] = v }
            let missingUS = appIds.filter { artByAppId[$0] == nil }
            if !missingUS.isEmpty {
                let us = await Self.batchLookupArtwork(ids: missingUS, country: "us")
                for (k, v) in us.map { artByAppId[k] = v }
            }
        }

        let dir = cacheDir
        let idx = diskIndex
        for start in stride(from: 0, to: batch.count, by: 4) {
            let slice = Array(batch[start..<min(start + 4, batch.count)])
            await withTaskGroup(of: (String, NSImage?).self) { group in
                for req in slice {
                    let direct = directURLs[req.cacheKey] ?? (!req.appId.isEmpty ? artByAppId[req.appId] : nil)
                    group.addTask {
                        if let url = direct, let data = await Self.fetchBytes(from: url),
                           let thumb = Self.decodeDownscaleAndWriteToDisk(data: data, cacheDir: dir, key: req.cacheKey, isFavicon: false) {
                            await idx.insert(Self.hashedFilename(for: req.cacheKey))
                            return (req.cacheKey, thumb)
                        }
                        if !req.bundleId.isEmpty,
                           let enc = req.bundleId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                            for reg in ["ru", "us"] {
                                let q = "https://itunes.apple.com/lookup?bundleId=\(enc)&country=\(reg)"
                                if let data = await Self.fetchBytes(from: q),
                                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                                   let results = json["results"] as? [[String: Any]],
                                   let first = results.first {
                                    let artUrl = (first["artworkUrl512"] as? String)
                                        ?? (first["artworkUrl100"] as? String)?.replacingOccurrences(of: "100x100bb", with: "256x256bb")
                                    if let artUrl, let imgData = await Self.fetchBytes(from: artUrl),
                                       let thumb = Self.decodeDownscaleAndWriteToDisk(data: imgData, cacheDir: dir, key: req.cacheKey, isFavicon: false) {
                                        await idx.insert(Self.hashedFilename(for: req.cacheKey))
                                        return (req.cacheKey, thumb)
                                    }
                                }
                            }
                        }
                        if let domain = Self.officialBrandDomain(name: req.name, keywords: req.bundleId) {
                            for u in [
                                "https://favicon.yandex.net/favicon/v2/https://\(domain)?size=120&stub=0",
                                "https://www.google.com/s2/favicons?domain=\(domain)&sz=128"
                            ] {
                                if let imgData = await Self.fetchBytes(from: u),
                                   let thumb = Self.decodeDownscaleAndWriteToDisk(data: imgData, cacheDir: dir, key: req.cacheKey, isFavicon: true) {
                                    await idx.insert(Self.hashedFilename(for: req.cacheKey))
                                    return (req.cacheKey, thumb)
                                }
                            }
                        }
                        return (req.cacheKey, nil)
                    }
                }
                for await (key, thumb) in group {
                    if let thumb {
                        self.publishInMemory(thumb, for: key, generation: gen)
                    }
                }
            }
        }

        guard self.cacheGeneration == gen else { return }
        for req in batch {
            inFlightNetwork.remove(req.cacheKey)
            attemptedNetworkKeys.insert(req.cacheKey)
        }
    }

    private func ensureQueueRunning() {
        guard !isProcessingQueue else { return }
        isProcessingQueue = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isProcessingQueue = false }
            while !self.pendingOrder.isEmpty {
                try? await Task.sleep(for: .milliseconds(90))
                if self.pendingOrder.isEmpty { break }
                await self.processNextBatch()
            }
        }
    }

    private func candidateAppIds(in app: CatalogApp) -> [String] {
        let valid = app.editions.filter { !$0.appId.isEmpty && $0.appId.allSatisfy(\.isNumber) }
        let sorted = valid.sorted { a, b in
            if a.isAvailableInStore != b.isAvailableInStore { return a.isAvailableInStore }
            return (Int64(a.appId) ?? 0) > (Int64(b.appId) ?? 0)
        }
        var result: [String] = []
        for ed in sorted.prefix(3) {
            if !result.contains(ed.appId) { result.append(ed.appId) }
        }
        if let orig = valid.first(where: {
            let t = $0.title.lowercased()
            return t.contains("оригинал") || t.contains("основная")
        }), !result.contains(orig.appId) {
            result.append(orig.appId)
        }
        return result
    }

    private nonisolated static func batchLookupArtwork(ids: [String], country: String) async -> (map: [String: String], networkOK: Bool) {
        guard !ids.isEmpty else { return ([:], true) }
        var combined: [String: String] = [:]
        var anyOK = false

        for start in stride(from: 0, to: ids.count, by: 35) {
            let chunk = Array(ids[start..<min(start + 35, ids.count)])
            let urlStr = "https://itunes.apple.com/lookup?id=\(chunk.joined(separator: ","))&country=\(country)"
            guard let data = await fetchBytes(from: urlStr) else { continue }
            anyOK = true

            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let results = json["results"] as? [[String: Any]] {
                for item in results {
                    guard let trackId = (item["trackId"] as? NSNumber)?.int64Value else { continue }
                    let idStr = String(trackId)
                    if let art = item["artworkUrl512"] as? String {
                        combined[idStr] = art
                    } else if let art = item["artworkUrl100"] as? String {
                        combined[idStr] = art.replacingOccurrences(of: "100x100bb", with: "256x256bb")
                    }
                }
            }
        }
        return (combined, anyOK)
    }

    private func processNextBatch() async {
        let gen = cacheGeneration
        var batch: [CatalogApp] = []
        while batch.count < 16 && !pendingOrder.isEmpty {
            let id = pendingOrder.removeFirst()
            if let app = pendingApps.removeValue(forKey: id) {
                batch.append(app)
                inFlightNetwork.insert(app.id)
            }
        }
        guard !batch.isEmpty else { return }

        var directURLs: [String: String] = [:]
        var appToCandidates: [String: [String]] = [:]
        var allTrackIds: [String] = []
        var seenTrackIds = Set<String>()

        for app in batch {
            if let iconUrl = app.iconUrl, !iconUrl.isEmpty {
                directURLs[app.id] = iconUrl
            } else {
                let ids = candidateAppIds(in: app)
                appToCandidates[app.id] = ids
                for tid in ids where seenTrackIds.insert(tid).inserted {
                    allTrackIds.append(tid)
                }
            }
        }

        var artMap: [String: String] = [:]
        let ruRes = await Self.batchLookupArtwork(ids: allTrackIds, country: "ru")
        for (k, v) in ruRes.map { artMap[k] = v }

        let unresolvedAfterRU = batch.filter { app in
            directURLs[app.id] == nil && !(appToCandidates[app.id] ?? []).contains(where: { artMap[$0] != nil })
        }
        let usIds = Array(Set(unresolvedAfterRU.flatMap { appToCandidates[$0.id] ?? [] }))
        var usOK = true
        if !usIds.isEmpty {
            let usRes = await Self.batchLookupArtwork(ids: usIds, country: "us")
            usOK = usRes.networkOK
            for (k, v) in usRes.map { artMap[k] = v }
        }

        let unresolvedAfterUS = batch.filter { app in
            directURLs[app.id] == nil && !(appToCandidates[app.id] ?? []).contains(where: { artMap[$0] != nil })
        }
        let kzIds = Array(Set(unresolvedAfterUS.flatMap { appToCandidates[$0.id] ?? [] }))
        var kzOK = true
        if !kzIds.isEmpty {
            let kzRes = await Self.batchLookupArtwork(ids: kzIds, country: "kz")
            kzOK = kzRes.networkOK
            for (k, v) in kzRes.map { artMap[k] = v }
        }

        let lookupSucceeded = ruRes.networkOK || usOK || kzOK

        struct DownloadJob: Sendable {
            let appId: String
            let urls: [String]
            let isBrandFavicon: Bool
        }
        var jobs: [DownloadJob] = []

        for app in batch {
            if let direct = directURLs[app.id] {
                jobs.append(DownloadJob(appId: app.id, urls: [direct], isBrandFavicon: false))
                continue
            }
            if let matchedId = (appToCandidates[app.id] ?? []).first(where: { artMap[$0] != nil }),
               let artUrl = artMap[matchedId] {
                jobs.append(DownloadJob(appId: app.id, urls: [artUrl], isBrandFavicon: false))
                continue
            }
            if let domain = Self.officialBrandDomain(name: app.name, keywords: app.searchKeywords) {
                jobs.append(DownloadJob(
                    appId: app.id,
                    urls: [
                        "https://favicon.yandex.net/favicon/v2/https://\(domain)?size=120&stub=0",
                        "https://www.google.com/s2/favicons?domain=\(domain)&sz=128"
                    ],
                    isBrandFavicon: true
                ))
            }
        }

        let dir = cacheDir
        let idx = diskIndex
        var resolvedIds = Set<String>()
        for start in stride(from: 0, to: jobs.count, by: 6) {
            let slice = Array(jobs[start..<min(start + 6, jobs.count)])
            await withTaskGroup(of: (String, NSImage?).self) { group in
                for job in slice {
                    group.addTask {
                        for u in job.urls {
                            if let data = await Self.fetchBytes(from: u),
                               let thumb = Self.decodeDownscaleAndWriteToDisk(data: data, cacheDir: dir, key: job.appId, isFavicon: job.isBrandFavicon) {
                                await idx.insert(Self.hashedFilename(for: job.appId))
                                return (job.appId, thumb)
                            }
                        }
                        return (job.appId, nil)
                    }
                }
                for await (appId, thumb) in group {
                    if let thumb {
                        self.publishInMemory(thumb, for: appId, generation: gen)
                        resolvedIds.insert(appId)
                    }
                }
            }
        }

        guard self.cacheGeneration == gen else { return }
        for app in batch {
            inFlightNetwork.remove(app.id)
            if resolvedIds.contains(app.id) || lookupSucceeded {
                attemptedNetworkKeys.insert(app.id)
            }
        }
    }

    private func publishInMemory(_ image: NSImage, for key: String, generation: Int? = nil) {
        if let generation, generation != cacheGeneration { return }
        let cost = max(1024, Int(image.size.width * image.size.height * 4))
        memoryCache.setObject(image, forKey: key as NSString, cost: cost)
        if let existing = slots[key] {
            existing.image = image
        } else {
            let s = IconSlot()
            s.image = image
            slots[key] = s
        }
        recordPopulatedSlotLRU(for: key)
    }

    // MARK: - Чистый CoreGraphics/ImageIO пре-рендер (100% вне главного потока, 0 ленивого декодинга)

    private nonisolated static func decodePreRenderedBGRA(fromURL url: URL, maxSide: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return decodePreRenderedBGRA(fromSource: source, maxSide: maxSide, compositeWhiteBackground: false)
    }

    private nonisolated static func decodePreRenderedBGRA(fromData data: Data, maxSide: Int, compositeWhiteBackground: Bool) -> NSImage? {
        guard data.count > 200,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return decodePreRenderedBGRA(fromSource: source, maxSide: maxSide, compositeWhiteBackground: compositeWhiteBackground)
    }

    private nonisolated static func decodePreRenderedBGRA(
        fromSource source: CGImageSource,
        maxSide: Int,
        compositeWhiteBackground: Bool
    ) -> NSImage? {
        let opts: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let cgSrc = CGImageSourceCreateImageAtIndex(source, 0, opts as CFDictionary),
              cgSrc.width >= 16, cgSrc.height >= 16 else {
            return nil
        }

        let side = maxSide
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        let fullRect = CGRect(x: 0, y: 0, width: side, height: side)

        if compositeWhiteBackground {
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(fullRect)
            let pad = CGFloat(side) * 0.10
            let maxDraw = CGFloat(side) - pad * 2
            let scale = min(maxDraw / CGFloat(cgSrc.width), maxDraw / CGFloat(cgSrc.height))
            let dw = CGFloat(cgSrc.width) * scale
            let dh = CGFloat(cgSrc.height) * scale
            let drawRect = CGRect(
                x: (CGFloat(side) - dw) / 2.0,
                y: (CGFloat(side) - dh) / 2.0,
                width: dw,
                height: dh
            )
            ctx.draw(cgSrc, in: drawRect)
        } else if cgSrc.width == cgSrc.height {
            ctx.draw(cgSrc, in: fullRect)
        } else {
            // Aspect-fill с центрированием для неквадратных обложек
            let scale = max(CGFloat(side) / CGFloat(cgSrc.width), CGFloat(side) / CGFloat(cgSrc.height))
            let dw = CGFloat(cgSrc.width) * scale
            let dh = CGFloat(cgSrc.height) * scale
            let drawRect = CGRect(
                x: (CGFloat(side) - dw) / 2.0,
                y: (CGFloat(side) - dh) / 2.0,
                width: dw,
                height: dh
            )
            ctx.draw(cgSrc, in: drawRect)
        }

        guard let rendered = ctx.makeImage() else { return nil }
        // 64pt logical size (@2x = 128px Retina) — нулевое масштабирование и мгновенная загрузка текстуры GPU
        return NSImage(cgImage: rendered, size: NSSize(width: side / 2, height: side / 2))
    }

    private nonisolated static func writePNG(_ image: NSImage, to dest: URL) {
        guard let cgImg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let mutableData = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(mutableData as CFMutableData, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dst, cgImg, nil)
        guard CGImageDestinationFinalize(dst) else { return }
        try? (mutableData as Data).write(to: dest, options: .atomic)
    }

    private nonisolated static func decodeDownscaleAndWriteToDisk(
        data: Data,
        cacheDir: URL,
        key: String,
        isFavicon: Bool
    ) -> NSImage? {
        guard let rendered = decodePreRenderedBGRA(fromData: data, maxSide: 128, compositeWhiteBackground: isFavicon) else {
            return nil
        }
        let dest = fileURL(in: cacheDir, for: key)
        writePNG(rendered, to: dest)
        return rendered
    }

    private nonisolated static func fetchBytes(from urlString: String) async -> Data? {
        guard let url = URL(string: urlString), url.scheme == "https" else { return nil }
        guard let (data, resp) = try? await iconSession.data(from: url),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              !data.isEmpty else {
            return nil
        }
        return data
    }

    public func extractAndCacheIcon(fromIPA ipaPath: String, cacheKey: String) async {
        let dir = cacheDir
        let idx = diskIndex
        let gen = cacheGeneration
        let thumb: NSImage? = await Task.detached(priority: .utility) {
            await ShellEngine.shared.withSafeUnzipArchivePath(for: ipaPath) { safeArchive in
                do {
                    let entries = try await ShellEngine.shared.listZipEntries(safeArchivePath: safeArchive, timeout: .seconds(20))
                    guard !entries.isEmpty else { return nil }

                    if entries.contains("iTunesMetadata.plist"),
                       let plistData = await ShellEngine.shared.extractZipEntryData(
                           safeArchivePath: safeArchive,
                           entry: "iTunesMetadata.plist",
                           maxBytes: 8 * 1024 * 1024,
                           timeout: .seconds(20)
                       ),
                       let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
                       let rawUrl = (plist["softwareIcon57x57URL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !rawUrl.isEmpty {
                        let httpsUrl = rawUrl.hasPrefix("http://")
                            ? ("https://" + rawUrl.dropFirst("http://".count))
                            : rawUrl
                        if let imgData = await Self.fetchBytes(from: httpsUrl),
                           let rendered = Self.decodeDownscaleAndWriteToDisk(data: imgData, cacheDir: dir, key: cacheKey, isFavicon: false) {
                            await idx.insert(Self.hashedFilename(for: cacheKey))
                            return rendered
                        }
                    }

                    let iconCandidates = entries.filter { entry in
                        guard !entry.contains("..") else { return false }
                        let lower = entry.lowercased()
                        return lower == "itunesartwork" ||
                            (lower.hasPrefix("payload/") && lower.contains("appicon") && lower.hasSuffix(".png") && entry.split(separator: "/").count == 3)
                    }.sorted { a, b in
                        let scoreA = (a.contains("60x60@3x") || a.contains("76x76@2x") || a.lowercased() == "itunesartwork") ? 2 : (a.contains("@3x") ? 1 : 0)
                        let scoreB = (b.contains("60x60@3x") || b.contains("76x76@2x") || b.lowercased() == "itunesartwork") ? 2 : (b.contains("@3x") ? 1 : 0)
                        return scoreA > scoreB
                    }

                    for candidate in iconCandidates {
                        if let imgData = await ShellEngine.shared.extractZipEntryData(
                            safeArchivePath: safeArchive,
                            entry: candidate,
                            maxBytes: 16 * 1024 * 1024,
                            timeout: .seconds(20)
                        ),
                        let rendered = Self.decodeDownscaleAndWriteToDisk(data: imgData, cacheDir: dir, key: cacheKey, isFavicon: false) {
                            await idx.insert(Self.hashedFilename(for: cacheKey))
                            return rendered
                        }
                    }
                } catch {
                    return nil
                }
                return nil
            }
        }.value

        if let thumb {
            publishInMemory(thumb, for: cacheKey, generation: gen)
        }
    }

    private nonisolated static let brandDomainRules: [(match: String, domain: String)] = [
        ("сбер", "sberbank.ru"),
        ("т-банк", "tbank.ru"),
        ("т-бизнес", "tbank.ru"),
        ("тинькофф", "tbank.ru"),
        ("альфа", "alfabank.ru"),
        ("втб", "vtb.ru"),
        ("газпромбанк", "gazprombank.ru"),
        ("совкомбанк", "sovcombank.ru"),
        ("халва", "halvacard.ru"),
        ("псб", "psbank.ru"),
        ("промсвязь", "psbank.ru"),
        ("россельхоз", "rshb.ru"),
        ("почта банк", "pochtabank.ru"),
        ("мкб", "mkb.ru"),
        ("уралсиб", "uralsib.ru"),
        ("открытие", "open.ru"),
        ("райффайзен", "raiffeisen.ru"),
        ("мтс банк", "mtsbank.ru"),
        ("дом.рф", "domrfbank.ru"),
        ("ак барс", "akbars.ru"),
        ("санкт-петербург", "bspb.ru"),
        ("русский стандарт", "rsb.ru"),
        ("зенит", "zenit.ru"),
        ("новиком", "novikom.ru"),
        ("бкс", "bcs.ru"),
        ("точка", "tochka.com"),
        ("модульбанк", "modulbank.ru"),
        ("убрир", "ubrr.ru"),
        ("локо-банк", "lockobank.ru"),
        ("ренессанс", "rencredit.ru"),
        ("авангард", "avangard.ru"),
        ("синара", "sinara.ru"),
        ("абсолют", "absolutbank.ru"),
        ("примсоц", "pskb.com"),
        ("кубань кредит", "kk.bank"),
        ("ббр", "bbr.ru"),
        ("бланк", "blanc.ru"),
        ("хлынов", "bank-hlynov.ru"),
        ("металлинвест", "metallinvestbank.ru"),
        ("аверс", "aversbank.ru"),
        ("датабанк", "databank.ru"),
        ("ozon банк", "finance.ozon.ru"),
        ("2гис", "2gis.ru"),
        ("аэрофлот", "aeroflot.ru"),
        ("s7", "s7.ru"),
        ("победа", "pobeda.aero"),
        ("юmoney", "yoomoney.ru"),
        ("вконтакте", "vk.com"),
        ("вк ", "vk.com"),
        ("mail.ru", "mail.ru"),
        ("авито", "avito.ru"),
        ("госуслуги", "gosuslugi.ru"),
        ("самокат", "samokat.ru")
    ]

    internal nonisolated static func officialBrandDomain(name: String, keywords: String) -> String? {
        let haystack = (name + " " + keywords).lowercased()
        let tokens: Set<String> = Set(
            haystack.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        )
        for rule in brandDomainRules {
            let trimmed = rule.match.trimmingCharacters(in: .whitespaces)
            if trimmed.count <= 3 && !trimmed.contains(".") && !trimmed.contains("-") {
                if tokens.contains(trimmed) {
                    return rule.domain
                }
            } else if haystack.contains(rule.match) {
                return rule.domain
            }
        }
        return nil
    }
}
