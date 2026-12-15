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
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let dump = try decoder.decode(KoffiConfigDump.self, from: data)

            let candidateAnisette = dump.settings.anisetteServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if let parsedURL = URL(string: candidateAnisette),
               let scheme = parsedURL.scheme?.lowercased(),
               (scheme == "https" || scheme == "http"),
               parsedURL.host != nil {
                anisetteServerURL = candidateAnisette
            }
            installAfterDownload = dump.settings.installAfterDownload

            var idMap: [UUID: UUID] = [:]
            var addedAccounts = 0

            if replaceExisting {
                let existingByEmail = Dictionary(
                    accounts.map { ($0.email.lowercased(), $0) },
                    uniquingKeysWith: { first, second in first.hasStoredToken ? first : second }
                )
                let importedEmails = Set(dump.accounts.map { $0.email.lowercased() })
                for oldAcc in accounts where !importedEmails.contains(oldAcc.email.lowercased()) {
                    KeychainVault.shared.deleteAccountData(accountId: oldAcc.id)
                    WKWebsiteDataStore.remove(forIdentifier: oldAcc.id) { _ in }
                    accountLibraries.removeValue(forKey: oldAcc.id.uuidString)
                    let prefix = "\(oldAcc.id.uuidString)::"
                    ownershipCache = ownershipCache.filter { !$0.key.hasPrefix(prefix) }
                }

                var rebuilt: [AppleAccountProfile] = []
                for entry in dump.accounts {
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
                for entry in dump.accounts {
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

            let remappedCatalog = dump.catalog.map { item -> CatalogApp in
                var copy = item
                if let pref = item.preferredAccountId { copy.preferredAccountId = idMap[pref] ?? pref }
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
