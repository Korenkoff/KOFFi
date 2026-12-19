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
        syncBusyState()

        Task { [weak self] in
            guard let self else { return }
            defer {
                self.isProcessingOperationQueue = false
                self.syncBusyState()
                if !self.isLoggingInAccount {
                    self.currentOperationTitle = ""
                }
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
        batchTotalCount = max(
            batchCompletedCount + (currentOperationTask != nil ? 1 : 0),
            batchCompletedCount + pendingWorkQueue.count + (currentOperationTask != nil ? 1 : 0)
        )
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

    // MARK: - Парсинг живого прогресса и фильтрация потока (без перегрузки @MainActor на 60 Гц)

    private nonisolated static let downloadPctRegex = try? NSRegularExpression(pattern: #"(\d{1,3}(?:\.\d+)?)\s*%"#)
    private nonisolated static let downloadSpeedRegex = try? NSRegularExpression(pattern: #"\d+(?:[.,]\d+)?\s*(?:MB|MiB|KB|KiB|GB|B|МБ|КБ)/s"#, options: [.caseInsensitive])
    private nonisolated static let installPctRegex = try? NSRegularExpression(pattern: #"(\d{1,3})\s*%"#)

    private nonisolated static func firstMatch(_ regex: NSRegularExpression?, in text: String, group: Int = 0) -> String? {
        guard let regex else { return nil }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange),
              group < match.numberOfRanges,
              let range = Range(match.range(at: group), in: text) else { return nil }
        return String(text[range])
    }

    /// Определяет, является ли строка промежуточным тиком прогресс-бара (без маркеров ошибок).
    internal nonisolated static func isTransientProgressTick(_ line: String) -> Bool {
        guard line.contains("%") else { return false }
        let low = line.lowercased()
        if low.contains("error") || low.contains("failed") || low.contains("fatal")
            || low.contains("panic") || low.contains("exception") || low.contains("denied")
            || low.contains("unauthorized") || low.contains("invalid") {
            return false
        }
        return firstMatch(downloadPctRegex, in: line, group: 1) != nil
    }

    /// Ограничивает частоту перескоков в `@MainActor` на быстрых `\r`-потоках прогресса (~20 Гц),
    /// мгновенно пропуская финальные `100%` и любые не-прогрессные диагностические строки.
    private final class StreamLineThrottle: @unchecked Sendable {
        private let lock = NSLock()
        private var lastEmitNs: UInt64 = 0
        private let minIntervalNs: UInt64 = 48_000_000 // ~48 мс (~20 кадров/с)

        func shouldForward(_ line: String) -> (forward: Bool, isProgress: Bool) {
            let isProg = AppState.isTransientProgressTick(line)
            guard isProg else { return (true, false) }
            if line.contains("100%") || line.contains("100.0%") {
                return (true, true)
            }
            let now = DispatchTime.now().uptimeNanoseconds
            let allow = lock.withLock { () -> Bool in
                if (now &- lastEmitNs) >= minIntervalNs {
                    lastEmitNs = now
                    return true
                }
                return false
            }
            return (allow, true)
        }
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
        if ipatoolPath.isEmpty || !FileManager.default.isExecutableFile(atPath: ipatoolPath) {
            detectTools(forceReset: false)
        }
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
        } catch let err as NSError where err.domain == "KOFFi.Vault" && err.code == 404 {
            markAccountTokenMissing(accountId: account.id)
            statusText = "Токен «\(account.label)» не найден — войдите в аккаунт заново"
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
        if ipatoolPath.isEmpty || !FileManager.default.isExecutableFile(atPath: ipatoolPath) {
            detectTools(forceReset: false)
        }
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
        } catch let err as NSError where err.domain == "KOFFi.Vault" && err.code == 404 {
            markAccountTokenMissing(accountId: account.id)
            statusText = "Токен «\(account.label)» не найден — войдите в аккаунт заново"
        } catch {
            statusText = "Ошибка скачивания «\(title)»: \(error.localizedDescription)"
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
        if ipatoolPath.isEmpty || !FileManager.default.isExecutableFile(atPath: ipatoolPath) {
            detectTools(forceReset: false)
        }
        guard !ipatoolPath.isEmpty else { return .failed("движок ipatool не найден") }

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

        let throttle = StreamLineThrottle()
        let onStreamLine: @Sendable (String) -> Void = { [weak self] line in
            let decision = throttle.shouldForward(line)
            guard decision.forward else { return }
            Task { @MainActor in
                self?.logStreamLine(line, isTransientProgress: decision.isProgress)
                self?.parseDownloadProgressLine(line)
            }
        }

        do {
            let res = try await ShellEngine.shared.run(
                ipatoolPath,
                args: baseArgs,
                envExtra: envExtra,
                timeout: .seconds(7200),
                onLine: onStreamLine
            )
            if res.exitCode == 0 { return finalizePart() }
            try? fm.removeItem(at: partURL)

            let combinedLow = (res.stdout + "\n" + res.stderr).lowercased()
            if tryAutoPurchase && (combinedLow.contains("license") || combinedLow.contains("purchase") || combinedLow.contains("buy")) {
                var purchaseArgs = baseArgs
                purchaseArgs.append("--purchase")
                let retry = try await ShellEngine.shared.run(
                    ipatoolPath,
                    args: purchaseArgs,
                    envExtra: envExtra,
                    timeout: .seconds(7200),
                    onLine: onStreamLine
                )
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
        if pymobiledevice3Path.isEmpty || !FileManager.default.isExecutableFile(atPath: pymobiledevice3Path) {
            detectTools(forceReset: false)
        }
        guard !pymobiledevice3Path.isEmpty else { statusText = "Движок установки не найден"; return }
        let absPath = URL(fileURLWithPath: path).standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: absPath) else {
            transferQueue.removeAll { $0.ipaPath == path || $0.ipaPath == absPath }
            statusText = "Файл .ipa не найден на диске"
            return
        }
        let resolvedUDID = targetUDID ?? selectedDeviceUDID
        guard let resolvedUDID, CatalogParser.isValidDeviceUDID(resolvedUDID) else {
            statusText = "Подключите iPhone кабелем к Mac"
            return
        }
        let title = displayName.isEmpty ? URL(fileURLWithPath: absPath).deletingPathExtension().lastPathComponent : displayName
        let deviceName = devices.first(where: { $0.udid == resolvedUDID })?.name ?? "iPhone"
        enqueueOperation(title: "Установка «\(title)»", subtitle: deviceName) { [weak self] in
            guard let self else { return }
            await self.installIPAInternal(path: absPath, displayName: title, targetUDID: resolvedUDID)
        }
    }

    internal func installIPAInternal(path: String, displayName: String, targetUDID: String?) async {
        if pymobiledevice3Path.isEmpty || !FileManager.default.isExecutableFile(atPath: pymobiledevice3Path) {
            detectTools(forceReset: false)
        }
        guard !pymobiledevice3Path.isEmpty else { statusText = "Движок установки не найден"; return }
        guard let udid = targetUDID, CatalogParser.isValidDeviceUDID(udid) else {
            statusText = "Подключите iPhone кабелем к Mac"
            return
        }
        let absPath = URL(fileURLWithPath: path).standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: absPath) else {
            transferQueue.removeAll { $0.ipaPath == path || $0.ipaPath == absPath }
            statusText = "Файл .ipa не найден на диске"
            return
        }

        let targetName = devices.first(where: { $0.udid == udid })?.name ?? "iPhone"
        let title = displayName.isEmpty ? URL(fileURLWithPath: absPath).deletingPathExtension().lastPathComponent : displayName
        statusText = "Устанавливаем «\(title)» на \(targetName)..."
        progressValue = 0.08
        progressDetail = "Отправка на \(targetName)"

        let throttle = StreamLineThrottle()
        do {
            let res = try await ShellEngine.shared.run(
                pymobiledevice3Path,
                args: ["apps", "install", "--udid", udid, "--", absPath],
                timeout: .seconds(1800)
            ) { [weak self] line in
                let decision = throttle.shouldForward(line)
                guard decision.forward else { return }
                Task { @MainActor in
                    self?.logStreamLine(line, isTransientProgress: decision.isProgress)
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
        if zsignPath.isEmpty || !FileManager.default.isExecutableFile(atPath: zsignPath) {
            detectTools(forceReset: false)
        }
        guard !zsignPath.isEmpty else { statusText = "Движок подписи не найден"; return }

        let fm = FileManager.default
        let absIPA = URL(fileURLWithPath: ipaPath).standardizedFileURL.path
        let absP12 = URL(fileURLWithPath: p12Path).standardizedFileURL.path
        let absProv = URL(fileURLWithPath: provisionPath).standardizedFileURL.path
        guard fm.fileExists(atPath: absIPA), fm.fileExists(atPath: absP12), fm.fileExists(atPath: absProv) else {
            statusText = "Не найден один из указанных файлов (.ipa, .p12 или .mobileprovision)"
            return
        }

        let trimmedBundleId = customBundleId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBundleId.isEmpty && !CatalogParser.isValidBundleId(trimmedBundleId) {
            statusText = "Некорректный формат нового Bundle ID"
            return
        }

        let trimmedName = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.hasPrefix("-") {
            statusText = "Название приложения не должно начинаться с дефиса"
            return
        }

        let trimmedDylib = dylibPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let absDylib = trimmedDylib.isEmpty ? "" : URL(fileURLWithPath: trimmedDylib).standardizedFileURL.path
        if !absDylib.isEmpty && !fm.fileExists(atPath: absDylib) {
            statusText = "Указанный файл .dylib не найден на диске"
            return
        }

        let baseName = sanitizeFilenamePart(URL(fileURLWithPath: absIPA).deletingPathExtension().lastPathComponent)
        enqueueOperation(title: "Подпись «\(trimmedName.isEmpty ? baseName : trimmedName)»", subtitle: ".p12 сертификат") { [weak self] in
            guard let self else { return }
            if await ShellEngine.shared.isFairPlayEncrypted(ipaPath: absIPA) {
                self.statusText = "Это оригинальный файл App Store — выберите режим «Из App Store»"
                return
            }

            let fm = FileManager.default
            try? fm.createDirectory(at: self.downloadsDir, withIntermediateDirectories: true)
            let finalSignedURL = self.downloadsDir.appendingPathComponent("\(baseName)_signed.ipa")
            let partSignedURL = self.downloadsDir.appendingPathComponent(".\(baseName)_signed.\(UUID().uuidString.prefix(8)).part.ipa")
            let zsignTmp = fm.temporaryDirectory.appendingPathComponent("koffi_zsign_\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: zsignTmp, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer {
                try? fm.removeItem(at: partSignedURL)
                try? fm.removeItem(at: zsignTmp)
            }

            var args = ["-k", absP12, "-m", absProv, "-t", zsignTmp.path, "-o", partSignedURL.path]
            if !p12Password.isEmpty { args.append(contentsOf: ["-p", p12Password]) }
            if !trimmedBundleId.isEmpty { args.append(contentsOf: ["-b", trimmedBundleId]) }
            if !trimmedName.isEmpty { args.append(contentsOf: ["-n", trimmedName]) }
            if !absDylib.isEmpty { args.append(contentsOf: ["-l", absDylib]) }
            args.append(absIPA)

            self.statusText = "Подписываем «\(baseName)»..."
            let throttle = StreamLineThrottle()
            do {
                let res = try await ShellEngine.shared.run(self.zsignPath, args: args, timeout: .seconds(600)) { [weak self] line in
                    let decision = throttle.shouldForward(line)
                    guard decision.forward else { return }
                    Task { @MainActor in self?.logStreamLine(line, isTransientProgress: decision.isProgress) }
                }
                guard res.exitCode == 0 else {
                    self.statusText = ErrorDiagnostics.explainZsignError(res.stdout + "\n" + res.stderr)
                    return
                }
                let outSize = (try? fm.attributesOfItem(atPath: partSignedURL.path)[.size] as? Int64) ?? 0
                guard outSize > 0 else {
                    self.statusText = "Ошибка подписи — получен пустой файл .ipa"
                    return
                }
                try? fm.removeItem(at: finalSignedURL)
                try fm.moveItem(at: partSignedURL, to: finalSignedURL)

                await self.scanLocalLibrary()
                self.statusText = "Подписано!"
                if installAfter {
                    await self.installIPAInternal(
                        path: finalSignedURL.path,
                        displayName: trimmedName.isEmpty ? baseName : trimmedName,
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
        if sideloadCLIPath.isEmpty || !FileManager.default.isExecutableFile(atPath: sideloadCLIPath) {
            detectTools(forceReset: false)
        }
        guard !sideloadCLIPath.isEmpty else {
            statusText = "Установите emload или splice в Настройках → Для продвинутых"
            return
        }
        guard let udid = selectedDeviceUDID, CatalogParser.isValidDeviceUDID(udid) else {
            statusText = "Подключите iPhone кабелем к Mac"
            return
        }
        let absIPA = URL(fileURLWithPath: ipaPath).standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: absIPA) else {
            statusText = "Файл .ipa не найден на диске"
            return
        }
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanEmail.isEmpty, !cleanEmail.hasPrefix("-") else {
            statusText = "Укажите корректный email Apple Account"
            return
        }

        let appName = URL(fileURLWithPath: absIPA).deletingPathExtension().lastPathComponent
        enqueueOperation(title: "Подпись «\(appName)»", subtitle: isPaidDev ? "Developer (1 год)" : "7 дней") { [weak self] in
            guard let self else { return }
            if await ShellEngine.shared.isFairPlayEncrypted(ipaPath: absIPA) {
                self.statusText = "Это оригинальный файл App Store — выберите режим «Из App Store»"
                return
            }

            self.statusText = "Подписываем «\(appName)»..."
            let env = ["ANISETTE_SERVER": self.anisetteServerURL]
            var args = ["install", absIPA, "--udid", udid, "--apple-id", cleanEmail, "--password", password]
            let cleanCode = authCode.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanCode.isEmpty && !cleanCode.hasPrefix("-") {
                args.append(contentsOf: ["--code", cleanCode])
            }

            let throttle = StreamLineThrottle()
            do {
                let res = try await ShellEngine.shared.run(
                    self.sideloadCLIPath,
                    args: args,
                    envExtra: env,
                    timeout: .seconds(900)
                ) { [weak self] line in
                    let decision = throttle.shouldForward(line)
                    guard decision.forward else { return }
                    Task { @MainActor in self?.logStreamLine(line, isTransientProgress: decision.isProgress) }
                }
                if res.exitCode == 0 {
                    let days = isPaidDev ? 365 : 7
                    let record = SignedAppRecord(
                        appName: appName,
                        ipaPath: absIPA,
                        accountEmail: cleanEmail,
                        isPaidDev: isPaidDev,
                        signedAt: Date(),
                        expiresAt: Calendar.current.date(byAdding: .day, value: days, to: Date()) ?? Date()
                    )
                    // Обновляем существующую запись для того же приложения/аккаунта, не плодя дубликаты
                    self.signedRecords.removeAll {
                        $0.appName == appName && $0.accountEmail.lowercased() == cleanEmail.lowercased()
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
