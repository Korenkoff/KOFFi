import Foundation
import WebKit

extension AppState {
    internal func rebuildAccountLibraryIndices() {
        var appIdsMap: [String: Set<String>] = [:]
        var bundlesMap: [String: Set<String>] = [:]
        appIdsMap.reserveCapacity(accountLibraries.count)
        bundlesMap.reserveCapacity(accountLibraries.count)
        for (accKey, items) in accountLibraries {
            var ids = Set<String>()
            var bundles = Set<String>()
            ids.reserveCapacity(items.count)
            for item in items {
                if !item.appId.isEmpty { ids.insert(item.appId) }
                if !item.bundleId.isEmpty { bundles.insert(item.bundleId.lowercased()) }
            }
            appIdsMap[accKey] = ids
            bundlesMap[accKey] = bundles
        }
        ownedAppIdsByAccount = appIdsMap
        ownedBundleIdsByAccount = bundlesMap
    }

    public func ownershipKey(accountId: UUID, appId: String, bundleId: String) -> String {
        let target = !appId.isEmpty ? appId : bundleId.lowercased()
        return "\(accountId.uuidString)::\(target)"
    }

    public func ownershipState(accountId: UUID?, edition: AppEdition) -> OwnershipCheckState {
        guard let accountId else { return .unknown }
        let key = ownershipKey(accountId: accountId, appId: edition.appId, bundleId: edition.bundleId)
        if checkingOwnershipKeys.contains(key) { return .checking }
        if let cached = ownershipCache[key] {
            return cached ? .owned : .notOwned
        }
        let accKey = accountId.uuidString
        if !edition.appId.isEmpty, ownedAppIdsByAccount[accKey]?.contains(edition.appId) == true {
            return .owned
        }
        if !edition.bundleId.isEmpty, ownedBundleIdsByAccount[accKey]?.contains(edition.bundleId.lowercased()) == true {
            return .owned
        }
        return .unknown
    }

    public func libraryCount(for account: AppleAccountProfile) -> Int {
        accountLibraries[account.id.uuidString]?.count ?? 0
    }

    public func libraryItems(for account: AppleAccountProfile) -> [AccountLibraryItem] {
        (accountLibraries[account.id.uuidString] ?? []).sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    public func recordOwnedInLibrary(
        account: AppleAccountProfile,
        name: String,
        editionTitle: String,
        appId: String,
        bundleId: String,
        category: String,
        catalogAppId: String?,
        versionsCount: Int
    ) {
        let key = ownershipKey(accountId: account.id, appId: appId, bundleId: bundleId)
        ownershipCache[key] = true

        let accKey = account.id.uuidString
        var list = accountLibraries[accKey] ?? []
        let item = AccountLibraryItem(
            name: name,
            editionTitle: editionTitle,
            appId: appId,
            bundleId: bundleId,
            category: category,
            catalogAppId: catalogAppId,
            versionsCount: max(1, versionsCount),
            checkedAt: Date()
        )
        if let idx = list.firstIndex(where: { $0.id == item.id }) {
            list[idx] = item
        } else {
            list.append(item)
        }
        accountLibraries[accKey] = list
        saveAccountLibraries()
        saveOwnershipCache()
    }

    /// Проверяет, есть ли конкретная сборка в покупках аккаунта через ipatool version list.
    public func checkEditionInAccountLibrary(
        app: CatalogApp,
        edition: AppEdition,
        account: AppleAccountProfile
    ) async -> (owned: Bool?, versions: [AppVersionItem]) {
        guard !ipatoolPath.isEmpty, account.hasStoredToken else { return (nil, []) }
        let key = ownershipKey(accountId: account.id, appId: edition.appId, bundleId: edition.bundleId)
        checkingOwnershipKeys.insert(key)
        defer { checkingOwnershipKeys.remove(key) }

        do {
            var args = ["--non-interactive", "--format", "json", "version", "list"]
            if CatalogParser.isValidAppId(edition.appId) { args.append(contentsOf: ["-i", edition.appId]) }
            else if CatalogParser.isValidBundleId(edition.bundleId) { args.append(contentsOf: ["-b", edition.bundleId]) }
            else { return (false, []) }

            let res = try await KeychainVault.shared.withActiveSession(for: account, ipatoolPath: ipatoolPath) { env in
                try await ShellEngine.shared.run(ipatoolPath, args: args, envExtra: env, timeout: .seconds(45))
            }
            var rawIds: [String] = []

            if res.exitCode == 0 {
                if let data = res.stdout.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) {
                    if let dict = obj as? [String: Any] {
                        if let ids = dict["externalVersionIdentifiers"] as? [String] { rawIds = ids }
                        else if let ids = dict["versions"] as? [String] { rawIds = ids }
                        else if let ids = dict["versionIds"] as? [String] { rawIds = ids }
                    } else if let arr = obj as? [String] {
                        rawIds = arr
                    }
                }
                if rawIds.isEmpty {
                    rawIds = res.stdout.components(separatedBy: .whitespacesAndNewlines)
                        .filter { $0.count >= 6 && $0.allSatisfy(\.isNumber) }
                }
            }

            if res.exitCode == 0 && !rawIds.isEmpty {
                recordOwnedInLibrary(
                    account: account,
                    name: app.name,
                    editionTitle: edition.title,
                    appId: edition.appId,
                    bundleId: edition.bundleId,
                    category: app.category,
                    catalogAppId: app.id,
                    versionsCount: rawIds.count
                )

                let ordered = Array(rawIds.reversed().prefix(25))
                let items = ordered.map { AppVersionItem(versionId: $0) }
                return (true, items)
            } else {
                let combined = res.stdout + "\n" + res.stderr
                let kind = ErrorDiagnostics.classifyIpatoolError(combined)
                if (res.exitCode == 0 && rawIds.isEmpty) || kind == .notOwned {
                    ownershipCache[key] = false
                    saveOwnershipCache()
                    return (false, [])
                }
                if kind == .authExpired {
                    log("Сессия «\(account.label)» истекла при проверке \(edition.appId)")
                }
                return (nil, [])
            }
        } catch let err as NSError where err.domain == "KOFFi.Vault" && err.code == 404 {
            markAccountTokenMissing(accountId: account.id)
            log("Токен «\(account.label)» отсутствует в сейфе — требуется повторный вход")
            return (nil, [])
        } catch {
            log("Ошибка проверки \(edition.appId): \(error.localizedDescription)")
            return (nil, [])
        }
    }

    /// Подгружает человекочитаемые номера версий (v15.4.0) и даты релиза через `ipatool version meta`.
    public func resolveVersionMetadata(
        edition: AppEdition,
        versionIds: [String],
        account: AppleAccountProfile
    ) async -> [String: (displayVersion: String, releaseDate: String)] {
        guard !ipatoolPath.isEmpty, account.hasStoredToken, !versionIds.isEmpty else { return [:] }
        var idFlag: [String] = []
        if CatalogParser.isValidAppId(edition.appId) { idFlag = ["-i", edition.appId] }
        else if CatalogParser.isValidBundleId(edition.bundleId) { idFlag = ["-b", edition.bundleId] }
        else { return [:] }

        let toolPath = ipatoolPath
        let targetIds = Array(versionIds.prefix(12))

        return (try? await KeychainVault.shared.withActiveSession(for: account, ipatoolPath: toolPath) { env in
            var resolved: [String: (String, String)] = [:]
            for start in stride(from: 0, to: targetIds.count, by: 4) {
                if Task.isCancelled { break }
                let chunk = Array(targetIds[start..<min(start + 4, targetIds.count)])
                await withTaskGroup(of: (String, String, String)?.self) { group in
                    for vid in chunk {
                        group.addTask {
                            let args = ["--non-interactive", "--format", "json", "version", "meta"] + idFlag + ["--version-id", vid]
                            guard let res = try? await ShellEngine.shared.run(toolPath, args: args, envExtra: env, timeout: .seconds(15)),
                                  res.exitCode == 0,
                                  let parsed = Self.parseVersionMetaJSON(res.stdout) else {
                                return nil
                            }
                            return (vid, parsed.displayVersion, parsed.releaseDate)
                        }
                    }
                    for await item in group {
                        if let (vid, ver, date) = item, !ver.isEmpty {
                            resolved[vid] = (ver, date)
                        }
                    }
                }
            }
            return resolved
        }) ?? [:]
    }

    public nonisolated static func parseVersionMetaJSON(_ raw: String) -> (displayVersion: String, releaseDate: String)? {
        guard let dict = extractJSONObject(from: raw) as? [String: Any] else {
            return nil
        }
        let verKeys = ["version_string", "bundle_short_version", "bundleShortVersionString", "displayVersion", "display_version", "version", "bundle_version"]
        var ver = ""
        for k in verKeys {
            if let s = dict[k] as? String, !s.isEmpty { ver = s; break }
        }
        let dateKeys = ["release_date", "releaseDate"]
        var date = ""
        for k in dateKeys {
            if let s = dict[k] as? String, !s.isEmpty { date = s; break }
        }
        guard !ver.isEmpty else { return nil }
        return (ver, date)
    }

    public func checkManualIdentifierInLibrary(name: String, rawId: String, account: AppleAccountProfile) async -> Bool {
        guard let parsed = CatalogParser.parseManualIdentifier(rawId) else { return false }
        let idTag = !parsed.appId.isEmpty ? parsed.appId : parsed.bundleId
        let edition = AppEdition(id: "chk_\(idTag)", title: "Проверка", appId: parsed.appId, bundleId: parsed.bundleId)
        let app = CatalogApp(id: "chk_\(idTag)", name: name.isEmpty ? idTag : name, category: "Библиотека", editions: [edition])
        let res = await checkEditionInAccountLibrary(app: app, edition: edition, account: account)
        return res.owned == true
    }

    @discardableResult
    public func ingestCapturedLibraryItems(_ newItems: [AccountLibraryItem], for account: AppleAccountProfile) -> Int {
        let accKey = account.id.uuidString
        var merged = Dictionary(
            (accountLibraries[accKey] ?? []).map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        var addedCount = 0
        var didChange = false

        for item in newItems {
            if let existing = merged[item.id] {
                var updated = existing
                if existing.name.hasPrefix("App ID ") && !item.name.isEmpty { updated.name = item.name }
                if updated.bundleId.isEmpty && !item.bundleId.isEmpty { updated.bundleId = item.bundleId }
                if (updated.iconUrl ?? "").isEmpty && !(item.iconUrl ?? "").isEmpty { updated.iconUrl = item.iconUrl }
                if updated.purchaseDate.isEmpty && !item.purchaseDate.isEmpty { updated.purchaseDate = item.purchaseDate }
                if updated.catalogAppId == nil { updated.catalogAppId = item.catalogAppId }
                if updated.name != existing.name || updated.bundleId != existing.bundleId
                    || updated.iconUrl != existing.iconUrl || updated.purchaseDate != existing.purchaseDate
                    || updated.catalogAppId != existing.catalogAppId {
                    merged[item.id] = updated
                    didChange = true
                }
            } else {
                merged[item.id] = item
                addedCount += 1
                didChange = true
            }
            let oKey = ownershipKey(accountId: account.id, appId: item.appId, bundleId: item.bundleId)
            if ownershipCache[oKey] != true {
                ownershipCache[oKey] = true
                didChange = true
            }
        }

        if didChange {
            accountLibraries[accKey] = Array(merged.values)
            accountLibraryError = ""
            saveAccountLibraries()
            saveOwnershipCache()
            if addedCount > 0 {
                log("Перехвачено из Apple ID «\(account.label)»: +\(addedCount), всего в библиотеке: \(merged.count)")
            }
        }
        return merged.count
    }

    public func addAndLoginAccount(label: String, email: String, password: String, region: String, authCode: String) async -> LoginOutcome {
        guard !isLoggingInAccount && !isProcessingOperationQueue else {
            return .failed("Дождитесь завершения текущей операции.")
        }
        if ipatoolPath.isEmpty || !FileManager.default.isExecutableFile(atPath: ipatoolPath) {
            detectTools(forceReset: false)
        }
        guard !ipatoolPath.isEmpty else { return .failed("Движок ipatool не найден.") }
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanEmail.isEmpty, !cleanEmail.hasPrefix("-") else {
            return .failed("Укажите корректный email Apple Account.")
        }

        isLoggingInAccount = true
        syncBusyState()
        progressValue = nil
        progressDetail = ""
        currentOperationTitle = "Вход в \(cleanEmail)"
        statusText = "Входим в \(cleanEmail)..."
        defer {
            isLoggingInAccount = false
            syncBusyState()
            if !isProcessingOperationQueue {
                currentOperationTitle = ""
            }
        }

        let code = authCode.trimmingCharacters(in: .whitespacesAndNewlines)
        var args = ["--non-interactive", "auth", "login", "--email", cleanEmail, "--password", password]
        if !code.isEmpty { args.append(contentsOf: ["--auth-code", code]) }

        do {
            if await KeychainVault.shared.supportsFileCredentialStore(ipatoolPath: ipatoolPath) {
                let (res, capturedToken) = try await KeychainVault.shared.withFileLoginSession { env in
                    try await ShellEngine.shared.run(ipatoolPath, args: args, envExtra: env, timeout: .seconds(60)) { [weak self] line in
                        Task { @MainActor in self?.log(line) }
                    }
                }
                if res.exitCode != 0 {
                    let rawCombined = res.stdout + "\n" + res.stderr
                    let combined = rawCombined.lowercased()
                    if ErrorDiagnostics.isTwoFactorPrompt(combined) {
                        statusText = "Введите 6-значный код с вашего iPhone"
                        return .needsTwoFactor
                    }
                    if ErrorDiagnostics.classifyIpatoolError(rawCombined) == .transient {
                        statusText = "Ошибка сети при входе в Apple Account"
                        return .failed("Нет связи с серверами Apple — проверьте интернет и попробуйте снова.")
                    }
                    statusText = "Неверный логин или пароль"
                    return .failed("Проверьте email, пароль или код 2FA Apple Account.")
                }

                guard let tokenData = capturedToken, !tokenData.isEmpty else {
                    statusText = "Не удалось сохранить токен сессии"
                    return .failed("Вход выполнен, но токен сессии не получен (проверьте версию ipatool-rs).")
                }

                let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
                var profile = accounts.first(where: { $0.email.lowercased() == cleanEmail.lowercased() })
                    ?? AppleAccountProfile(label: trimmedLabel.isEmpty ? cleanEmail : trimmedLabel, email: cleanEmail, region: region)
                profile.label = trimmedLabel.isEmpty ? profile.label : trimmedLabel
                profile.email = cleanEmail
                profile.region = region
                profile.lastUsed = Date()

                try await KeychainVault.shared.saveCapturedToken(tokenData, for: profile.id)
                profile.hasStoredToken = true
                profile.keychainService = "ipatool-rs"
                profile.keychainAccount = "account"

                if let idx = accounts.firstIndex(where: { $0.id == profile.id }) {
                    accounts[idx] = profile
                } else {
                    accounts.append(profile)
                }
                activeAccountId = profile.id
                saveAccounts()
                statusText = "Аккаунт «\(profile.label)» готов к работе"
                return .success
            }

            return try await KeychainVault.shared.withExclusiveSlot {
                await KeychainVault.shared.prepareSlotForLogin(email: cleanEmail)

                var res = try await ShellEngine.shared.run(ipatoolPath, args: args, timeout: .seconds(60)) { [weak self] line in
                    Task { @MainActor in self?.log(line) }
                }
                if res.exitCode != 0 {
                    let low = (res.stdout + "\n" + res.stderr).lowercased()
                    let isPlaceholderErr = (low.contains("json") || low.contains("parse") || low.contains("eof") || low.contains("deserializ"))
                        && !ErrorDiagnostics.isTwoFactorPrompt(low)
                    if isPlaceholderErr {
                        await KeychainVault.shared.clearActiveIpatoolSlot()
                        res = try await ShellEngine.shared.run(ipatoolPath, args: args, timeout: .seconds(60)) { [weak self] line in
                            Task { @MainActor in self?.log(line) }
                        }
                    }
                }
                if res.exitCode != 0 {
                    let rawCombined = res.stdout + "\n" + res.stderr
                    let combined = rawCombined.lowercased()
                    await KeychainVault.shared.clearActiveIpatoolSlot()
                    if ErrorDiagnostics.isTwoFactorPrompt(combined) {
                        statusText = "Введите 6-значный код с вашего iPhone"
                        return .needsTwoFactor
                    }
                    if ErrorDiagnostics.classifyIpatoolError(rawCombined) == .transient {
                        statusText = "Ошибка сети при входе в Apple Account"
                        return .failed("Нет связи с серверами Apple — проверьте интернет и попробуйте снова.")
                    }
                    statusText = "Неверный логин или пароль"
                    return .failed("Проверьте email, пароль или код 2FA Apple Account.")
                }

                let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
                var profile = accounts.first(where: { $0.email.lowercased() == cleanEmail.lowercased() })
                    ?? AppleAccountProfile(label: trimmedLabel.isEmpty ? cleanEmail : trimmedLabel, email: cleanEmail, region: region)
                profile.label = trimmedLabel.isEmpty ? profile.label : trimmedLabel
                profile.email = cleanEmail
                profile.region = region
                profile.lastUsed = Date()

                let capture = try await KeychainVault.shared.captureActiveIpatoolSession(for: profile.id, email: cleanEmail)
                guard capture.saved else {
                    statusText = "Не удалось захватить токен сессии"
                    return .failed("Вход выполнен, но токен сессии не удалось сохранить в сейф.")
                }
                profile.hasStoredToken = true
                profile.keychainService = capture.service
                profile.keychainAccount = capture.account

                if let idx = accounts.firstIndex(where: { $0.id == profile.id }) {
                    accounts[idx] = profile
                } else {
                    accounts.append(profile)
                }
                activeAccountId = profile.id
                saveAccounts()
                statusText = "Аккаунт «\(profile.label)» готов к работе"
                return .success
            }
        } catch is CancellationError {
            await KeychainVault.shared.clearActiveIpatoolSlot()
            statusText = "Вход отменён"
            return .failed("Вход отменён.")
        } catch {
            await KeychainVault.shared.clearActiveIpatoolSlot()
            statusText = "Ошибка входа"
            return .failed(error.localizedDescription)
        }
    }

    public func switchAccount(_ profile: AppleAccountProfile) async {
        guard !isBusy else { return }
        guard profile.hasStoredToken else {
            statusText = "Введите пароль для \(profile.email)"
            return
        }
        let exists = await KeychainVault.shared.hasStoredSessionAsync(for: profile.id)
        if exists {
            let changed = (activeAccountId != profile.id)
            activeAccountId = profile.id
            if changed {
                statusText = "Выбран аккаунт «\(profile.label)»"
            }
        } else {
            markAccountTokenMissing(accountId: profile.id)
            statusText = "Войдите в «\(profile.label)» заново — токен не найден в сейфе"
        }
    }

    public func removeAccount(_ profile: AppleAccountProfile) {
        let wasActive = KeychainVault.shared.isSessionActive(for: profile.id)
        KeychainVault.shared.deleteAccountData(accountId: profile.id)
        if wasActive {
            Task { await KeychainVault.shared.clearActiveIpatoolSlot() }
        }
        WKWebsiteDataStore.remove(forIdentifier: profile.id) { _ in }
        accountLibraries.removeValue(forKey: profile.id.uuidString)
        let prefix = "\(profile.id.uuidString)::"
        ownershipCache = ownershipCache.filter { !$0.key.hasPrefix(prefix) }
        accounts.removeAll { $0.id == profile.id }
        if activeAccountId == profile.id {
            activeAccountId = accounts.first(where: { $0.hasStoredToken })?.id ?? accounts.first?.id
        }
        saveAccounts()
        saveAccountLibraries()
        saveOwnershipCache()
        statusText = "Аккаунт «\(profile.label)» удалён"
    }
}
