import Foundation

final class AccountLibraryService: @unchecked Sendable {
    static let shared = AccountLibraryService()

    private let cacheLock = NSLock()
    private var lookupCache: [String: (name: String, bundle: String, art: String)] = [:]

    private struct RawPurchase {
        var adamId: String
        var title: String
        var bundleId: String
        var purchaseDate: String
        var iconUrl: String?
    }

    private func isNonAppDict(_ dict: [String: Any]) -> Bool {
        for flag in ["isInApp", "inApp", "isSubscription", "subscription", "isConsumable"] {
            if let num = dict[flag] as? NSNumber,
               CFGetTypeID(num) == CFBooleanGetTypeID(),
               num.boolValue {
                return true
            }
        }
        let typeKeys = ["itemType", "kind", "mediaType", "productType", "entityType", "pliType", "contentType", "type", "lineItemType"]
        for k in typeKeys {
            guard let raw = dict[k] as? String, !raw.isEmpty else { continue }
            let low = raw.lowercased()
            if low.contains("inapp") || low.contains("in-app") || low.contains("in_app")
                || low.contains("iap") || low.contains("subscription") || low.contains("song")
                || low.contains("music") || low.contains("album") || low.contains("movie")
                || low.contains("tvshow") || low.contains("episode") || low.contains("ebook")
                || low.contains("book") || low.contains("podcast") || low.contains("audiobook")
                || low.contains("tone") || low.contains("icloud") || low.contains("storage")
                || low.contains("gift") || low.contains("donation") {
                return true
            }
        }
        return false
    }

    private func parsePurchases(from root: Any) -> [RawPurchase] {
        var found: [String: RawPurchase] = [:]

        func stringVal(_ dict: [String: Any], keys: [String]) -> String {
            for k in keys {
                if let s = dict[k] as? String, !s.isEmpty { return s }
                if let n = dict[k] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
                    return String(n.int64Value)
                }
            }
            return ""
        }

        func walk(_ obj: Any, inheritedDate: String, depth: Int) {
            guard depth < 32 else { return }
            if let dict = obj as? [String: Any] {
                if isNonAppDict(dict) { return }

                let localDate = stringVal(dict, keys: ["purchaseDate", "formattedPurchaseDate", "purchaseDateFormatted", "invoiceDate", "date", "createdDate"])
                let effectiveDate = !localDate.isEmpty ? localDate : inheritedDate

                let adamId = stringVal(dict, keys: ["adamId", "salableAdamId", "sadamId", "itemId", "trackId", "appId", "contentId", "productId"])
                if adamId.count >= 6 && adamId.count <= 12 && adamId.allSatisfy(\.isNumber) {
                    let title = stringVal(dict, keys: ["localizedTitle", "title", "localizedContentName", "itemName", "trackName", "appName", "displayName", "name"])
                    let bundle = stringVal(dict, keys: ["bundleId", "bundleIdentifier", "softwareVersionBundleId"])
                    var art = stringVal(dict, keys: ["artworkUrl512", "artworkUrl100", "artworkUrl", "iconUrl", "imageUrl", "coverArtUrl"])
                    if art.isEmpty, let aw = dict["artwork"] as? [String: Any], let u = aw["url"] as? String {
                        art = u
                    }
                    if art.hasPrefix("//") { art = "https:" + art }
                    if art.hasPrefix("http://") { art = "https://" + art.dropFirst("http://".count) }
                    if art.contains("{w}") {
                        art = art.replacingOccurrences(of: "{w}", with: "256")
                            .replacingOccurrences(of: "{h}", with: "256")
                            .replacingOccurrences(of: "{f}", with: "png")
                    }

                    let existing = found[adamId]
                    found[adamId] = RawPurchase(
                        adamId: adamId,
                        title: !title.isEmpty ? title : (existing?.title ?? ""),
                        bundleId: !bundle.isEmpty ? bundle : (existing?.bundleId ?? ""),
                        purchaseDate: !effectiveDate.isEmpty ? effectiveDate : (existing?.purchaseDate ?? ""),
                        iconUrl: !art.isEmpty ? art : existing?.iconUrl
                    )
                }

                for (_, v) in dict {
                    if v is [String: Any] || v is [Any] {
                        walk(v, inheritedDate: effectiveDate, depth: depth + 1)
                    }
                }
            } else if let arr = obj as? [Any] {
                for item in arr { walk(item, inheritedDate: inheritedDate, depth: depth + 1) }
            }
        }

        walk(root, inheritedDate: "", depth: 0)
        return Array(found.values)
    }

    private func enrichWithItunesLookup(items: inout [RawPurchase], country: String) async {
        let missingIds = items.filter { $0.title.isEmpty || $0.bundleId.isEmpty || ($0.iconUrl ?? "").isEmpty }.map(\.adamId)
        guard !missingIds.isEmpty else { return }

        var lookupMap: [String: (name: String, bundle: String, art: String)] = cacheLock.withLock {
            var hits: [String: (name: String, bundle: String, art: String)] = [:]
            for id in missingIds {
                if let cached = lookupCache[id] { hits[id] = cached }
            }
            return hits
        }

        let uncachedIds = missingIds.filter { lookupMap[$0] == nil }
        for start in stride(from: 0, to: uncachedIds.count, by: 50) {
            let chunk = Array(uncachedIds[start..<min(start + 50, uncachedIds.count)])
            let regions = country == "us" ? ["us"] : [country, "us"]
            for reg in regions {
                let pending = chunk.filter { lookupMap[$0] == nil }
                if pending.isEmpty { break }
                guard let url = URL(string: "https://itunes.apple.com/lookup?id=\(pending.joined(separator: ","))&country=\(reg)"),
                      let (data, _) = try? await URLSession.shared.data(from: url),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let results = json["results"] as? [[String: Any]] else { continue }

                for r in results {
                    guard let tid = (r["trackId"] as? NSNumber)?.int64Value else { continue }
                    let idStr = String(tid)
                    let name = (r["trackName"] as? String) ?? ""
                    let bundle = (r["bundleId"] as? String) ?? ""
                    let art = (r["artworkUrl512"] as? String)
                        ?? (r["artworkUrl100"] as? String)?.replacingOccurrences(of: "100x100bb", with: "256x256bb")
                        ?? ""
                    lookupMap[idStr] = (name, bundle, art)
                }
            }
        }

        if !uncachedIds.isEmpty {
            cacheLock.withLock {
                for id in uncachedIds {
                    if let meta = lookupMap[id] { lookupCache[id] = meta }
                }
            }
        }

        for i in items.indices {
            if let meta = lookupMap[items[i].adamId] {
                if items[i].title.isEmpty && !meta.name.isEmpty { items[i].title = meta.name }
                if items[i].bundleId.isEmpty && !meta.bundle.isEmpty { items[i].bundleId = meta.bundle }
                if (items[i].iconUrl ?? "").isEmpty && !meta.art.isEmpty { items[i].iconUrl = meta.art }
            }
        }
    }

    func extractPurchasesFromCapturedJSON(
        _ rawText: String,
        account: AppleAccountProfile,
        catalog: [CatalogApp]
    ) async -> [AccountLibraryItem] {
        guard let data = rawText.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        var rawList = parsePurchases(from: parsed)
        guard !rawList.isEmpty else { return [] }

        await enrichWithItunesLookup(items: &rawList, country: account.region.lowercased())

        var catalogByAppId: [String: (app: CatalogApp, edition: AppEdition)] = [:]
        for app in catalog {
            for ed in app.editions where !ed.appId.isEmpty {
                catalogByAppId[ed.appId] = (app, ed)
            }
        }

        return rawList.compactMap { r in
            if let match = catalogByAppId[r.adamId] {
                return AccountLibraryItem(
                    name: !r.title.isEmpty ? r.title : match.app.name,
                    editionTitle: match.edition.title,
                    appId: r.adamId,
                    bundleId: !r.bundleId.isEmpty ? r.bundleId : match.edition.bundleId,
                    category: match.app.category,
                    catalogAppId: match.app.id,
                    versionsCount: 1,
                    checkedAt: Date(),
                    purchaseDate: r.purchaseDate,
                    iconUrl: r.iconUrl
                )
            } else {
                guard !r.title.isEmpty else { return nil }
                return AccountLibraryItem(
                    name: r.title,
                    editionTitle: "App Store",
                    appId: r.adamId,
                    bundleId: r.bundleId,
                    category: "Покупки",
                    catalogAppId: nil,
                    versionsCount: 1,
                    checkedAt: Date(),
                    purchaseDate: r.purchaseDate,
                    iconUrl: r.iconUrl
                )
            }
        }
    }
}
