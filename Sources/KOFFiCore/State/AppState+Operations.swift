import Foundation

extension AppState {
    // MARK: - Очередь операций и кооперативная отмена

    internal func enqueueOperation(
        title: String,
        subtitle: String = "",
        run: @escaping @MainActor () async -> Void
    ) {
        let item = QueuedWorkItem(id: UUID(), title: title, subtitle: subtitle, run: run)
        pendingWorkQueue.append(item)
        syncQueueSummaries()

        if isProcessingOperationQueue {
            batchTotalCount += 1
            let pendingCount = pendingWorkQueue.count
            log("Добавлено в очередь: \(title) (в ожидании: \(pendingCount))")
        } else {
            batchCompletedCount = 0
            batchTotalCount = pendingWorkQueue.count
            startOperationQueueProcessor()
        }
    }

    private func syncQueueSummaries() {
        queuedOperations = pendingWorkQueue.map {
            QueuedOperationSummary(id: $0.id, title: $0.title, subtitle: $0.subtitle)
        }
    }

    private func startOperationQueueProcessor() {
        guard !isProcessingOperationQueue else { return }
        isProcessingOperationQueue = true
        isBusy = true

        Task { [weak self] in
            guard let self else { return }
            defer {
                self.isProcessingOperationQueue = false
                self.isBusy = false
                self.currentOperationTitle = ""
                self.progressValue = nil
                self.progressDetail = ""
                self.batchCompletedCount = 0
                self.batchTotalCount = 0
            }

            while !self.pendingWorkQueue.isEmpty {
                let next = self.pendingWorkQueue.removeFirst()
                self.syncQueueSummaries()
                self.currentOperationTitle = next.title
                self.progressValue = nil
                self.progressDetail = ""

                let task = Task { @MainActor in
                    await next.run()
                }
                self.currentOperationTask = task
                await task.value
                self.currentOperationTask = nil
                self.batchCompletedCount += 1
            }
        }
    }

    public func cancelCurrentOperation() {
        guard let task = currentOperationTask else { return }
        statusText = "Отменяем операцию..."
        task.cancel()
    }

    public func cancelQueuedOperation(id: UUID) {
        pendingWorkQueue.removeAll { $0.id == id }
        syncQueueSummaries()
        batchTotalCount = max(batchCompletedCount + (currentOperationTask != nil ? 1 : 0), batchCompletedCount + pendingWorkQueue.count + (currentOperationTask != nil ? 1 : 0))
    }

    public func clearQueuedOperations() {
        let dropped = pendingWorkQueue.count
        pendingWorkQueue.removeAll()
        syncQueueSummaries()
        if dropped > 0 {
            batchTotalCount = batchCompletedCount + (currentOperationTask != nil ? 1 : 0)
            log("Очередь очищена (отменено задач: \(dropped))")
        }
    }

    // MARK: - Парсинг живого прогресса (прекомпилированные regex без аллокаций на каждой строке)

    private static let downloadPctRegex = try? NSRegularExpression(pattern: #"(\d{1,3}(?:\.\d+)?)\s*%"#)
    private static let downloadSpeedRegex = try? NSRegularExpression(pattern: #"\d+(?:[.,]\d+)?\s*(?:MB|MiB|KB|KiB|GB|B|МБ|КБ)/s"#, options: [.caseInsensitive])
    private static let installPctRegex = try? NSRegularExpression(pattern: #"(\d{1,3})\s*%"#)

    private static func firstMatch(_ regex: NSRegularExpression?, in text: String, group: Int = 0) -> String? {
        guard let regex else { return nil }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange),
              group < match.numberOfRanges,
              let range = Range(match.range(at: group), in: text) else { return nil }
        return String(text[range])
    }

    internal func parseDownloadProgressLine(_ line: String) {
        if line.contains("%"),
           let numStr = Self.firstMatch(Self.downloadPctRegex, in: line, group: 1),
           let pct = Double(numStr) {
            let clamped = min(1.0, max(0.0, pct / 100.0))
            if progressValue == nil || abs((progressValue ?? 0) - clamped) >= 0.005 || clamped >= 1.0 {
                progressValue = clamped
            }
        }
        if line.contains("/s") || line.contains("/S"),
           let spd = Self.firstMatch(Self.downloadSpeedRegex, in: line),
           progressDetail != spd {
            progressDetail = spd
        }
    }

    internal func parseInstallProgressLine(_ line: String) {
        let lower = line.lowercased()
        if line.contains("%"),
           let numStr = Self.firstMatch(Self.installPctRegex, in: line, group: 1),
           let pct = Double(numStr) {
            let clamped = min(1.0, max(0.0, pct / 100.0))
            if progressValue == nil || abs((progressValue ?? 0) - clamped) >= 0.01 || clamped >= 1.0 {
                progressValue = clamped
            }
        }
        var nextDetail: String?
        var minProgress: Double?
        if lower.contains("copying") || lower.contains("uploading") {
            nextDetail = "Копируем на iPhone"
            if progressValue == nil { minProgress = 0.2 }
        } else if lower.contains("creatingstagingdirectory") {
            nextDetail = "Подготовка"
            minProgress = 0.35
        } else if lower.contains("extractingpackage") {
            nextDetail = "Распаковываем"
            minProgress = 0.50
        } else if lower.contains("inspectingpackage") {
            nextDetail = "Проверяем пакет"
            minProgress = 0.62
        } else if lower.contains("verifyingapplication") || lower.contains("preflightingapplication") {
            nextDetail = "Проверяем подпись"
            minProgress = 0.74
        } else if lower.contains("installingapplication") || lower.contains("creatingcontainer") {
            nextDetail = "Устанавливаем"
            minProgress = 0.86
        } else if lower.contains("postflightingapplication") || lower.contains("generatingapplicationmap") {
            nextDetail = "Завершаем"
            minProgress = 0.95
        } else if lower.contains("complete") {
            nextDetail = "Готово"
            minProgress = 1.0
        }
        if let nextDetail, progressDetail != nextDetail {
            progressDetail = nextDetail
        }
        if let minProgress {
            let target = max(progressValue ?? 0, minProgress)
            if progressValue != target { progressValue = target }
        }
    }

    // MARK: - Скачивание и установка

    internal func sanitizeFilenamePart(_ raw: String) -> String {
        raw.replacingOccurrences(of: "[^a-zA-Z0-9._-]", with: "_", options: .regularExpression)
    }

    internal enum DownloadAttemptResult {
        case success(String)
        case cancelled
        case notOwned
        case authExpired
        case failed(String)
    }

    public func smartDownloadApp(app: CatalogApp, account: AppleAccountProfile, installAfter: Bool) {
        guard !ipatoolPath.isEmpty else { statusText = "Движок скачивания не найден"; return }
        guard account.hasStoredToken else { statusText = "Войдите в аккаунт \(account.email)"; return }
        guard !app.editions.isEmpty else { statusText = "У приложения нет App ID"; return }

        let edition: AppEdition
        if let owned = app.editions.first(where: { ownershipState(accountId: account.id, edition: $0) == .owned }) {
            edition = owned
        } else if let live = app.editions.first(where: \.isAvailableInStore) {
            edition = live
        } else {
            edition = app.editions[0]
        }

        enqueueOperation(title: app.name, subtitle: "\(edition.title) • \(account.label)") { [weak self] in
            guard let self else { return }
            await self.performSmartDownloadApp(app: app, edition: edition, account: account, installAfter: installAfter)
        }
    }

    private func performSmartDownloadApp(app: CatalogApp, edition: AppEdition, account: AppleAccountProfile, installAfter: Bool) async {
        statusText = "Скачиваем «\(app.name)» (\(edition.title))..."
        let downloadResult: DownloadAttemptResult
        do {
            downloadResult = try await KeychainVault.shared.withActiveSession(for: account, ipatoolPath: ipatoolPath) { env in
                await attemptDownload(
                    appId: edition.appId,
                    bundleId: edition.bundleId,
                    externalVersionId: "",
                    region: account.region,
                    tryAutoPurchase: edition.isAvailableInStore,
                    envExtra: env
                )
            }
        } catch is CancellationError {
            statusText = "Скачивание «\(app.name)» отменено"
            return
        } catch {
            statusText = "Ошибка активации аккаунта «\(account.label)»"
            return
        }

        switch downloadResult {
        case .success(let outFile):
            recordOwnedInLibrary(
                account: account,
                name: app.name,
                editionTitle: edition.title,
                appId: edition.appId,
                bundleId: edition.bundleId,
                category: app.category,
                catalogAppId: app.id,
                versionsCount: 1
            )
            await IconManager.shared.extractAndCacheIcon(fromIPA: outFile, cacheKey: app.id)
            await scanLocalLibrary()
            progressValue = nil
            progressDetail = ""
            statusText = "«\(app.name)» скачано (\(edition.title))"
            if installAfter {
                if selectedDeviceUDID != nil {
                    await installIPAInternal(path: outFile, displayName: app.name, targetUDID: selectedDeviceUDID)
                } else {
                    statusText = "Сохранено в «Скачанные» (iPhone не подключён)"
                }
            }
        case .cancelled:
            statusText = "Скачивание «\(app.name)» отменено"
        case .notOwned:
            let key = ownershipKey(accountId: account.id, appId: edition.appId, bundleId: edition.bundleId)
            ownershipCache[key] = false
            saveOwnershipCache()
            if app.editions.count > 1 {
                statusText = "Сборка «\(edition.title)» не найдена на «\(account.label)» — откройте карточку и выберите нужный клон"
            } else {
                statusText = "«\(app.name)» не найдено в покупках «\(account.label)»"
            }
        case .authExpired:
            statusText = "Сессия «\(account.label)» истекла — войдите в аккаунт заново"
        case .failed(let reason):
            statusText = "Ошибка скачивания «\(app.name)»: \(reason)"
        }
    }

    public func downloadFromAppStore(
        displayName: String = "",
        cacheIconKey: String? = nil,
        appId: String,
        bundleId: String,
        externalVersionId: String = "",
        account: AppleAccountProfile,
        installAfter: Bool
    ) {
        guard !ipatoolPath.isEmpty else { statusText = "Движок скачивания не найден"; return }
        guard account.hasStoredToken else { statusText = "Сначала войдите в аккаунт \(account.email)"; return }

        let title = displayName.isEmpty ? (bundleId.isEmpty ? appId : bundleId) : displayName
        enqueueOperation(title: title, subtitle: account.label) { [weak self] in
            guard let self else { return }
            await self.performDownloadFromAppStore(
                title: title,
                cacheIconKey: cacheIconKey,
                appId: appId,
                bundleId: bundleId,
                externalVersionId: externalVersionId,
                account: account,
                installAfter: installAfter
            )
        }
    }

    private func performDownloadFromAppStore(
        title: String,
        cacheIconKey: String?,
        appId: String,
        bundleId: String,
        externalVersionId: String,
        account: AppleAccountProfile,
        installAfter: Bool
    ) async {
        do {
            statusText = "Скачиваем «\(title)»..."
            let downloadResult = try await KeychainVault.shared.withActiveSession(for: account, ipatoolPath: ipatoolPath) { env in
                await attemptDownload(
                    appId: appId,
                    bundleId: bundleId,
                    externalVersionId: externalVersionId,
                    region: account.region,
                    tryAutoPurchase: externalVersionId.isEmpty,
                    envExtra: env
                )
            }

            let outFile: String
            switch downloadResult {
            case .success(let path):
                outFile = path
            case .cancelled:
                statusText = "Скачивание «\(title)» отменено"
                return
            case .notOwned:
                let key = ownershipKey(accountId: account.id, appId: appId, bundleId: bundleId)
                ownershipCache[key] = false
                saveOwnershipCache()
                statusText = "Не найдено в покупках «\(account.label)» — попробуйте другой аккаунт"
                return
            case .authExpired:
                statusText = "Сессия «\(account.label)» истекла — войдите в аккаунт заново"
                return
            case .failed(let reason):
                statusText = "Ошибка скачивания «\(title)»: \(reason)"
                return
            }

            recordOwnedInLibrary(
                account: account,
                name: title,
                editionTitle: "App Store",
                appId: appId,
                bundleId: bundleId,
                category: "Покупки",
                catalogAppId: cacheIconKey,
                versionsCount: 1
            )

            if let cacheIconKey {
                await IconManager.shared.extractAndCacheIcon(fromIPA: outFile, cacheKey: cacheIconKey)
            }
            await scanLocalLibrary()

            progressValue = nil
            progressDetail = ""
            statusText = "«\(title)» скачано"
            if installAfter {
                if selectedDeviceUDID != nil {
                    await installIPAInternal(path: outFile, displayName: title, targetUDID: selectedDeviceUDID)
                } else {
                    statusText = "«\(title)» сохранено в «Скачанные» (iPhone не подключён)"
                }
            }
        } catch is CancellationError {
            statusText = "Скачивание «\(title)» отменено"
        } catch {
            statusText = "Ошибка скачивания «\(title)»"
        }
    }

    internal func attemptDownload(
        appId: String,
        bundleId: String,
        externalVersionId: String,
        region: String,
        tryAutoPurchase: Bool,
        envExtra: [String: String] = [:]
    ) async -> DownloadAttemptResult {
        let cleanAppId = appId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBundle = bundleId.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawTag = !cleanBundle.isEmpty ? cleanBundle : "app_\(cleanAppId)"
        let safeTag = sanitizeFilenamePart(rawTag)
        let safeRegion = sanitizeFilenamePart(region)
        let verSuffix = externalVersionId.isEmpty ? "" : "_v\(sanitizeFilenamePart(externalVersionId))"

        let finalName = "\(safeTag)_\(safeRegion)\(verSuffix).ipa"
        let fm = FileManager.default
        try? fm.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        let finalURL = downloadsDir.appendingPathComponent(finalName)
        let partURL = downloadsDir.appendingPathComponent(".\(finalName).part")
        try? fm.removeItem(at: partURL)

        var baseArgs = ["--non-interactive", "download", "-o", partURL.path]
        if CatalogParser.isValidAppId(cleanAppId) { baseArgs.append(contentsOf: ["-i", cleanAppId]) }
        else if CatalogParser.isValidBundleId(cleanBundle) { baseArgs.append(contentsOf: ["-b", cleanBundle]) }
        else { return .failed("некорректный App ID или Bundle ID") }
        let cleanVer = externalVersionId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanVer.isEmpty {
            guard CatalogParser.isValidAppId(cleanVer) else { return .failed("некорректный ID версии") }
            baseArgs.append(contentsOf: ["--version-id", cleanVer])
        }

        func finalizePart() -> DownloadAttemptResult {
            let size = (try? fm.attributesOfItem(atPath: partURL.path)[.size] as? Int64) ?? 0
            guard size > 0 else {
                try? fm.removeItem(at: partURL)
                return .failed("получен пустой файл")
            }
            try? fm.removeItem(at: finalURL)
            do {
                try fm.moveItem(at: partURL, to: finalURL)
                return .success(finalURL.path)
            } catch {
                try? fm.removeItem(at: partURL)
                return .failed("не удалось сохранить файл в папку загрузок")
            }
        }

        func mapFailure(from res: CommandResult) -> DownloadAttemptResult {
            let combined = res.stdout + "\n" + res.stderr
            switch ErrorDiagnostics.classifyIpatoolError(combined) {
            case .notOwned:
                return .notOwned
            case .authExpired:
                return .authExpired
            case .transient:
                return .failed("проверьте интернет или повторите позже")
            case .other:
                return .failed("см. журнал событий")
            }
        }

        do {
            let res = try await ShellEngine.shared.run(ipatoolPath, args: baseArgs, envExtra: envExtra, onLine: { [weak self] line in
                Task { @MainActor in
                    self?.log(line)
                    self?.parseDownloadProgressLine(line)
                }
            })
            if res.exitCode == 0 { return finalizePart() }
            try? fm.removeItem(at: partURL)

            let combinedLow = (res.stdout + "\n" + res.stderr).lowercased()
            if tryAutoPurchase && (combinedLow.contains("license") || combinedLow.contains("purchase") || combinedLow.contains("buy")) {
                var purchaseArgs = baseArgs
                purchaseArgs.append("--purchase")
                let retry = try await ShellEngine.shared.run(ipatoolPath, args: purchaseArgs, envExtra: envExtra, onLine: { [weak self] line in
                    Task { @MainActor in
                        self?.log(line)
                        self?.parseDownloadProgressLine(line)
                    }
                })
                if retry.exitCode == 0 {
                    return finalizePart()
                }
                try? fm.removeItem(at: partURL)
                return mapFailure(from: retry)
            }
            return mapFailure(from: res)
        } catch is CancellationError {
            try? fm.removeItem(at: partURL)
            return .cancelled
        } catch {
            try? fm.removeItem(at: partURL)
            return .failed(error.localizedDescription)
        }
    }

    public func installIPA(path: String, displayName: String = "", targetUDID: String? = nil) {
        guard !pymobiledevice3Path.isEmpty else { statusText = "Движок установки не найден"; return }
        let resolvedUDID = targetUDID ?? selectedDeviceUDID
        guard let resolvedUDID else { statusText = "Подключите iPhone кабелем к Mac"; return }
        let title = displayName.isEmpty ? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent : displayName
        let deviceName = devices.first(where: { $0.udid == resolvedUDID })?.name ?? "iPhone"
        enqueueOperation(title: "Установка «\(title)»", subtitle: deviceName) { [weak self] in
            guard let self else { return }
            await self.installIPAInternal(path: path, displayName: title, targetUDID: resolvedUDID)
        }
    }

    internal func installIPAInternal(path: String, displayName: String, targetUDID: String?) async {
        guard !pymobiledevice3Path.isEmpty else { statusText = "Движок установки не найден"; return }
        guard let udid = targetUDID else { statusText = "Подключите iPhone кабелем к Mac"; return }

        let targetName = devices.first(where: { $0.udid == udid })?.name ?? "iPhone"
        let title = displayName.isEmpty ? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent : displayName
        statusText = "Устанавливаем «\(title)» на \(targetName)..."
        progressValue = 0.08
        progressDetail = "Отправка на \(targetName)"

        do {
            let res = try await ShellEngine.shared.run(
                pymobiledevice3Path,
                args: ["apps", "install", "--udid", udid, path]
            ) { [weak self] line in
                Task { @MainActor in
                    self?.log(line)
                    self?.parseInstallProgressLine(line)
                }
            }
            if res.exitCode == 0 {
                statusText = "Готово! «\(title)» установлено на \(targetName)"
                if udid == selectedDeviceUDID {
                    await loadDeviceDetails()
                }
            } else {
                statusText = ErrorDiagnostics.explainInstallError(res.stdout + "\n" + res.stderr, deviceName: targetName)
            }
        } catch is CancellationError {
            statusText = "Установка «\(title)» отменена"
        } catch {
            statusText = "Ошибка установки на \(targetName): \(error.localizedDescription)"
        }
    }

    public func signWithP12AndInstall(
        ipaPath: String,
        p12Path: String,
        p12Password: String,
        provisionPath: String,
        customBundleId: String,
        customName: String,
        dylibPath: String,
        installAfter: Bool
    ) {
        guard !zsignPath.isEmpty else { statusText = "Движок подписи не найден"; return }
        let baseName = sanitizeFilenamePart(URL(fileURLWithPath: ipaPath).deletingPathExtension().lastPathComponent)
        enqueueOperation(title: "Подпись «\(customName.isEmpty ? baseName : customName)»", subtitle: ".p12 сертификат") { [weak self] in
            guard let self else { return }
            if await ShellEngine.shared.isFairPlayEncrypted(ipaPath: ipaPath) {
                self.statusText = "Это оригинальный файл App Store — выберите режим «Из App Store»"
                return
            }

            try? FileManager.default.createDirectory(at: self.downloadsDir, withIntermediateDirectories: true)
            let signedPath = self.downloadsDir.appendingPathComponent("\(baseName)_signed.ipa").path
            var args = ["-k", p12Path, "-m", provisionPath, "-o", signedPath]
            if !p12Password.isEmpty { args.append(contentsOf: ["-p", p12Password]) }
            if !customBundleId.isEmpty { args.append(contentsOf: ["-b", customBundleId]) }
            if !customName.isEmpty { args.append(contentsOf: ["-n", customName]) }
            if !dylibPath.isEmpty { args.append(contentsOf: ["-l", dylibPath]) }
            args.append(ipaPath)

            self.statusText = "Подписываем «\(baseName)»..."
            do {
                let res = try await ShellEngine.shared.run(self.zsignPath, args: args) { [weak self] line in
                    Task { @MainActor in self?.log(line) }
                }
                guard res.exitCode == 0 else {
                    self.statusText = ErrorDiagnostics.explainZsignError(res.stdout + "\n" + res.stderr)
                    return
                }
                await self.scanLocalLibrary()
                self.statusText = "Подписано!"
                if installAfter {
                    await self.installIPAInternal(
                        path: signedPath,
                        displayName: customName.isEmpty ? baseName : customName,
                        targetUDID: self.selectedDeviceUDID
                    )
                }
            } catch is CancellationError {
                self.statusText = "Подпись «\(baseName)» отменена"
            } catch {
                self.statusText = "Ошибка подписи: \(error.localizedDescription)"
            }
        }
    }

    public func signWithAppleID(
        ipaPath: String,
        email: String,
        password: String,
        authCode: String,
        isPaidDev: Bool
    ) {
        guard !sideloadCLIPath.isEmpty else {
            statusText = "Установите emload или splice в Настройках → Для продвинутых"
            return
        }
        guard let udid = selectedDeviceUDID else {
            statusText = "Подключите iPhone кабелем к Mac"
            return
        }

        let appName = URL(fileURLWithPath: ipaPath).deletingPathExtension().lastPathComponent
        enqueueOperation(title: "Подпись «\(appName)»", subtitle: isPaidDev ? "Developer (1 год)" : "7 дней") { [weak self] in
            guard let self else { return }
            if await ShellEngine.shared.isFairPlayEncrypted(ipaPath: ipaPath) {
                self.statusText = "Это оригинальный файл App Store — выберите режим «Из App Store»"
                return
            }

            self.statusText = "Подписываем «\(appName)»..."
            let env = ["ANISETTE_SERVER": self.anisetteServerURL]
            var args = ["install", ipaPath, "--udid", udid, "--apple-id", email, "--password", password]
            if !authCode.isEmpty { args.append(contentsOf: ["--code", authCode]) }

            do {
                let res = try await ShellEngine.shared.run(self.sideloadCLIPath, args: args, envExtra: env) { [weak self] line in
                    Task { @MainActor in self?.log(line) }
                }
                if res.exitCode == 0 {
                    let days = isPaidDev ? 365 : 7
                    let record = SignedAppRecord(
                        appName: appName,
                        ipaPath: ipaPath,
                        accountEmail: email,
                        isPaidDev: isPaidDev,
                        signedAt: Date(),
                        expiresAt: Calendar.current.date(byAdding: .day, value: days, to: Date()) ?? Date()
                    )
                    // Обновляем существующую запись для того же приложения/аккаунта, не плодя дубликаты
                    self.signedRecords.removeAll {
                        $0.appName == appName && $0.accountEmail.lowercased() == email.lowercased()
                    }
                    self.signedRecords.insert(record, at: 0)
                    self.saveSignedRecords()
                    self.statusText = "Готово! «\(appName)» установлено на \(days) дн."
                } else {
                    let combined = res.stdout + "\n" + res.stderr
                    let targetName = self.devices.first(where: { $0.udid == udid })?.name ?? "iPhone"
                    let low = combined.lowercased()
                    if low.contains("devicelocked") || low.contains("developermode") || low.contains("maximumnumberofinstalledapps") || low.contains("notenoughspace") {
                        self.statusText = ErrorDiagnostics.explainInstallError(combined, deviceName: targetName)
                    } else {
                        self.statusText = "Не удалось подписать — проверьте логин, пароль или код 2FA (см. журнал)"
                    }
                }
            } catch is CancellationError {
                self.statusText = "Подпись «\(appName)» отменена"
            } catch {
                self.statusText = "Ошибка подписи: \(error.localizedDescription)"
            }
        }
    }
}
