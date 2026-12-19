import Foundation

extension AppState {
    internal func rebuildCategories() {
        var seen = Set<String>(["Все"])
        var ordered = ["Все"]
        let priority = ["Банки", "Банки РФ", "Сервисы", "Сервисы РФ", "Свои"]
        let allCats = Set(catalog.map(\.category))
        for p in priority where allCats.contains(p) && !seen.contains(p) {
            seen.insert(p)
            ordered.append(p)
        }
        for c in allCats.sorted() where !seen.contains(c) {
            seen.insert(c)
            ordered.append(c)
        }
        categories = ordered

        var idx: [String: String] = [:]
        idx.reserveCapacity(catalog.count)
        for app in catalog {
            var parts = [app.name, app.category, app.searchKeywords]
            for ed in app.editions {
                parts.append(ed.title)
                parts.append(ed.appId)
                parts.append(ed.bundleId)
            }
            idx[app.id] = parts.joined(separator: " ").lowercased()
        }
        catalogSearchIndex = idx
    }

    internal func rebuildAvailabilityIndices() {
        var byBundle: [String: (appId: String, meta: AvailabilityMeta)] = [:]
        byBundle.reserveCapacity(availabilityByAppId.count)
        for (aid, meta) in availabilityByAppId where !meta.bundleId.isEmpty {
            let key = meta.bundleId.lowercased()
            if let existing = byBundle[key] {
                if (!existing.meta.isAvailable && meta.isAvailable) || CatalogParser.isNewerVersion(meta.version, than: existing.meta.version) {
                    byBundle[key] = (aid, meta)
                }
            } else {
                byBundle[key] = (aid, meta)
            }
        }
        // Дополняем более свежими версиями из сохранённого каталога (если они новее кэша availability)
        for app in catalog {
            for ed in app.editions where !ed.bundleId.isEmpty && !ed.version.isEmpty {
                let key = ed.bundleId.lowercased()
                let candidateMeta = AvailabilityMeta(
                    isAvailable: ed.isAvailableInStore,
                    iconUrl: app.iconUrl,
                    version: ed.version,
                    bundleId: ed.bundleId,
                    fileSizeBytes: ed.fileSizeBytes,
                    minOS: ed.minOS
                )
                if let existing = byBundle[key] {
                    if CatalogParser.isNewerVersion(ed.version, than: existing.meta.version) {
                        byBundle[key] = (ed.appId.isEmpty ? existing.appId : ed.appId, candidateMeta)
                    }
                } else {
                    byBundle[key] = (ed.appId, candidateMeta)
                }
            }
        }
        availabilityByBundleId = byBundle
        rebuildDeviceUpdatesIndex()
    }

    internal func rebuildDeviceUpdatesIndex() {
        guard !deviceApps.isEmpty else {
            deviceUpdatesByBundleId = [:]
            return
        }
        var map: [String: DeviceAppUpdateInfo] = [:]
        map.reserveCapacity(deviceApps.count / 4)
        for app in deviceApps {
            if let upd = availableUpdate(for: app) {
                map[app.bundleId.lowercased()] = upd
            }
        }
        deviceUpdatesByBundleId = map
    }

    internal func rebuildOwnedCatalogAppIds() {
        var owned = Set<String>()
        for app in catalog {
            let effectiveAccId = app.preferredAccountId ?? activeAccountId
            if isAppOwnedInLibrary(app, accountId: effectiveAccId) {
                owned.insert(app.id)
            }
        }
        if ownedCatalogAppIds != owned {
            ownedCatalogAppIds = owned
        }
    }

    internal func rebuildDisplayedCatalog() {
        rebuildOwnedCatalogAppIds()
        displayedCatalog = filteredAndSortedCatalog(accountId: activeAccountId)
    }

    internal func loadBundledFile(_ filename: String) -> Data? {
        guard let resURL = Bundle.main.resourceURL else { return nil }
        let nested = resURL.appendingPathComponent("Catalog/\(filename)")
        if let data = try? Data(contentsOf: nested), !data.isEmpty { return data }
        let flat = resURL.appendingPathComponent(filename)
        if let data = try? Data(contentsOf: flat), !data.isEmpty { return data }
        return nil
    }

    internal func loadBundledCatalog() -> [CatalogApp] {
        let built = CatalogParser.buildAppsFromSources(
            catalogTxtData: loadBundledFile("catalog.txt"),
            appsListData: loadBundledFile("AppsList.txt"),
            availData: loadBundledFile("availability.json")
        )
        if !built.availability.isEmpty {
            availabilityByAppId = built.availability
            rebuildAvailabilityIndices()
        }
        return built.apps
    }

    public func resetCatalogToDefaults() {
        let bundled = loadBundledCatalog()
        catalog = bundled.isEmpty ? Self.defaultRuCatalog : bundled
        saveCatalog()
        statusText = "Каталог восстановлен (\(catalog.count) прил.)"
    }

    public func isAppOwnedInLibrary(_ app: CatalogApp, accountId: UUID?) -> Bool {
        guard let accountId else { return false }
        return app.editions.contains { ownershipState(accountId: accountId, edition: $0) == .owned }
    }

    public func filteredAndSortedCatalog(accountId: UUID?) -> [CatalogApp] {
        let q = storeSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = catalog.filter { app in
            if selectedStoreCategory != "Все" && app.category != selectedStoreCategory { return false }
            switch storeFilter {
            case .all: break
            case .inAppStore:
                if !app.hasAvailableEdition { return false }
            case .ownedInLibrary:
                let effectiveAccId = app.preferredAccountId ?? accountId
                if !isAppOwnedInLibrary(app, accountId: effectiveAccId) { return false }
            }
            if q.isEmpty { return true }
            if let blob = catalogSearchIndex[app.id] {
                return blob.contains(q)
            }
            return app.name.lowercased().contains(q)
        }

        switch storeSort {
        case .defaultOrder:
            return filtered
        case .nameAsc:
            return filtered.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .availableFirst:
            return filtered.sorted { a, b in
                if a.hasAvailableEdition != b.hasAvailableEdition { return a.hasAvailableEdition }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        case .newestFirst:
            return filtered.sorted { a, b in
                let da = a.latestAddedDate
                let db = b.latestAddedDate
                if da != db { return da > db }
                let maxA = a.editions.compactMap { Int64($0.appId) }.max() ?? 0
                let maxB = b.editions.compactMap { Int64($0.appId) }.max() ?? 0
                if maxA != maxB { return maxA > maxB }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        }
    }

    /// Мгновенная офлайн-проверка доступных обновлений для приложения на iPhone по availability.json.
    public func availableUpdate(for deviceApp: DeviceInstalledApp) -> DeviceAppUpdateInfo? {
        guard !deviceApp.version.isEmpty else { return nil }
        if !deviceApp.appId.isEmpty, let meta = availabilityByAppId[deviceApp.appId],
           !meta.version.isEmpty,
           CatalogParser.isNewerVersion(meta.version, than: deviceApp.version) {
            return DeviceAppUpdateInfo(latestVersion: meta.version, appId: deviceApp.appId)
        }
        if let entry = availabilityByBundleId[deviceApp.bundleId.lowercased()],
           !entry.meta.version.isEmpty,
           CatalogParser.isNewerVersion(entry.meta.version, than: deviceApp.version) {
            return DeviceAppUpdateInfo(latestVersion: entry.meta.version, appId: entry.appId)
        }
        return nil
    }

    internal func findCatalogAppId(forBundleId bundleId: String) -> String {
        let low = bundleId.lowercased()
        if let entry = availabilityByBundleId[low] {
            return entry.appId
        }
        for app in catalog {
            if let ed = app.editions.first(where: { $0.bundleId.lowercased() == low && !$0.appId.isEmpty }) {
                return ed.appId
            }
        }
        return ""
    }

    private func fetchURLDataWithMirrors(_ urlStrings: [String], label: String) async -> Data? {
        let userAgent = "KOFFi/\(Self.appVersion)"
        let maxBytes = 50 * 1024 * 1024
        for urlString in urlStrings {
            guard let url = URL(string: urlString), url.scheme?.lowercased() == "https" else { continue }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                if let http = resp as? HTTPURLResponse {
                    if (200...299).contains(http.statusCode), !data.isEmpty, data.count <= maxBytes {
                        return data
                    }
                    log("Сеть [\(label)] \(url.host ?? ""): HTTP \(http.statusCode)")
                }
            } catch {
                log("Сеть [\(label)] \(url.host ?? ""): \(error.localizedDescription)")
            }
        }

        for urlString in urlStrings.prefix(2) {
            guard let url = URL(string: urlString), url.scheme?.lowercased() == "https" else { continue }
            if let res = try? await ShellEngine.shared.run(
                "/usr/bin/curl",
                args: ["-fsSL", "--connect-timeout", "8", "--max-time", "18", "--max-filesize", "\(maxBytes)", "-A", userAgent, "--", urlString],
                timeout: .seconds(22)
            ), res.exitCode == 0, !res.stdout.isEmpty {
                return Data(res.stdout.utf8)
            }
        }
        return nil
    }

    public func syncAllCatalogs(silent: Bool = false) async {
        guard !isSyncingCatalog else { return }
        isSyncingCatalog = true
        if !silent { statusText = "Обновляем базу приложений..." }
        defer { isSyncingCatalog = false }

        async let catalogTxtTask: Data? = fetchURLDataWithMirrors(openCatalogURLs, label: "catalog.txt")
        async let appsListTask: Data? = fetchURLDataWithMirrors(openAppsListURLs, label: "AppsList.txt")
        async let availTask: Data? = fetchURLDataWithMirrors(openAvailabilityURLs, label: "availability.json")

        let (catalogTxtData, appsListData, availData) = await (catalogTxtTask, appsListTask, availTask)
        let effectiveAvailData = availData ?? loadBundledFile("availability.json")
        let built = await Task.detached(priority: .userInitiated) {
            CatalogParser.buildAppsFromSources(
                catalogTxtData: catalogTxtData,
                appsListData: appsListData,
                availData: effectiveAvailData
            )
        }.value
        var loadedApps = built.apps
        if !built.availability.isEmpty {
            availabilityByAppId = built.availability
            if let availData, !availData.isEmpty {
                writeRawDataAsync(availData, filename: "availability_cache.json")
            }
            rebuildAvailabilityIndices()
        }
        var usedOfflineBundle = false

        if loadedApps.isEmpty {
            let bundled = loadBundledCatalog()
            if !bundled.isEmpty {
                loadedApps = bundled
                usedOfflineBundle = true
            } else {
                if !silent { statusText = "Не удалось загрузить базу — проверьте интернет (см. журнал)" }
                return
            }
        }

        let localPrefs = Dictionary(
            catalog.compactMap { app -> (String, UUID)? in
                guard let pref = app.preferredAccountId else { return nil }
                return (app.id, pref)
            },
            uniquingKeysWith: { first, _ in first }
        )
        let localCustom = catalog.filter { $0.category == "Свои" }

        var merged = loadedApps
        for userApp in localCustom {
            if !merged.contains(where: { $0.id == userApp.id }) {
                merged.insert(userApp, at: 0)
            }
        }

        for i in merged.indices {
            if merged[i].preferredAccountId == nil, let pref = localPrefs[merged[i].id] {
                merged[i].preferredAccountId = pref
            }
        }

        catalog = merged
        if !usedOfflineBundle { lastCatalogSync = Date() }
        saveCatalog()
        saveSettings()
        if !silent {
            IconManager.shared.resetFailedLookups()
        }

        let liveCount = merged.filter(\.hasAvailableEdition).count
        if !silent {
            if usedOfflineBundle {
                statusText = "Офлайн-база: \(merged.count) прил. (нет связи с сервером)"
            } else {
                statusText = liveCount > 0
                    ? "База обновлена: \(merged.count) прил. (\(liveCount) в App Store)"
                    : "База обновлена: \(merged.count) прил."
            }
        }
    }

    public func searchAppStore(query: String) async {
        searchGeneration += 1
        let myGen = searchGeneration

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            searchResults = []
            isSearchingStore = false
            return
        }

        let region = accounts.first(where: { $0.id == activeAccountId })?.region.lowercased() ?? "ru"
        let country = region.count == 2 ? region : "ru"
        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://itunes.apple.com/search?term=\(encoded)&country=\(country)&entity=software&limit=12")
        else { return }

        isSearchingStore = true
        defer {
            if searchGeneration == myGen {
                isSearchingStore = false
            }
        }

        do {
            let req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
            let (data, _) = try await URLSession.shared.data(for: req)
            guard searchGeneration == myGen else { return }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]] else {
                searchResults = []
                return
            }

            var parsed: [AppStoreSearchResult] = []
            for item in results {
                guard let trackId = (item["trackId"] as? NSNumber)?.int64Value,
                      let name = item["trackName"] as? String else { continue }
                let bundle = (item["bundleId"] as? String) ?? ""
                let dev = (item["sellerName"] as? String) ?? ""
                let ver = (item["version"] as? String) ?? ""
                let genre = (item["primaryGenreName"] as? String) ?? "Приложение"
                let rawArt = (item["artworkUrl512"] as? String)
                    ?? (item["artworkUrl100"] as? String)?.replacingOccurrences(of: "100x100bb", with: "256x256bb")
                    ?? (item["artworkUrl60"] as? String) ?? ""
                parsed.append(AppStoreSearchResult(
                    id: String(trackId),
                    name: name,
                    bundleId: bundle,
                    developer: dev,
                    version: ver,
                    genre: genre,
                    artworkURL: URL(string: rawArt)
                ))
            }
            if searchGeneration == myGen {
                searchResults = parsed
            }
        } catch {
            if searchGeneration == myGen {
                log("Ошибка поиска App Store: \(error.localizedDescription)")
            }
        }
    }
}
