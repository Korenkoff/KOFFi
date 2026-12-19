import Foundation
import AppKit

extension AppState {
    internal func startDeviceMonitor() {
        // 1. Событийный USB-монитор через IOKit (~0% CPU в простое, мгновенная реакция на кабель)
        usbMonitor.start { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isBusy else { return }
                await self.refreshDevices(silent: true)
            }
        }

        // 2. Начальное обнаружение + редкий fallback (30 с, только когда приложение активно — для Wi-Fi устройств)
        fallbackPollTask?.cancel()
        fallbackPollTask = Task { [weak self] in
            guard let self else { return }
            await self.refreshDevices(silent: true)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { break }
                let appActive = NSApp?.isActive ?? false
                if appActive && !self.isBusy {
                    await self.refreshDevices(silent: true)
                }
            }
        }
    }

    /// Извлекает JSON-объект даже если в начале/конце stdout попали служебные строки логов (например `[WARNING] ...` или `{debug}`).
    internal nonisolated static func extractJSONObject(from raw: String) -> Any? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.first == "{", let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data), obj is [String: Any] {
            return obj
        }
        guard let end = raw.lastIndex(of: "}") else { return nil }
        var searchStart = raw.startIndex
        while searchStart <= end, let openIdx = raw[searchStart...end].firstIndex(of: "{") {
            let atLineStart: Bool = {
                if openIdx == raw.startIndex { return true }
                var idx = raw.index(before: openIdx)
                while true {
                    let ch = raw[idx]
                    if ch == "\n" || ch == "\r" { return true }
                    if ch != " " && ch != "\t" { return false }
                    if idx == raw.startIndex { return true }
                    idx = raw.index(before: idx)
                }
            }()
            if atLineStart,
               let data = String(raw[openIdx...end]).data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data), obj is [String: Any] {
                return obj
            }
            searchStart = raw.index(after: openIdx)
        }
        if let firstOpen = raw.firstIndex(of: "{"), firstOpen <= end,
           let data = String(raw[firstOpen...end]).data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data), obj is [String: Any] {
            return obj
        }
        return nil
    }

    /// Извлекает JSON-массив, устойчиво игнорируя префиксы вида `[INFO]` / `[WARNING]` перед реальным JSON.
    internal nonisolated static func extractJSONArray(from raw: String) -> [[String: Any]]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.first == "[", let data = trimmed.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            return arr
        }
        guard let end = raw.lastIndex(of: "]") else { return nil }
        var searchStart = raw.startIndex
        while searchStart <= end, let openIdx = raw[searchStart...end].firstIndex(of: "[") {
            if let data = String(raw[openIdx...end]).data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                return arr
            }
            searchStart = raw.index(after: openIdx)
        }
        return nil
    }

    public func selectDevice(udid: String) {
        guard CatalogParser.isValidDeviceUDID(udid), selectedDeviceUDID != udid else { return }
        selectedDeviceUDID = udid
        deviceStorage = nil
        deviceApps = []
        detailsAttemptedForUDID = nil
        Task { await loadDeviceDetails() }
    }

    public func refreshDevices(silent: Bool = false, forceReloadDetails: Bool = false) async {
        if pymobiledevice3Path.isEmpty || !FileManager.default.isExecutableFile(atPath: pymobiledevice3Path) {
            detectTools(forceReset: false)
        }
        guard !pymobiledevice3Path.isEmpty else { return }
        if isRefreshingDevices {
            if forceReloadDetails {
                needsReloadDeviceDetails = true
            }
            return
        }
        isRefreshingDevices = true
        defer { isRefreshingDevices = false }
        do {
            let res = try await ShellEngine.shared.run(pymobiledevice3Path, args: ["usbmux", "list"], timeout: .seconds(10))
            guard let array = Self.extractJSONArray(from: res.stdout) else {
                if !devices.isEmpty {
                    devices = []
                    deviceStorage = nil
                    deviceApps = []
                    detailsAttemptedForUDID = nil
                }
                return
            }
            // Дедупликация по UDID: если iPhone виден и по USB, и по Wi-Fi, оставляем USB.
            var byUDID: [String: ConnectedDevice] = [:]
            var order: [String] = []
            for item in array {
                let rawUDID = ((item["UniqueDeviceID"] as? String) ?? (item["Identifier"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard CatalogParser.isValidDeviceUDID(rawUDID) else { continue }
                let name = (item["DeviceName"] as? String) ?? (item["ProductType"] as? String) ?? "iPhone"
                let conn = (item["ConnectionType"] as? String) ?? "USB"
                let ver = (item["ProductVersion"] as? String) ?? "iOS"
                let dev = ConnectedDevice(udid: rawUDID, name: name, connectionType: conn, iosVersion: ver)
                if let existing = byUDID[rawUDID] {
                    if existing.connectionType.lowercased() != "usb" && conn.lowercased() == "usb" {
                        byUDID[rawUDID] = dev
                    }
                } else {
                    byUDID[rawUDID] = dev
                    order.append(rawUDID)
                }
            }
            let found = order.compactMap { byUDID[$0] }
            devices = found
            if selectedDeviceUDID == nil || !found.contains(where: { $0.udid == selectedDeviceUDID }) {
                selectedDeviceUDID = found.first?.udid
            }
            if let currentUDID = selectedDeviceUDID {
                if forceReloadDetails || needsReloadDeviceDetails || detailsAttemptedForUDID != currentUDID || (deviceApps.isEmpty && deviceStorage == nil) {
                    needsReloadDeviceDetails = false
                    await loadDeviceDetails()
                }
            } else {
                deviceStorage = nil
                deviceApps = []
                detailsAttemptedForUDID = nil
            }
        } catch {
            if !silent { log("Ошибка поиска устройств: \(error.localizedDescription)") }
        }
    }

    public func loadDeviceDetails() async {
        if isLoadingDeviceInfo {
            needsReloadDeviceDetails = true
            return
        }
        if pymobiledevice3Path.isEmpty || !FileManager.default.isExecutableFile(atPath: pymobiledevice3Path) {
            detectTools(forceReset: false)
        }
        guard !pymobiledevice3Path.isEmpty, let initialUDID = selectedDeviceUDID, CatalogParser.isValidDeviceUDID(initialUDID) else {
            deviceStorage = nil
            deviceApps = []
            return
        }
        isLoadingDeviceInfo = true
        defer { isLoadingDeviceInfo = false }

        repeat {
            needsReloadDeviceDetails = false
            guard let udid = selectedDeviceUDID, CatalogParser.isValidDeviceUDID(udid) else {
                deviceStorage = nil
                deviceApps = []
                return
            }

            var loadedStorage: DeviceStorageInfo?
            if let diskRes = try? await ShellEngine.shared.run(
                pymobiledevice3Path,
                args: ["lockdown", "info", "--udid", udid, "-d", "com.apple.disk_usage"],
                timeout: .seconds(15)
            ) {
                let stdout = diskRes.stdout
                loadedStorage = await Task.detached(priority: .userInitiated) {
                    guard let dict = AppState.extractJSONObject(from: stdout) as? [String: Any] else { return nil }
                    let total = (dict["TotalDiskCapacity"] as? NSNumber)?.int64Value
                        ?? (dict["TotalDataCapacity"] as? NSNumber)?.int64Value ?? 0
                    let avail = (dict["TotalDataAvailable"] as? NSNumber)?.int64Value
                        ?? (dict["AmountDataAvailable"] as? NSNumber)?.int64Value ?? 0
                    return total > 0 ? DeviceStorageInfo(totalBytes: total, availableBytes: avail) : nil
                }.value
            }
            guard selectedDeviceUDID == udid else { continue }
            if let loadedStorage {
                deviceStorage = loadedStorage
            }

            var appsRes = try? await ShellEngine.shared.run(
                pymobiledevice3Path,
                args: ["apps", "list", "--udid", udid, "--type", "User"],
                timeout: .seconds(25)
            )
            if appsRes == nil || appsRes?.exitCode != 0 {
                appsRes = try? await ShellEngine.shared.run(
                    pymobiledevice3Path,
                    args: ["apps", "list", "--udid", udid],
                    timeout: .seconds(25)
                )
            }
            guard selectedDeviceUDID == udid else { continue }

            if let out = appsRes?.stdout, !out.isEmpty {
                // Парсим потенциально многомегабайтный JSON со списком приложений строго вне главного потока
                var bundleToAppId: [String: String] = [:]
                bundleToAppId.reserveCapacity(availabilityByBundleId.count + catalog.count)
                for (k, entry) in availabilityByBundleId {
                    bundleToAppId[k] = entry.appId
                }
                for app in catalog {
                    for ed in app.editions where !ed.bundleId.isEmpty && !ed.appId.isEmpty {
                        let key = ed.bundleId.lowercased()
                        if bundleToAppId[key] == nil {
                            bundleToAppId[key] = ed.appId
                        }
                    }
                }
                let lookupMap = bundleToAppId
                let parsedApps: [DeviceInstalledApp]? = await Task.detached(priority: .userInitiated) {
                    guard let dict = AppState.extractJSONObject(from: out) as? [String: Any] else { return nil }
                    var parsed: [DeviceInstalledApp] = []
                    parsed.reserveCapacity(dict.count)
                    for (bundleId, val) in dict {
                        guard CatalogParser.isValidBundleId(bundleId),
                              let info = val as? [String: Any] else { continue }
                        if let appType = info["ApplicationType"] as? String, appType.lowercased() == "system" {
                            continue
                        }
                        let name = (info["CFBundleDisplayName"] as? String)
                            ?? (info["CFBundleName"] as? String)
                            ?? bundleId
                        let ver = (info["CFBundleShortVersionString"] as? String) ?? ""

                        var appId = ""
                        var extVerId = ""
                        var appleEmail = ""

                        if let meta = info["iTunesMetadata"] as? [String: Any] {
                            if let n = meta["itemId"] as? NSNumber { appId = String(n.int64Value) }
                            if let n = meta["softwareVersionExternalIdentifier"] as? NSNumber { extVerId = String(n.int64Value) }
                            if let e = meta["appleId"] as? String { appleEmail = e }
                        }
                        if appId.isEmpty {
                            appId = lookupMap[bundleId.lowercased()] ?? ""
                        }

                        parsed.append(DeviceInstalledApp(
                            name: name,
                            bundleId: bundleId,
                            version: ver,
                            appId: appId,
                            externalVersionId: extVerId,
                            appleAccountEmail: appleEmail
                        ))
                    }
                    return parsed.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                }.value

                guard selectedDeviceUDID == udid else { continue }
                if let parsedApps {
                    deviceApps = parsedApps
                }
            }
            if deviceStorage != nil || !deviceApps.isEmpty {
                detailsAttemptedForUDID = udid
            }
        } while needsReloadDeviceDetails
    }

    /// Удаляет установленное приложение с выбранного iPhone через pymobiledevice3 apps uninstall.
    public func uninstallDeviceApp(_ devApp: DeviceInstalledApp) {
        if pymobiledevice3Path.isEmpty || !FileManager.default.isExecutableFile(atPath: pymobiledevice3Path) {
            detectTools(forceReset: false)
        }
        guard !pymobiledevice3Path.isEmpty,
              let udid = selectedDeviceUDID,
              CatalogParser.isValidDeviceUDID(udid) else {
            statusText = "Подключите iPhone кабелем к Mac"
            return
        }
        guard CatalogParser.isValidBundleId(devApp.bundleId) else {
            statusText = "Некорректный Bundle ID приложения"
            return
        }
        let targetName = devices.first(where: { $0.udid == udid })?.name ?? "iPhone"
        enqueueOperation(title: "Удаление «\(devApp.name)»", subtitle: targetName) { [weak self] in
            guard let self else { return }
            self.statusText = "Удаляем «\(devApp.name)» с \(targetName)..."
            do {
                let res = try await ShellEngine.shared.run(
                    self.pymobiledevice3Path,
                    args: ["apps", "uninstall", "--udid", udid, "--", devApp.bundleId],
                    timeout: .seconds(45)
                ) { [weak self] line in
                    Task { @MainActor in self?.log(line) }
                }
                if res.exitCode == 0 {
                    self.deviceApps.removeAll { $0.bundleId == devApp.bundleId }
                    self.statusText = "«\(devApp.name)» удалено с \(targetName)"
                    await self.loadDeviceDetails()
                } else {
                    self.statusText = ErrorDiagnostics.explainInstallError(res.stdout + "\n" + res.stderr, deviceName: targetName)
                }
            } catch is CancellationError {
                self.statusText = "Удаление «\(devApp.name)» отменено"
            } catch {
                self.statusText = "Не удалось удалить «\(devApp.name)»: \(error.localizedDescription)"
            }
        }
    }

    public func exportDeviceAppAndTransfer(
        _ devApp: DeviceInstalledApp,
        targetDeviceUDID: String?,
        useExactInstalledVersion: Bool = false
    ) {
        let sourceName = devices.first(where: { $0.udid == selectedDeviceUDID })?.name ?? "iPhone"
        let versionHint = (useExactInstalledVersion && !devApp.externalVersionId.isEmpty) ? "v\(devApp.version)" : "последняя"
        enqueueOperation(title: "Выгрузка «\(devApp.name)»", subtitle: "\(sourceName) • \(versionHint)") { [weak self] in
            guard let self else { return }
            await self.performExportDeviceAppAndTransfer(
                devApp,
                sourceName: sourceName,
                targetDeviceUDID: targetDeviceUDID,
                useExactInstalledVersion: useExactInstalledVersion
            )
        }
    }

    private func performExportDeviceAppAndTransfer(
        _ devApp: DeviceInstalledApp,
        sourceName: String,
        targetDeviceUDID: String?,
        useExactInstalledVersion: Bool
    ) async {
        if !useExactInstalledVersion,
           let existing = existingLocalIPA(forBundleId: devApp.bundleId),
           FileManager.default.fileExists(atPath: existing.path) {
            let localIsOutdated: Bool = {
                if let upd = availableUpdate(for: devApp),
                   CatalogParser.isNewerVersion(upd.latestVersion, than: existing.version) {
                    return true
                }
                return false
            }()
            if !localIsOutdated {
                let ready = TransferReadyApp(
                    name: devApp.name,
                    bundleId: devApp.bundleId,
                    ipaPath: existing.path,
                    sourceDeviceName: sourceName,
                    exportedAt: Date()
                )
                transferQueue.removeAll { $0.ipaPath == ready.ipaPath }
                transferQueue.insert(ready, at: 0)

                if let targetUDID = targetDeviceUDID {
                    await installIPAInternal(path: existing.path, displayName: devApp.name, targetUDID: targetUDID)
                } else {
                    statusText = "«\(devApp.name)» готов к переносу — подключите другой iPhone"
                }
                return
            }
        }

        guard !ipatoolPath.isEmpty else {
            statusText = "Движок скачивания не найден"
            return
        }

        let loggedInAccounts = accounts.filter(\.hasStoredToken)
        let targetAccount: AppleAccountProfile?
        if !devApp.appleAccountEmail.isEmpty,
           let matched = loggedInAccounts.first(where: { $0.email.lowercased() == devApp.appleAccountEmail.lowercased() }) {
            targetAccount = matched
        } else {
            targetAccount = loggedInAccounts.first(where: { $0.id == activeAccountId })
        }

        guard let acc = targetAccount else {
            statusText = "Выберите активный Apple Account, чтобы выгрузить «\(devApp.name)»"
            return
        }

        let extVer = useExactInstalledVersion ? devApp.externalVersionId : ""
        statusText = "Выгружаем «\(devApp.name)» через «\(acc.label)»..."
        let downloadResult: DownloadAttemptResult
        do {
            downloadResult = try await KeychainVault.shared.withActiveSession(for: acc, ipatoolPath: ipatoolPath) { env in
                await attemptDownload(
                    appId: devApp.appId,
                    bundleId: devApp.bundleId,
                    externalVersionId: extVer,
                    region: acc.region,
                    tryAutoPurchase: false,
                    envExtra: env
                )
            }
        } catch is CancellationError {
            statusText = "Выгрузка «\(devApp.name)» отменена"
            return
        } catch let err as NSError where err.domain == "KOFFi.Vault" && err.code == 404 {
            markAccountTokenMissing(accountId: acc.id)
            statusText = "Токен «\(acc.label)» не найден — войдите в аккаунт заново"
            return
        } catch {
            statusText = "Не удалось активировать аккаунт «\(acc.label)»"
            return
        }

        let exportedPath: String
        switch downloadResult {
        case .success(let path):
            exportedPath = path
        case .cancelled:
            statusText = "Выгрузка «\(devApp.name)» отменена"
            return
        case .notOwned:
            let hint = devApp.appleAccountEmail.isEmpty ? "другой аккаунт" : devApp.appleAccountEmail
            statusText = "«\(devApp.name)» не найдено на «\(acc.label)» — переключитесь на \(hint)"
            return
        case .authExpired:
            statusText = "Сессия «\(acc.label)» истекла — войдите в аккаунт заново"
            return
        case .failed(let reason):
            statusText = "Не удалось выгрузить «\(devApp.name)»: \(reason)"
            return
        }

        recordOwnedInLibrary(
            account: acc,
            name: devApp.name,
            editionTitle: "С iPhone",
            appId: devApp.appId,
            bundleId: devApp.bundleId,
            category: "С iPhone",
            catalogAppId: nil,
            versionsCount: 1
        )
        await IconManager.shared.extractAndCacheIcon(fromIPA: exportedPath, cacheKey: "dev_\(devApp.bundleId)")
        await scanLocalLibrary()

        let ready = TransferReadyApp(
            name: devApp.name,
            bundleId: devApp.bundleId,
            ipaPath: exportedPath,
            sourceDeviceName: sourceName,
            exportedAt: Date()
        )
        transferQueue.removeAll { $0.ipaPath == ready.ipaPath }
        transferQueue.insert(ready, at: 0)

        if let targetUDID = targetDeviceUDID {
            await installIPAInternal(path: exportedPath, displayName: devApp.name, targetUDID: targetUDID)
        } else {
            statusText = "«\(devApp.name)» выгружено! Подключите второй iPhone и нажмите «Установить»"
        }
    }
}
