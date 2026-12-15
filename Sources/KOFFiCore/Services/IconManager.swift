import Foundation
import AppKit
import CryptoKit
import Observation

/// Персональный наблюдаемый слот для одной иконки — обновление слота перерисовывает ТОЛЬКО одну карточку,
/// не затрагивая остальные видимые строки списка.
@MainActor
@Observable
public final class IconSlot {
    public var image: NSImage?
}

@MainActor
@Observable
public final class IconManager {
    public static let shared = IconManager()

    public private(set) var cacheGeneration: Int = 0

    @ObservationIgnored private let memoryCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 260
        c.totalCostLimit = 32 * 1024 * 1024 // 32 МБ
        return c
    }()
    @ObservationIgnored private var slots: [String: IconSlot] = [:]
    @ObservationIgnored private var populatedSlotOrder: [String] = []
    @ObservationIgnored private let maxPopulatedSlots = 260
    @ObservationIgnored private var inFlight: Set<String> = []
    @ObservationIgnored private var attemptedKeys: Set<String> = []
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

    private init() {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let dir = base.appendingPathComponent("KOFFi/IconCacheV2", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.cacheDir = dir
    }

    public func slot(for key: String) -> IconSlot {
        if let existing = slots[key] {
            if existing.image == nil, let cached = memoryCache.object(forKey: key as NSString) {
                existing.image = cached
            }
            return existing
        }
        let s = IconSlot()
        if let cached = memoryCache.object(forKey: key as NSString) {
            s.image = cached
        }
        slots[key] = s
        if slots.count > 900 {
            // Мягкая подрезка пустых/вытесненных слотов
            slots = slots.filter { $0.value.image != nil || inFlight.contains($0.key) }
        }
        return s
    }

    private nonisolated static func fileURL(in cacheDir: URL, for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return cacheDir.appendingPathComponent("\(hex).png")
    }

    private func fileURL(for key: String) -> URL {
        Self.fileURL(in: cacheDir, for: key)
    }

    public func resetFailedLookups() {
        attemptedKeys.removeAll()
        cacheGeneration += 1
    }

    public func clearCache() {
        pendingApps.removeAll()
        pendingOrder.removeAll()
        pendingIdentifiers.removeAll()
        pendingIdentifierOrder.removeAll()
        memoryCache.removeAllObjects()
        for slot in slots.values { slot.image = nil }
        slots.removeAll()
        populatedSlotOrder.removeAll()
        attemptedKeys.removeAll()
        inFlight.removeAll()
        cacheGeneration += 1
        let dir = cacheDir
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    public func loadIfNeeded(for app: CatalogApp) {
        if let cached = memoryCache.object(forKey: app.id as NSString) {
            publishInMemory(cached, for: app.id, generation: cacheGeneration)
            return
        }
        if inFlight.contains(app.id) || attemptedKeys.contains(app.id) || pendingApps[app.id] != nil {
            return
        }

        let dir = cacheDir
        let key = app.id
        let gen = cacheGeneration
        inFlight.insert(key)
        Task { [weak self] in
            let diskImg = await Self.loadDiskImageOffMain(in: dir, for: key)
            guard let self, self.cacheGeneration == gen else { return }
            if let diskImg {
                self.inFlight.remove(key)
                self.publishInMemory(diskImg, for: key, generation: gen)
                return
            }
            self.inFlight.remove(key)
            self.pendingApps[key] = app
            self.pendingOrder.append(key)
            self.ensureQueueRunning()
        }
    }

    public func loadIfNeededForLocalIPA(_ file: LocalIPAFile) {
        let key = file.iconCacheKey
        if let cached = memoryCache.object(forKey: key as NSString) {
            publishInMemory(cached, for: key, generation: cacheGeneration)
            return
        }
        if inFlight.contains(key) || attemptedKeys.contains(key) {
            return
        }
        let dir = cacheDir
        let ipaPath = file.path
        let gen = cacheGeneration
        inFlight.insert(key)
        Task { [weak self] in
            guard let self else { return }
            defer {
                if self.cacheGeneration == gen {
                    self.inFlight.remove(key)
                    self.attemptedKeys.insert(key)
                }
            }
            if let diskImg = await Self.loadDiskImageOffMain(in: dir, for: key) {
                self.publishInMemory(diskImg, for: key, generation: gen)
                return
            }
            guard self.cacheGeneration == gen else { return }
            await self.extractAndCacheIcon(fromIPA: ipaPath, cacheKey: key)
        }
    }

    /// Батчевая подгрузка иконок для «Мой iPhone» и «Библиотека аккаунта» (без сотен параллельных запросов).
    public func loadIfNeededForIdentifier(cacheKey: String, appId: String, bundleId: String, name: String, iconUrl: String? = nil) {
        if let cached = memoryCache.object(forKey: cacheKey as NSString) {
            publishInMemory(cached, for: cacheKey, generation: cacheGeneration)
            return
        }
        if inFlight.contains(cacheKey) || attemptedKeys.contains(cacheKey) || pendingIdentifiers[cacheKey] != nil {
            return
        }

        let dir = cacheDir
        let gen = cacheGeneration
        inFlight.insert(cacheKey)
        Task { [weak self] in
            let diskImg = await Self.loadDiskImageOffMain(in: dir, for: cacheKey)
            guard let self, self.cacheGeneration == gen else { return }
            self.inFlight.remove(cacheKey)
            if let diskImg {
                self.publishInMemory(diskImg, for: cacheKey, generation: gen)
                return
            }
            self.pendingIdentifiers[cacheKey] = IdentifierRequest(
                cacheKey: cacheKey,
                appId: appId,
                bundleId: bundleId,
                name: name,
                iconUrl: iconUrl
            )
            self.pendingIdentifierOrder.append(cacheKey)
            self.ensureIdentifierQueueRunning()
        }
    }

    private func ensureIdentifierQueueRunning() {
        guard !isProcessingIdentifierQueue else { return }
        isProcessingIdentifierQueue = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isProcessingIdentifierQueue = false }
            while !self.pendingIdentifierOrder.isEmpty {
                try? await Task.sleep(for: .milliseconds(80))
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
                inFlight.insert(key)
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
        for start in stride(from: 0, to: batch.count, by: 4) {
            let slice = Array(batch[start..<min(start + 4, batch.count)])
            await withTaskGroup(of: (String, NSImage?).self) { group in
                for req in slice {
                    let direct = directURLs[req.cacheKey] ?? (!req.appId.isEmpty ? artByAppId[req.appId] : nil)
                    group.addTask {
                        if let url = direct, let img = await Self.downloadImage(from: url) {
                            let thumb = Self.downscaleAndWriteToDisk(img, cacheDir: dir, key: req.cacheKey, isFavicon: false)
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
                                    if let artUrl, let img = await Self.downloadImage(from: artUrl) {
                                        let thumb = Self.downscaleAndWriteToDisk(img, cacheDir: dir, key: req.cacheKey, isFavicon: false)
                                        return (req.cacheKey, thumb)
                                    }
                                }
                            }
                        }
                        if let domain = Self.officialBrandDomain(name: req.name, keywords: req.bundleId) {
                            for u in [
                                "https://favicon.yandex.net/favicon/v2/https://\(domain)?size=120&stub=1",
                                "https://www.google.com/s2/favicons?domain=\(domain)&sz=128"
                            ] {
                                if let img = await Self.downloadImage(from: u) {
                                    let thumb = Self.downscaleAndWriteToDisk(img, cacheDir: dir, key: req.cacheKey, isFavicon: true)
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
            inFlight.remove(req.cacheKey)
            attemptedKeys.insert(req.cacheKey)
        }
    }

    private func ensureQueueRunning() {
        guard !isProcessingQueue else { return }
        isProcessingQueue = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isProcessingQueue = false }
            while !self.pendingOrder.isEmpty {
                try? await Task.sleep(for: .milliseconds(100))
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
                inFlight.insert(app.id)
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
                        "https://favicon.yandex.net/favicon/v2/https://\(domain)?size=120&stub=1",
                        "https://www.google.com/s2/favicons?domain=\(domain)&sz=128"
                    ],
                    isBrandFavicon: true
                ))
            }
        }

        let dir = cacheDir
        var resolvedIds = Set<String>()
        for start in stride(from: 0, to: jobs.count, by: 6) {
            let slice = Array(jobs[start..<min(start + 6, jobs.count)])
            await withTaskGroup(of: (String, NSImage?).self) { group in
                for job in slice {
                    group.addTask {
                        for u in job.urls {
                            if let img = await Self.downloadImage(from: u) {
                                let thumb = Self.downscaleAndWriteToDisk(img, cacheDir: dir, key: job.appId, isFavicon: job.isBrandFavicon)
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
            inFlight.remove(app.id)
            if resolvedIds.contains(app.id) || lookupSucceeded {
                attemptedKeys.insert(app.id)
            }
        }
    }

    private func publishInMemory(_ image: NSImage, for key: String, generation: Int? = nil) {
        if let generation, generation != cacheGeneration { return }
        let cost = Int(image.size.width * image.size.height * 4)
        memoryCache.setObject(image, forKey: key as NSString, cost: max(1024, cost))
        slot(for: key).image = image

        if let idx = populatedSlotOrder.firstIndex(of: key) {
            populatedSlotOrder.remove(at: idx)
        }
        populatedSlotOrder.append(key)

        // Ограничиваем число сильных ссылок на NSImage в слотах (LRU) синхронно с NSCache.
        // Вытесненные слоты мгновенно подхватят PNG из IconCacheV2 на диске при обратной прокрутке.
        while populatedSlotOrder.count > maxPopulatedSlots {
            let evictedKey = populatedSlotOrder.removeFirst()
            if evictedKey != key {
                slots[evictedKey]?.image = nil
                attemptedKeys.remove(evictedKey)
            }
        }
    }

    private nonisolated static func loadDiskImageOffMain(in cacheDir: URL, for key: String) async -> NSImage? {
        let url = fileURL(in: cacheDir, for: key)
        return await Task.detached(priority: .utility) {
            guard let img = NSImage(contentsOf: url), img.isValid, img.size.width >= 16 else { return nil }
            return img
        }.value
    }

    private nonisolated static func downscaleAndWriteToDisk(
        _ image: NSImage,
        cacheDir: URL,
        key: String,
        isFavicon: Bool
    ) -> NSImage {
        let processed = isFavicon ? compositeFaviconOnWhite(image) : image
        let (thumb, png) = downscaledIcon(processed, maxSide: 128)
        if let png {
            let dest = fileURL(in: cacheDir, for: key)
            try? png.write(to: dest, options: .atomic)
        }
        return thumb
    }

    private nonisolated static func compositeFaviconOnWhite(_ image: NSImage) -> NSImage {
        let size = 256
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: size,
            pixelsHigh: size,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return image }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: size, height: size).fill()

        let pad: CGFloat = 26
        let maxSide = CGFloat(size) - pad * 2
        let srcW = max(1, image.size.width)
        let srcH = max(1, image.size.height)
        let scale = min(maxSide / srcW, maxSide / srcH)
        let drawW = srcW * scale
        let drawH = srcH * scale
        let drawRect = NSRect(
            x: (CGFloat(size) - drawW) / 2.0,
            y: (CGFloat(size) - drawH) / 2.0,
            width: drawW,
            height: drawH
        )
        image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)

        let out = NSImage(size: NSSize(width: size, height: size))
        out.addRepresentation(rep)
        return out
    }

    private nonisolated static func downscaledIcon(_ image: NSImage, maxSide: Int = 128) -> (NSImage, Data?) {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: maxSide,
            pixelsHigh: maxSide,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep else {
            let png = image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
            return (image, png)
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: maxSide, height: maxSide), from: .zero, operation: .copy, fraction: 1.0)
        let out = NSImage(size: NSSize(width: maxSide, height: maxSide))
        out.addRepresentation(rep)
        return (out, rep.representation(using: .png, properties: [:]))
    }

    private nonisolated static func fetchBytes(from urlString: String) async -> Data? {
        guard let url = URL(string: urlString), url.scheme == "https" else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)", forHTTPHeaderField: "User-Agent")

        var shouldFallbackToCurl = true
        if let (data, resp) = try? await URLSession.shared.data(for: req),
           let http = resp as? HTTPURLResponse {
            if (200...299).contains(http.statusCode), !data.isEmpty {
                return data
            }
            if (400...499).contains(http.statusCode) && http.statusCode != 429 {
                shouldFallbackToCurl = false
            }
        }

        guard shouldFallbackToCurl else { return nil }

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("koffi_dl_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        if let res = try? await ShellEngine.shared.run(
            "/usr/bin/curl",
            args: ["-fsSL", "--connect-timeout", "6", "--max-time", "12", "-A", "Mozilla/5.0", "-o", tmp.path, urlString],
            timeout: .seconds(15)
        ), res.exitCode == 0,
           let data = try? Data(contentsOf: tmp),
           !data.isEmpty {
            return data
        }
        return nil
    }

    private nonisolated static func downloadImage(from urlString: String) async -> NSImage? {
        guard let data = await fetchBytes(from: urlString), data.count > 250 else { return nil }
        guard let img = NSImage(data: data), img.isValid, img.size.width >= 24, img.size.height >= 24 else {
            return nil
        }
        return img
    }

    public func extractAndCacheIcon(fromIPA ipaPath: String, cacheKey: String) async {
        let dir = cacheDir
        let thumb: NSImage? = await Task.detached(priority: .utility) {
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("koffi_icon_\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: tmp) }

            do {
                try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
                let list = try await ShellEngine.shared.run("/usr/bin/unzip", args: ["-Z1", ipaPath], timeout: .seconds(20))
                let entries = list.stdout.split(separator: "\n").map(String.init)

                if entries.contains("iTunesMetadata.plist") {
                    _ = try? await ShellEngine.shared.run("/usr/bin/unzip", args: ["-qq", "-o", ipaPath, "iTunesMetadata.plist", "-d", tmp.path], timeout: .seconds(20))
                    let plistURL = tmp.appendingPathComponent("iTunesMetadata.plist")
                    if let plistData = try? Data(contentsOf: plistURL),
                       let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
                       let rawUrl = (plist["softwareIcon57x57URL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !rawUrl.isEmpty {
                        let httpsUrl = rawUrl.replacingOccurrences(of: "http://", with: "https://")
                        if let img = await Self.downloadImage(from: httpsUrl) {
                            return Self.downscaleAndWriteToDisk(img, cacheDir: dir, key: cacheKey, isFavicon: false)
                        }
                    }
                }

                let iconCandidates = entries.filter { entry in
                    let lower = entry.lowercased()
                    return lower == "itunesartwork" ||
                        (lower.hasPrefix("payload/") && lower.contains("appicon") && lower.hasSuffix(".png") && entry.split(separator: "/").count == 3)
                }.sorted { a, b in
                    let scoreA = (a.contains("60x60@3x") || a.contains("76x76@2x") || a.lowercased() == "itunesartwork") ? 2 : (a.contains("@3x") ? 1 : 0)
                    let scoreB = (b.contains("60x60@3x") || b.contains("76x76@2x") || b.lowercased() == "itunesartwork") ? 2 : (b.contains("@3x") ? 1 : 0)
                    return scoreA > scoreB
                }

                for candidate in iconCandidates {
                    let escaped = ShellEngine.shared.escapeUnzipPattern(candidate)
                    _ = try? await ShellEngine.shared.run("/usr/bin/unzip", args: ["-qq", "-o", ipaPath, escaped, "-d", tmp.path], timeout: .seconds(20))
                    let extracted = tmp.appendingPathComponent(candidate)
                    if let img = NSImage(contentsOf: extracted), img.size.width >= 40 {
                        return Self.downscaleAndWriteToDisk(img, cacheDir: dir, key: cacheKey, isFavicon: false)
                    }
                }
            } catch {
                return nil
            }
            return nil
        }.value

        if let thumb {
            publishInMemory(thumb, for: cacheKey)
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

    private nonisolated static func officialBrandDomain(name: String, keywords: String) -> String? {
        let haystack = (name + " " + keywords).lowercased()
        for rule in brandDomainRules {
            if haystack.contains(rule.match) {
                return rule.domain
            }
        }
        return nil
    }
}
