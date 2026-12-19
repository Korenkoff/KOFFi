import Foundation
import WebKit

extension AppState {
    public func exportSafeDump(to url: URL) {
        let safeAccounts = accounts.map {
            DumpAccountEntry(id: $0.id, label: $0.label, email: $0.email, region: $0.region)
        }
        let safeHistory = signedRecords.map {
            DumpSignedRecord(
                appName: $0.appName,
                accountEmail: $0.accountEmail,
                isPaidDev: $0.isPaidDev,
                signedAt: $0.signedAt,
                expiresAt: $0.expiresAt
            )
        }
        let dump = KoffiConfigDump(
            settings: AppSettingsStore(
                anisetteServerURL: anisetteServerURL,
                installAfterDownload: installAfterDownload,
                lastCatalogSync: lastCatalogSync,
                activeAccountId: nil
            ),
            accounts: safeAccounts,
            catalog: catalog,
            signedHistory: safeHistory
        )

        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(dump)
            try data.write(to: url, options: .atomic)
            statusText = "Дамп сохранён: \(url.lastPathComponent)"
        } catch {
            statusText = "Не удалось сохранить дамп"
        }
    }

    public func importSafeDump(from url: URL, replaceExisting: Bool) {
        do {
            let maxDumpBytes: Int64 = 50 * 1024 * 1024
            if let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64),
               fileSize > maxDumpBytes {
                statusText = "Файл дампа слишком велик (макс. 50 МБ)"
                return
            }

            let data = try Data(contentsOf: url)
            guard data.count <= Int(maxDumpBytes) else {
                statusText = "Файл дампа слишком велик (макс. 50 МБ)"
                return
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let dump = try decoder.decode(KoffiConfigDump.self, from: data)

            let candidateAnisette = dump.settings.anisetteServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidateAnisette.contains(where: { $0.isNewline }),
               let parsedURL = URL(string: candidateAnisette),
               let scheme = parsedURL.scheme?.lowercased(),
               let host = parsedURL.host?.lowercased(), !host.isEmpty {
                let isLocalhost = (host == "localhost" || host == "127.0.0.1" || host == "::1")
                if scheme == "https" || (scheme == "http" && isLocalhost) {
                    anisetteServerURL = candidateAnisette
                }
            }
            installAfterDownload = dump.settings.installAfterDownload

            // Очищаем и дедуплицируем аккаунты из дампа
            var seenImportedEmails = Set<String>()
            var cleanDumpAccounts: [DumpAccountEntry] = []
            for rawEntry in dump.accounts {
                let email = rawEntry.email.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !email.isEmpty, !email.hasPrefix("-") else { continue }
                let lowEmail = email.lowercased()
                guard seenImportedEmails.insert(lowEmail).inserted else { continue }
                let label = rawEntry.label.trimmingCharacters(in: .whitespacesAndNewlines)
                let region = rawEntry.region.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                cleanDumpAccounts.append(DumpAccountEntry(
                    id: rawEntry.id,
                    label: label.isEmpty ? email : label,
                    email: email,
                    region: region.count == 2 ? region : "RU"
                ))
            }

            var idMap: [UUID: UUID] = [:]
            var addedAccounts = 0

            if replaceExisting {
                let existingByEmail = Dictionary(
                    accounts.map { ($0.email.lowercased(), $0) },
                    uniquingKeysWith: { first, second in first.hasStoredToken ? first : second }
                )
                let importedEmails = Set(cleanDumpAccounts.map { $0.email.lowercased() })
                for oldAcc in accounts where !importedEmails.contains(oldAcc.email.lowercased()) {
                    KeychainVault.shared.deleteAccountData(accountId: oldAcc.id)
                    WKWebsiteDataStore.remove(forIdentifier: oldAcc.id) { _ in }
                    accountLibraries.removeValue(forKey: oldAcc.id.uuidString)
                    let prefix = "\(oldAcc.id.uuidString)::"
                    ownershipCache = ownershipCache.filter { !$0.key.hasPrefix(prefix) }
                }

                var rebuilt: [AppleAccountProfile] = []
                for entry in cleanDumpAccounts {
                    if var existing = existingByEmail[entry.email.lowercased()] {
                        existing.label = entry.label
                        existing.region = entry.region
                        idMap[entry.id] = existing.id
                        rebuilt.append(existing)
                    } else {
                        let fresh = AppleAccountProfile(
                            id: entry.id, label: entry.label, email: entry.email, region: entry.region, hasStoredToken: false
                        )
                        idMap[entry.id] = fresh.id
                        rebuilt.append(fresh)
                        addedAccounts += 1
                    }
                }
                accounts = rebuilt
            } else {
                for entry in cleanDumpAccounts {
                    if let idx = accounts.firstIndex(where: { $0.email.lowercased() == entry.email.lowercased() }) {
                        idMap[entry.id] = accounts[idx].id
                    } else {
                        let fresh = AppleAccountProfile(
                            id: entry.id, label: entry.label, email: entry.email, region: entry.region, hasStoredToken: false
                        )
                        idMap[entry.id] = fresh.id
                        accounts.append(fresh)
                        addedAccounts += 1
                    }
                }
            }

            if activeAccountId == nil || !accounts.contains(where: { $0.id == activeAccountId }) {
                activeAccountId = accounts.first(where: { $0.hasStoredToken })?.id ?? accounts.first?.id
            }

            var seenAppIds = Set<String>()
            let remappedCatalog: [CatalogApp] = dump.catalog.compactMap { item in
                var copy = item
                copy.name = copy.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !copy.name.isEmpty else { return nil }
                if copy.id.isEmpty || !seenAppIds.insert(copy.id).inserted {
                    copy.id = UUID().uuidString
                    seenAppIds.insert(copy.id)
                }
                if let rawIcon = copy.iconUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !rawIcon.isEmpty {
                    if rawIcon.hasPrefix("https://") {
                        copy.iconUrl = rawIcon
                    } else if rawIcon.hasPrefix("http://") {
                        copy.iconUrl = "https://" + rawIcon.dropFirst("http://".count)
                    } else {
                        copy.iconUrl = nil
                    }
                } else {
                    copy.iconUrl = nil
                }
                var seenEdIds = Set<String>()
                copy.editions = copy.editions.compactMap { ed in
                    var e = ed
                    let cleanAid = e.appId.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanBid = e.bundleId.trimmingCharacters(in: .whitespacesAndNewlines)
                    e.appId = CatalogParser.isValidAppId(cleanAid) ? cleanAid : ""
                    e.bundleId = CatalogParser.isValidBundleId(cleanBid) ? cleanBid : ""
                    guard !e.appId.isEmpty || !e.bundleId.isEmpty else { return nil }
                    e.fileSizeBytes = max(0, e.fileSizeBytes)
                    if e.id.isEmpty || !seenEdIds.insert(e.id).inserted {
                        e.id = UUID().uuidString
                        seenEdIds.insert(e.id)
                    }
                    return e
                }
                guard !copy.editions.isEmpty else { return nil }
                if let pref = item.preferredAccountId {
                    let mapped = idMap[pref] ?? pref
                    copy.preferredAccountId = accounts.contains(where: { $0.id == mapped }) ? mapped : nil
                }
                return copy
            }

            var addedApps = 0
            if replaceExisting {
                catalog = remappedCatalog
                addedApps = remappedCatalog.count
            } else {
                for app in remappedCatalog {
                    if !catalog.contains(where: { $0.id == app.id || $0.name.lowercased() == app.name.lowercased() }) {
                        catalog.append(app)
                        addedApps += 1
                    }
                }
            }

            let importedHistory = dump.signedHistory.map {
                SignedAppRecord(
                    appName: $0.appName,
                    ipaPath: "",
                    accountEmail: $0.accountEmail,
                    isPaidDev: $0.isPaidDev,
                    signedAt: $0.signedAt,
                    expiresAt: $0.expiresAt
                )
            }
            if replaceExisting {
                signedRecords = importedHistory
            } else {
                for rec in importedHistory {
                    let exists = signedRecords.contains {
                        $0.appName == rec.appName &&
                        $0.accountEmail.lowercased() == rec.accountEmail.lowercased() &&
                        abs($0.signedAt.timeIntervalSince(rec.signedAt)) < 5
                    }
                    if !exists { signedRecords.append(rec) }
                }
            }

            saveSettings()
            saveAccounts()
            saveCatalog()
            saveSignedRecords()
            saveAccountLibraries()
            saveOwnershipCache()
            statusText = "Дамп загружен: +\(addedApps) прил., +\(addedAccounts) акк."
        } catch {
            statusText = "Не удалось прочитать файл дампа"
        }
    }
}
