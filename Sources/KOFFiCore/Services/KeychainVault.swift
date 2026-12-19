import Foundation
import CryptoKit
import IOKit
import Darwin

public final class KeychainVault: @unchecked Sendable {
    public static let shared = KeychainVault()

    private let lock = NSLock()
    private var activeAccountId: UUID?
    private var didUseLegacyKeychainSlot: Bool = false
    private var isSlotBusy: Bool = false
    private var slotWaiters: [CheckedContinuation<Void, Never>] = []
    private var cachedVaultKey: SymmetricKey?
    private var fileStoreSupportCache: [String: Bool] = [:]

    private let legacyVaultService = "com.koffi.vault"
    private let fallbackServices = ["ipatool-rs", "ipatool"]
    private let vaultDir: URL
    private let sessionsRootDir: URL

    private init() {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let rootKoffiDir = base.appendingPathComponent("KOFFi", isDirectory: true)
        try? fm.createDirectory(at: rootKoffiDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rootKoffiDir.path)

        let dir = rootKoffiDir.appendingPathComponent("Vault", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        self.vaultDir = dir
        self.sessionsRootDir = dir.appendingPathComponent(".sessions", isDirectory: true)
    }

    private func vaultFileURL(for accountId: UUID) -> URL {
        vaultDir.appendingPathComponent("\(accountId.uuidString).vault")
    }

    // MARK: - Атомарная запись файлов с правами 0600 с момента создания inode

    internal static func writeSecureAtomic(_ data: Data, to dest: URL) throws {
        let fm = FileManager.default
        let dir = dest.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let tmpURL = dir.appendingPathComponent(".\(dest.lastPathComponent).tmp.\(UUID().uuidString)")
        let fd = Darwin.open(tmpURL.path, O_CREAT | O_WRONLY | O_EXCL, mode_t(0o600))
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "Не удалось создать защищённый файл"])
        }

        do {
            try data.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress, rawBuf.count > 0 else { return }
                var writtenTotal = 0
                while writtenTotal < rawBuf.count {
                    let n = Darwin.write(fd, base.advanced(by: writtenTotal), rawBuf.count - writtenTotal)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    }
                    writtenTotal += n
                }
            }
            _ = Darwin.fchmod(fd, mode_t(0o600))
            _ = Darwin.fsync(fd)
            _ = Darwin.close(fd)
        } catch {
            _ = Darwin.close(fd)
            try? fm.removeItem(at: tmpURL)
            throw error
        }

        if Darwin.rename(tmpURL.path, dest.path) != 0 {
            let errCode = Int(errno)
            try? fm.removeItem(at: tmpURL)
            throw NSError(domain: NSPOSIXErrorDomain, code: errCode, userInfo: [NSLocalizedDescriptionKey: "Не удалось сохранить защищённый файл"])
        }
    }

    /// Удаляет открытый пароль ("password") из JSON-сессии ipatool-rs, оставляя только сессионные токены (password_token, DSID, cookies).
    internal static func sanitizeCredentialJSONData(_ rawData: Data) -> Data {
        guard !rawData.isEmpty,
              let obj = try? JSONSerialization.jsonObject(with: rawData),
              var dict = obj as? [String: Any] else {
            return rawData
        }
        guard dict.keys.contains("password") else { return rawData }
        dict.removeValue(forKey: "password")
        if let clean = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]) {
            return clean
        }
        return rawData
    }

    // MARK: - Локальное шифрование AES-GCM с привязкой к Mac

    private func hardwareMachineUUID() -> String {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return "koffi-host-\(NSUserName())" }
        defer { IOObjectRelease(service) }
        if let uuid = IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String, !uuid.isEmpty {
            return uuid
        }
        return "koffi-host-\(NSUserName())"
    }

    private func deriveVaultKey() throws -> SymmetricKey {
        try lock.withLock {
            if let existingKey = cachedVaultKey {
                return existingKey
            }

            let saltURL = vaultDir.appendingPathComponent(".salt")
            let salt: Data
            if let existing = try? Data(contentsOf: saltURL), existing.count == 32 {
                salt = existing
            } else {
                var bytes = [UInt8](repeating: 0, count: 32)
                let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
                guard status == errSecSuccess else {
                    throw NSError(domain: "KOFFi.Vault", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Не удалось сгенерировать ключ сейфа"])
                }
                let generated = Data(bytes)
                try Self.writeSecureAtomic(generated, to: saltURL)
                salt = generated
            }

            let seed = Data("\(hardwareMachineUUID())::\(NSUserName())::com.korenkoff.koffi.v2".utf8)
            let derived = HKDF<SHA256>.deriveKey(
                inputKeyMaterial: SymmetricKey(data: seed),
                salt: salt,
                info: Data("koffi-local-vault-aes-gcm".utf8),
                outputByteCount: 32
            )
            cachedVaultKey = derived
            return derived
        }
    }

    private func writeToLocalVault(_ tokenData: Data, for accountId: UUID) throws {
        let sanitized = Self.sanitizeCredentialJSONData(tokenData)
        let key = try deriveVaultKey()
        let sealed = try AES.GCM.seal(sanitized, using: key)
        guard let combined = sealed.combined else {
            throw NSError(domain: "KOFFi.Vault", code: 2, userInfo: [NSLocalizedDescriptionKey: "Ошибка шифрования токена"])
        }
        let dest = vaultFileURL(for: accountId)
        try Self.writeSecureAtomic(combined, to: dest)
    }

    private func readFromLocalVault(for accountId: UUID) -> Data? {
        let url = vaultFileURL(for: accountId)
        guard let combined = try? Data(contentsOf: url), !combined.isEmpty else { return nil }
        guard let key = try? deriveVaultKey(),
              let box = try? AES.GCM.SealedBox(combined: combined),
              let plain = try? AES.GCM.open(box, using: key),
              !plain.isEmpty else {
            return nil
        }
        return Self.sanitizeCredentialJSONData(plain)
    }

    // MARK: - Работа с /usr/bin/security

    private func runSecurity(args: [String], stdinText: String? = nil) -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = args

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let inPipe: Pipe? = stdinText != nil ? Pipe() : nil
        if let inPipe {
            proc.standardInput = inPipe
        }

        do {
            try proc.run()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
            try? inPipe?.fileHandleForReading.close()
        } catch {
            try? outPipe.fileHandleForReading.close()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForWriting.close()
            try? inPipe?.fileHandleForReading.close()
            try? inPipe?.fileHandleForWriting.close()
            return (-1, "", error.localizedDescription)
        }

        let ioLock = NSLock()
        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()
        let outHandle = outPipe.fileHandleForReading
        let errHandle = errPipe.fileHandleForReading

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                try? outHandle.close()
                group.leave()
            }
            let data = outHandle.readDataToEndOfFile()
            ioLock.withLock { outData = data }
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                try? errHandle.close()
                group.leave()
            }
            let data = errHandle.readDataToEndOfFile()
            ioLock.withLock { errData = data }
        }

        if let stdinText, let inPipe {
            if let data = stdinText.data(using: .utf8) {
                try? inPipe.fileHandleForWriting.write(contentsOf: data)
            }
            try? inPipe.fileHandleForWriting.close()
        }

        proc.waitUntilExit()
        _ = group.wait(timeout: .now() + 2.0)

        let (capturedOut, capturedErr) = ioLock.withLock { (outData, errData) }
        return (
            proc.terminationStatus,
            String(decoding: capturedOut, as: UTF8.self),
            String(decoding: capturedErr, as: UTF8.self)
        )
    }

    private func sanitizeInteractiveArg(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"[\r\n"\\`$]"#, with: "", options: .regularExpression)
    }

    private func decodeHexIfNeeded(_ raw: String) -> Data {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            return Data(trimmed.utf8)
        }
        if trimmed.count >= 4 && trimmed.count % 2 == 0 && trimmed.allSatisfy({ $0.isHexDigit }) {
            var bytes = Data()
            bytes.reserveCapacity(trimmed.count / 2)
            var idx = trimmed.startIndex
            while idx < trimmed.endIndex {
                let next = trimmed.index(idx, offsetBy: 2)
                if let b = UInt8(trimmed[idx..<next], radix: 16) {
                    bytes.append(b)
                }
                idx = next
            }
            if !bytes.isEmpty { return bytes }
        }
        return Data(trimmed.utf8)
    }

    private static let acctAttrRegex = try? NSRegularExpression(pattern: #""acct"<blob>="([^"]+)""#)

    private func parseAccountAttr(from metadataOutput: String) -> String? {
        guard let regex = Self.acctAttrRegex,
              let match = regex.firstMatch(in: metadataOutput, range: NSRange(metadataOutput.startIndex..., in: metadataOutput)),
              let range = Range(match.range(at: 1), in: metadataOutput) else {
            return nil
        }
        return String(metadataOutput[range])
    }

    private func migrateFromLegacyKeychainIfPresent(accountId: UUID) -> Data? {
        let probe = runSecurity(args: ["find-generic-password", "-s", legacyVaultService, "-a", accountId.uuidString])
        guard probe.exitCode == 0 else { return nil }

        let read = runSecurity(args: ["find-generic-password", "-s", legacyVaultService, "-a", accountId.uuidString, "-w"])
        guard read.exitCode == 0 else { return nil }
        let trimmed = read.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let data = decodeHexIfNeeded(trimmed)
        if (try? writeToLocalVault(data, for: accountId)) != nil {
            _ = runSecurity(args: ["delete-generic-password", "-s", legacyVaultService, "-a", accountId.uuidString])
        }
        return Self.sanitizeCredentialJSONData(data)
    }

    private func deleteAllKeychainItems(service: String) {
        for _ in 0..<10 {
            let res = runSecurity(args: ["delete-generic-password", "-s", service])
            if res.exitCode != 0 { break }
        }
    }

    // MARK: - Изолированные файловые сессии для ipatool-rs >= 0.3.0 (без системных окон Keychain)

    private static let fileStoreMarker = Data("IPATOOL_CREDENTIAL_STORE".utf8)

    func supportsFileCredentialStore(ipatoolPath: String) async -> Bool {
        guard !ipatoolPath.isEmpty else { return false }
        let mtime = (try? FileManager.default.attributesOfItem(atPath: ipatoolPath)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let cacheKey = "\(ipatoolPath)::\(Int64(mtime))"
        if let cached = lock.withLock({ fileStoreSupportCache[cacheKey] }) {
            return cached
        }

        // Быстрая и 100% точная проверка бинарника: отличает ipatool-rs >= 0.3.0 от Go-версии majd/ipatool 2.x без лишнего спавна процессов.
        let binaryCheck: Bool? = await Task.detached(priority: .userInitiated) {
            let url = URL(fileURLWithPath: ipatoolPath)
            guard let mapped = try? Data(contentsOf: url, options: [.mappedIfSafe]), !mapped.isEmpty else {
                return nil
            }
            return mapped.firstRange(of: Self.fileStoreMarker) != nil
        }.value

        let supported: Bool
        if let binaryCheck {
            supported = binaryCheck
        } else if let res = try? await ShellEngine.shared.run(ipatoolPath, args: ["--version"], timeout: .seconds(5)),
                  res.exitCode == 0 {
            let text = res.stdout + " " + res.stderr
            if let range = text.range(of: #"(\d+)\.(\d+)"#, options: .regularExpression) {
                let parts = text[range].split(separator: ".").compactMap { Int($0) }
                // ipatool-rs имеет версии 0.3+ / 1.x; дополнительно проверяем наличие подкоманды `version`
                if parts.count >= 2 && (parts[0] == 0 ? parts[1] >= 3 : true),
                   let helpRes = try? await ShellEngine.shared.run(ipatoolPath, args: ["--help"], timeout: .seconds(5)) {
                    supported = (helpRes.stdout + helpRes.stderr).contains("version")
                } else {
                    supported = false
                }
            } else {
                supported = false
            }
        } else {
            supported = false
        }

        lock.withLock { fileStoreSupportCache[cacheKey] = supported }
        return supported
    }

    private func createIsolatedSessionHome(initialTokenData: Data?) throws -> (homeURL: URL, credsURL: URL) {
        let fm = FileManager.default
        let realHome = fm.homeDirectoryForCurrentUser
        let realIpatoolDir = realHome.appendingPathComponent(".ipatool", isDirectory: true)
        let realAdiDir = realIpatoolDir.appendingPathComponent("adi", isDirectory: true)
        let realCacheDir = realIpatoolDir.appendingPathComponent("cache", isDirectory: true)
        try? fm.createDirectory(at: realIpatoolDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.createDirectory(at: realAdiDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.createDirectory(at: realCacheDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: realIpatoolDir.path)

        try fm.createDirectory(at: sessionsRootDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sessionsRootDir.path)

        let sessionHome = sessionsRootDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let ipatoolDir = sessionHome.appendingPathComponent(".ipatool", isDirectory: true)
        try fm.createDirectory(at: sessionHome, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: ipatoolDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sessionHome.path)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ipatoolDir.path)

        // Переиспользуем кэш ADI/SAP из ~/.ipatool через симлинки (не скачиваем заново)
        try? fm.createSymbolicLink(at: ipatoolDir.appendingPathComponent("adi"), withDestinationURL: realAdiDir)
        try? fm.createSymbolicLink(at: ipatoolDir.appendingPathComponent("cache"), withDestinationURL: realCacheDir)

        let credsURL = ipatoolDir.appendingPathComponent("credentials.json")
        if let initialTokenData {
            try Self.writeSecureAtomic(Self.sanitizeCredentialJSONData(initialTokenData), to: credsURL)
        }
        return (sessionHome, credsURL)
    }

    private func wipeRegularFileInPlace(_ fileURL: URL) {
        guard let vals = try? fileURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]),
              vals.isSymbolicLink != true,
              vals.isRegularFile == true else {
            return
        }
        let size = min(max(vals.fileSize ?? 0, 0), 65_536)
        guard size > 0, let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        try? handle.seek(toOffset: 0)
        try? handle.write(contentsOf: Data(repeating: 0, count: size))
        try? handle.synchronize()
        try? handle.truncate(atOffset: 0)
    }

    private func destroyIsolatedSessionHome(_ homeURL: URL) {
        let fm = FileManager.default
        let ipatoolDir = homeURL.appendingPathComponent(".ipatool", isDirectory: true)
        if let items = try? fm.contentsOfDirectory(
            at: ipatoolDir,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        ) {
            for item in items {
                wipeRegularFileInPlace(item)
            }
        } else {
            wipeRegularFileInPlace(ipatoolDir.appendingPathComponent("credentials.json"))
        }
        try? fm.removeItem(at: homeURL)
    }

    private func cleanupAllIsolatedSessionsSync() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: sessionsRootDir, includingPropertiesForKeys: nil) else {
            return
        }
        for entry in entries {
            destroyIsolatedSessionHome(entry)
        }
        try? fm.removeItem(at: sessionsRootDir)
    }

    // MARK: - Публичный API

    func isSessionActive(for accountId: UUID) -> Bool {
        lock.withLock { activeAccountId == accountId }
    }

    func hasStoredSession(for accountId: UUID) -> Bool {
        if readFromLocalVault(for: accountId) != nil { return true }
        return migrateFromLegacyKeychainIfPresent(accountId: accountId) != nil
    }

    func hasStoredSessionAsync(for accountId: UUID) async -> Bool {
        await Task.detached(priority: .userInitiated) { [weak self] in
            self?.hasStoredSession(for: accountId) ?? false
        }.value
    }

    public func clearActiveIpatoolSlotSync(forceKeychainCleanup: Bool = false) {
        cleanupAllIsolatedSessionsSync()
        let shouldTouchKeychain = lock.withLock { forceKeychainCleanup || didUseLegacyKeychainSlot || activeAccountId != nil }
        if shouldTouchKeychain {
            for svc in fallbackServices {
                deleteAllKeychainItems(service: svc)
            }
        }
        lock.withLock {
            activeAccountId = nil
            didUseLegacyKeychainSlot = false
        }
    }

    func clearActiveIpatoolSlot(forceKeychainCleanup: Bool = false) async {
        await Task.detached(priority: .userInitiated) { [weak self] in
            self?.clearActiveIpatoolSlotSync(forceKeychainCleanup: forceKeychainCleanup)
        }.value
    }

    /// Очищает осиротевший временный слот после аварийного завершения, не мешая активной операции.
    func clearOrphanedSlotOnStartup() async {
        let shouldClean = lock.withLock { !isSlotBusy && slotWaiters.isEmpty }
        guard shouldClean else { return }
        await withExclusiveSlot {
            await clearActiveIpatoolSlot(forceKeychainCleanup: true)
        }
    }

    private func acquireSlot() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let acquiredImmediately = lock.withLock { () -> Bool in
                if !isSlotBusy {
                    isSlotBusy = true
                    return true
                }
                slotWaiters.append(continuation)
                return false
            }
            if acquiredImmediately {
                continuation.resume()
            }
        }
    }

    private func releaseSlot() {
        let nextWaiter: CheckedContinuation<Void, Never>? = lock.withLock {
            if !slotWaiters.isEmpty {
                return slotWaiters.removeFirst()
            }
            isSlotBusy = false
            return nil
        }
        nextWaiter?.resume()
    }

    /// Сериализует доступ к общему временному слоту ipatool в системной Связке ключей.
    func withExclusiveSlot<T>(operation: () async throws -> T) async rethrows -> T {
        await acquireSlot()
        do {
            let result = try await operation()
            releaseSlot()
            return result
        } catch {
            releaseSlot()
            throw error
        }
    }

    /// Заранее создаёт пустой слот с флагом -A, чтобы ipatool auth login обновил его на месте
    /// с сохранением открытого ACL — тогда захват токена пройдёт без единого окна пароля.
    func prepareSlotForLogin(email: String) async {
        await Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.didUseLegacyKeychainSlot = true }
            for svc in self.fallbackServices {
                self.deleteAllKeychainItems(service: svc)
            }
            let safeEmail = self.sanitizeInteractiveArg(email)
            var cmd = "add-generic-password -A -U -s \"ipatool-rs\" -a \"account\" -w \"\"\n"
            if !safeEmail.isEmpty && safeEmail != "account" {
                cmd += "add-generic-password -A -U -s \"ipatool-rs\" -a \"\(safeEmail)\" -w \"\"\n"
            }
            _ = self.runSecurity(args: ["-i"], stdinText: cmd)
            self.lock.withLock {
                self.activeAccountId = nil
            }
        }.value
    }

    func captureActiveIpatoolSession(for accountId: UUID, email: String) async throws -> (saved: Bool, service: String, account: String) {
        try await Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return (false, "ipatool-rs", "account") }

            var candidates: [(svc: String, acct: String)] = []
            var seen = Set<String>()

            func appendCandidate(_ svc: String, _ acct: String) {
                guard !acct.isEmpty else { return }
                let key = "\(svc)::\(acct)"
                if seen.insert(key).inserted {
                    candidates.append((svc, acct))
                }
            }

            for svc in self.fallbackServices {
                for acct in ["account", email] where !acct.isEmpty {
                    let probe = self.runSecurity(args: ["find-generic-password", "-s", svc, "-a", acct])
                    if probe.exitCode == 0 {
                        appendCandidate(svc, acct)
                    }
                }
                let anyProbe = self.runSecurity(args: ["find-generic-password", "-s", svc])
                if anyProbe.exitCode == 0, let parsedAcct = self.parseAccountAttr(from: anyProbe.stdout) {
                    appendCandidate(svc, parsedAcct)
                }
            }

            var captured: (data: Data, svc: String, acct: String)?
            for item in candidates {
                let read = self.runSecurity(args: ["find-generic-password", "-s", item.svc, "-a", item.acct, "-w"])
                let trimmed = read.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                if read.exitCode == 0, !trimmed.isEmpty {
                    captured = (self.decodeHexIfNeeded(trimmed), item.svc, item.acct)
                    break
                }
            }

            guard let captured else {
                for svc in self.fallbackServices { self.deleteAllKeychainItems(service: svc) }
                return (false, "ipatool-rs", "account")
            }

            try self.writeToLocalVault(captured.data, for: accountId)
            _ = self.runSecurity(args: ["delete-generic-password", "-s", self.legacyVaultService, "-a", accountId.uuidString])

            // Сразу очищаем временные слоты из системной связки ключей
            for svc in self.fallbackServices {
                self.deleteAllKeychainItems(service: svc)
            }
            self.lock.withLock {
                self.activeAccountId = nil
            }

            return (true, captured.svc, captured.acct)
        }.value
    }

    func activateSession(for profile: AppleAccountProfile) async throws {
        try await Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }

            let tokenData = self.readFromLocalVault(for: profile.id)
                ?? self.migrateFromLegacyKeychainIfPresent(accountId: profile.id)

            guard let tokenData, !tokenData.isEmpty else {
                throw NSError(
                    domain: "KOFFi.Vault",
                    code: 404,
                    userInfo: [NSLocalizedDescriptionKey: "Токен аккаунта не найден — войдите в аккаунт заново"]
                )
            }

            let svc = profile.keychainService.isEmpty ? "ipatool-rs" : profile.keychainService
            let acct = profile.keychainAccount.isEmpty ? "account" : profile.keychainAccount
            let safeSvc = self.sanitizeInteractiveArg(svc)
            let safeAcct = self.sanitizeInteractiveArg(acct)
            let hexToken = tokenData.map { String(format: "%02x", $0) }.joined()

            self.deleteAllKeychainItems(service: safeSvc)
            for other in self.fallbackServices where other != safeSvc {
                self.deleteAllKeychainItems(service: other)
            }

            // Временный слот с -A: ad-hoc ipatool читает его без системного окна пароля,
            // а после завершения команды слот сразу удаляется.
            let cmd = "add-generic-password -A -U -s \"\(safeSvc)\" -a \"\(safeAcct)\" -X \(hexToken)\n"
            let res = self.runSecurity(args: ["-i"], stdinText: cmd)
            guard res.exitCode == 0 else {
                throw NSError(
                    domain: "KOFFi.Vault",
                    code: Int(res.exitCode),
                    userInfo: [NSLocalizedDescriptionKey: res.stderr.isEmpty ? "Не удалось активировать сессию" : res.stderr]
                )
            }

            self.lock.withLock {
                self.didUseLegacyKeychainSlot = true
                self.activeAccountId = profile.id
            }
        }.value
    }

    func saveCapturedToken(_ tokenData: Data, for accountId: UUID) async throws {
        try await Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            try self.writeToLocalVault(tokenData, for: accountId)
            _ = self.runSecurity(args: ["delete-generic-password", "-s", self.legacyVaultService, "-a", accountId.uuidString])
        }.value
    }

    /// Выполняет вход ipatool >= 0.3.0 в изолированной временной папке с IPATOOL_CREDENTIAL_STORE=file
    /// (вообще без обращений к системной Связке ключей и окон пароля macOS).
    func withFileLoginSession<T>(
        operation: ([String: String]) async throws -> T
    ) async throws -> (result: T, tokenData: Data?) {
        let (homeURL, credsURL) = try await Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else {
                throw NSError(domain: "KOFFi.Vault", code: 1, userInfo: [NSLocalizedDescriptionKey: "Хранилище недоступно"])
            }
            return try self.createIsolatedSessionHome(initialTokenData: nil)
        }.value

        let env = [
            "IPATOOL_CREDENTIAL_STORE": "file",
            "HOME": homeURL.path
        ]

        do {
            let result = try await operation(env)
            let captured: Data? = await Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else { return nil }
                let raw = try? Data(contentsOf: credsURL)
                self.destroyIsolatedSessionHome(homeURL)
                guard let raw, !raw.isEmpty else { return nil }
                return Self.sanitizeCredentialJSONData(raw)
            }.value
            return (result, captured)
        } catch {
            await Task.detached(priority: .userInitiated) { [weak self] in
                self?.destroyIsolatedSessionHome(homeURL)
            }.value
            throw error
        }
    }

    /// Выполняет операцию ipatool с активной сессией аккаунта.
    /// Для ipatool >= 0.3.0 использует изолированный файловый режим (IPATOOL_CREDENTIAL_STORE=file) — 0 системных окон пароля macOS.
    /// Для старых версий ipatool < 0.3.0 сохраняет резервный режим через временный слот Keychain.
    func withActiveSession<T>(
        for profile: AppleAccountProfile,
        ipatoolPath: String,
        operation: ([String: String]) async throws -> T
    ) async throws -> T {
        if await supportsFileCredentialStore(ipatoolPath: ipatoolPath) {
            let (homeURL, credsURL, originalData) = try await Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else {
                    throw NSError(domain: "KOFFi.Vault", code: 1, userInfo: [NSLocalizedDescriptionKey: "Хранилище недоступно"])
                }
                let tokenData = self.readFromLocalVault(for: profile.id)
                    ?? self.migrateFromLegacyKeychainIfPresent(accountId: profile.id)
                guard let tokenData, !tokenData.isEmpty else {
                    throw NSError(
                        domain: "KOFFi.Vault",
                        code: 404,
                        userInfo: [NSLocalizedDescriptionKey: "Токен аккаунта не найден — войдите в аккаунт заново"]
                    )
                }
                let created = try self.createIsolatedSessionHome(initialTokenData: tokenData)
                return (created.homeURL, created.credsURL, tokenData)
            }.value

            let env = [
                "IPATOOL_CREDENTIAL_STORE": "file",
                "HOME": homeURL.path
            ]

            func finalizeFileSession() async {
                await Task.detached(priority: .userInitiated) { [weak self] in
                    guard let self else { return }
                    // Если ipatool обновил (refreshed) токен в credentials.json — сохраним его обратно в сейф без поля password
                    if let rawUpdated = try? Data(contentsOf: credsURL),
                       !rawUpdated.isEmpty,
                       (try? JSONSerialization.jsonObject(with: rawUpdated)) != nil {
                        let sanitized = Self.sanitizeCredentialJSONData(rawUpdated)
                        if sanitized != originalData {
                            try? self.writeToLocalVault(sanitized, for: profile.id)
                        }
                    }
                    self.destroyIsolatedSessionHome(homeURL)
                }.value
            }

            do {
                let result = try await operation(env)
                await finalizeFileSession()
                return result
            } catch {
                await finalizeFileSession()
                throw error
            }
        }

        return try await withExclusiveSlot {
            do {
                try await activateSession(for: profile)
                let result = try await operation([:])
                await clearActiveIpatoolSlot()
                return result
            } catch {
                await clearActiveIpatoolSlot()
                throw error
            }
        }
    }

    func deleteAccountData(accountId: UUID) {
        let vaultURL = vaultFileURL(for: accountId)
        wipeRegularFileInPlace(vaultURL)
        try? FileManager.default.removeItem(at: vaultURL)
        lock.withLock {
            if activeAccountId == accountId {
                activeAccountId = nil
            }
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            _ = self.runSecurity(args: ["delete-generic-password", "-s", self.legacyVaultService, "-a", accountId.uuidString])
        }
    }
}
