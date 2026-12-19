import Foundation

public struct AvailabilityMeta: Equatable, Sendable {
    public var isAvailable: Bool
    public var iconUrl: String?
    public var version: String
    public var bundleId: String
    public var fileSizeBytes: Int64
    public var minOS: String

    public init(
        isAvailable: Bool,
        iconUrl: String? = nil,
        version: String = "",
        bundleId: String = "",
        fileSizeBytes: Int64 = 0,
        minOS: String = ""
    ) {
        self.isAvailable = isAvailable
        self.iconUrl = iconUrl
        self.version = version
        self.bundleId = bundleId
        self.fileSizeBytes = fileSizeBytes
        self.minOS = minOS
    }
}

public enum CatalogParser {
    public static func parseAvailabilityJSON(_ data: Data) -> [String: AvailabilityMeta] {
        var result: [String: AvailabilityMeta] = [:]
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return result }

        func boolValue(_ v: Any?) -> Bool? {
            guard let num = v as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() else { return nil }
            return num.boolValue
        }

        func isTruthyValue(_ v: Any) -> Bool {
            if let b = boolValue(v) { return b }
            if let s = v as? String {
                return ["ok", "available", "live", "true", "yes", "online", "active"].contains(s.lowercased())
            }
            if let dict = v as? [String: Any] {
                if let st = boolValue(dict["st"]) {
                    return st
                }
                for (dk, dv) in dict {
                    let dl = dk.lowercased()
                    if dl.contains("del") || dl.contains("unavail") || dl.contains("dead") || dl.contains("error") { continue }
                    if ["st", "available", "ok", "alive", "instore", "live", "status", "ru", "us", "found"].contains(dl), isTruthyValue(dv) {
                        return true
                    }
                }
            }
            return false
        }

        func stringField(_ dict: [String: Any], keys: [String]) -> String {
            for k in keys {
                if let s = dict[k] as? String, !s.isEmpty { return s }
                if let n = dict[k] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
                    return n.stringValue
                }
            }
            return ""
        }

        func parseMeta(for value: Any) -> AvailabilityMeta {
            let live = isTruthyValue(value)
            guard let dict = value as? [String: Any] else {
                return AvailabilityMeta(isAvailable: live)
            }
            var icon = stringField(dict, keys: ["i", "icon", "artworkUrl"])
            if icon.hasPrefix("http://") {
                icon = "https://" + icon.dropFirst("http://".count)
            }
            let version = stringField(dict, keys: ["v", "version"])
            let bundleId = stringField(dict, keys: ["b", "bundleId"])
            let minOS = stringField(dict, keys: ["m", "minOS", "minimumOsVersion"])
            let size: Int64 = (dict["s"] as? NSNumber)?.int64Value
                ?? (dict["size"] as? NSNumber)?.int64Value ?? 0

            return AvailabilityMeta(
                isAvailable: live,
                iconUrl: icon.isEmpty ? nil : icon,
                version: version,
                bundleId: bundleId,
                fileSizeBytes: max(0, size),
                minOS: minOS
            )
        }

        func inspect(_ obj: Any, depth: Int) {
            guard depth < 32 else { return }
            if let arr = obj as? [Any] {
                for item in arr {
                    if let s = item as? String, s.count >= 6, s.allSatisfy(\.isNumber) {
                        result[s] = AvailabilityMeta(isAvailable: true)
                    } else if let d = item as? [String: Any] {
                        inspect(d, depth: depth + 1)
                    }
                }
            } else if let dict = obj as? [String: Any] {
                for (k, v) in dict {
                    let kl = k.lowercased()
                    if kl.contains("deleted") || kl.contains("removed") || kl.contains("unavailable") || kl.contains("dead") { continue }
                    if k.count >= 6 && k.allSatisfy(\.isNumber) {
                        let meta = parseMeta(for: v)
                        if meta.isAvailable || meta.iconUrl != nil || !meta.version.isEmpty || !meta.bundleId.isEmpty {
                            result[k] = meta
                        }
                    } else if v is [String: Any] || v is [Any] {
                        inspect(v, depth: depth + 1)
                    }
                }
            }
        }

        inspect(root, depth: 0)
        return result
    }

    public static func applyAvailabilityMeta(_ metaMap: [String: AvailabilityMeta], to apps: inout [CatalogApp]) {
        guard !metaMap.isEmpty else { return }
        for i in apps.indices {
            for j in apps[i].editions.indices {
                let aid = apps[i].editions[j].appId
                if !aid.isEmpty, let meta = metaMap[aid] {
                    apps[i].editions[j].isAvailableInStore = meta.isAvailable
                    if !meta.version.isEmpty {
                        apps[i].editions[j].version = meta.version
                    }
                    if !meta.bundleId.isEmpty {
                        apps[i].editions[j].bundleId = meta.bundleId
                    }
                    if meta.fileSizeBytes > 0 {
                        apps[i].editions[j].fileSizeBytes = meta.fileSizeBytes
                    }
                    if !meta.minOS.isEmpty {
                        apps[i].editions[j].minOS = meta.minOS
                    }
                } else {
                    apps[i].editions[j].isAvailableInStore = false
                }
            }
            apps[i].editions.sort { a, b in
                if a.isAvailableInStore != b.isAvailableInStore { return a.isAvailableInStore }
                return (Int64(a.appId) ?? 0) > (Int64(b.appId) ?? 0)
            }
            if (apps[i].iconUrl ?? "").isEmpty {
                for ed in apps[i].editions {
                    if let url = metaMap[ed.appId]?.iconUrl, !url.isEmpty {
                        apps[i].iconUrl = url
                        break
                    }
                }
            }
        }
    }

    public static func parseOpenCatalogText(_ text: String, defaultCategory: String) -> [CatalogApp] {
        var currentCategory = defaultCategory
        var brandOrder: [String] = []
        var brandMap: [String: CatalogApp] = [:]

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("##") {
                let cat = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
                if !cat.isEmpty { currentCategory = cat }
                continue
            }
            if line.hasPrefix("#") { continue }

            let pipeParts = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            let leftPart = String(pipeParts[0]).trimmingCharacters(in: .whitespaces)
            var keywords = ""
            var addedDate = ""
            if pipeParts.count >= 3 {
                keywords = String(pipeParts[1]).trimmingCharacters(in: .whitespaces)
                addedDate = String(pipeParts[2]).trimmingCharacters(in: .whitespaces)
            } else if pipeParts.count == 2 {
                let second = String(pipeParts[1]).trimmingCharacters(in: .whitespaces)
                if second.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil {
                    addedDate = second
                } else {
                    keywords = second
                }
            }

            guard let colonIdx = leftPart.lastIndex(of: ":") else { continue }
            let rawName = String(leftPart[..<colonIdx]).trimmingCharacters(in: .whitespaces)
            let rawId = String(leftPart[leftPart.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
            guard !rawName.isEmpty, !rawId.isEmpty else { continue }

            let isNumeric = rawId.allSatisfy(\.isNumber)
            let appId = isNumeric ? rawId : ""
            let bundleId = isNumeric ? "" : rawId

            var brandName = rawName
            var editionTitle = "Основная версия"
            if rawName.hasSuffix(")"), let openIdx = rawName.lastIndex(of: "("), openIdx > rawName.startIndex {
                let inside = String(rawName[rawName.index(after: openIdx)..<rawName.index(before: rawName.endIndex)])
                    .trimmingCharacters(in: .whitespaces)
                let before = String(rawName[..<openIdx]).trimmingCharacters(in: .whitespaces)
                if !before.isEmpty && !inside.isEmpty {
                    brandName = before
                    editionTitle = inside
                }
            }

            let key = brandName.lowercased()
            let safeEdSlug = editionTitle
                .lowercased()
                .replacingOccurrences(of: "[^a-zа-яё0-9]+", with: "_", options: .regularExpression)
            let edition = AppEdition(
                id: "ed_\(rawId)_\(safeEdSlug)",
                title: editionTitle,
                appId: appId,
                bundleId: bundleId,
                addedDate: addedDate
            )

            if var existing = brandMap[key] {
                if !existing.editions.contains(where: { $0.appId == appId && $0.bundleId == bundleId }) {
                    existing.editions.append(edition)
                }
                if !keywords.isEmpty && !existing.searchKeywords.lowercased().contains(keywords.lowercased()) {
                    existing.searchKeywords = existing.searchKeywords.isEmpty ? keywords : "\(existing.searchKeywords), \(keywords)"
                }
                brandMap[key] = existing
            } else {
                let slug = "open_" + key.replacingOccurrences(of: "[^a-zа-яё0-9]+", with: "_", options: .regularExpression)
                let app = CatalogApp(
                    id: slug,
                    name: brandName,
                    category: currentCategory,
                    editions: [edition],
                    searchKeywords: keywords
                )
                brandOrder.append(key)
                brandMap[key] = app
            }
        }

        return brandOrder.compactMap { brandMap[$0] }
    }

    public static func buildAppsFromSources(
        catalogTxtData: Data?,
        appsListData: Data?,
        availData: Data?
    ) -> (apps: [CatalogApp], availability: [String: AvailabilityMeta]) {
        let availMap = availData.map { parseAvailabilityJSON($0) } ?? [:]

        var openApps: [CatalogApp] = []
        if let catalogTxtData, let txt = String(data: catalogTxtData, encoding: .utf8) {
            openApps = parseOpenCatalogText(txt, defaultCategory: "Банки РФ")
        }

        if let appsListData, let txt = String(data: appsListData, encoding: .utf8) {
            let extra = parseOpenCatalogText(txt, defaultCategory: "Популярные")
            var existingAppIds = Set(openApps.flatMap { $0.editions.map(\.appId) }.filter { !$0.isEmpty })
            var nameIndex: [String: Int] = [:]
            for (idx, a) in openApps.enumerated() { nameIndex[a.name.lowercased()] = idx }

            for item in extra {
                let newEditions = item.editions.filter { !$0.appId.isEmpty && !existingAppIds.contains($0.appId) }
                guard !newEditions.isEmpty else { continue }
                for ed in newEditions { existingAppIds.insert(ed.appId) }

                if let idx = nameIndex[item.name.lowercased()] {
                    openApps[idx].editions.append(contentsOf: newEditions)
                } else {
                    var copy = item
                    copy.editions = newEditions
                    nameIndex[copy.name.lowercased()] = openApps.count
                    openApps.append(copy)
                }
            }
        }

        applyAvailabilityMeta(availMap, to: &openApps)
        if availMap.isEmpty {
            for i in openApps.indices {
                openApps[i].editions.sort { (Int64($0.appId) ?? 0) > (Int64($1.appId) ?? 0) }
            }
        }

        return (openApps, availMap)
    }

    /// Сравнение версий вида "15.4.1", "v15.10.0": возвращает true, если latest строго новее current.
    public static func isNewerVersion(_ latest: String, than current: String) -> Bool {
        let a = latest.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "v" || $0 == "V" })
        let b = current.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "v" || $0 == "V" })
        guard !a.isEmpty, !b.isEmpty, a != b else { return false }

        let partsA = a.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let partsB = b.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let maxCount = max(partsA.count, partsB.count)
        for i in 0..<maxCount {
            let va = i < partsA.count ? partsA[i] : 0
            let vb = i < partsB.count ? partsB[i] : 0
            if va != vb { return va > vb }
        }
        return false
    }

    public static func isValidDeviceUDID(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.hasPrefix("-"), s.count >= 8, s.count <= 64 else { return false }
        return s.range(of: #"^[A-Za-z0-9-]+$"#, options: .regularExpression) != nil
    }

    public static func isValidAppId(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.count >= 5 && s.count <= 15 && s.allSatisfy(\.isNumber)
    }

    public static func isValidBundleId(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.hasPrefix("-"), s.count <= 200 else { return false }
        return s.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil
    }

    public static func parseManualIdentifier(_ raw: String) -> (appId: String, bundleId: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let range = trimmed.range(of: #"id(\d{5,15})"#, options: .regularExpression) {
            let appId = String(trimmed[range].dropFirst(2))
            if isValidAppId(appId) { return (appId, "") }
        }
        if isValidAppId(trimmed) { return (trimmed, "") }
        if !trimmed.contains("://"), !trimmed.contains("/"), isValidBundleId(trimmed) {
            return ("", trimmed)
        }
        return nil
    }
}
