import Foundation

struct CommandResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

final class ShellEngine: @unchecked Sendable {
    static let shared = ShellEngine()

    var bundledHelpersPath: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers").standardizedFileURL.path
    }

    private var searchPaths: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            bundledHelpersPath,
            "/opt/homebrew/bin",
            "\(home)/.local/bin",
            "\(home)/.cargo/bin",
            "/usr/local/bin",
            "/usr/bin"
        ]
    }

    func findBinary(_ name: String) -> String {
        for dir in searchPaths {
            let candidate = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return ""
    }

    private static let ansiRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\x1B\[[0-9;?]*[A-Za-z]"#
    )

    func stripANSI(_ input: String) -> String {
        guard input.contains("\u{001B}"), let regex = Self.ansiRegex else { return input }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, range: range, withTemplate: "")
    }

    func escapeUnzipPattern(_ entry: String) -> String {
        var out = ""
        out.reserveCapacity(entry.count + 8)
        for ch in entry {
            if ch == "[" || ch == "]" || ch == "*" || ch == "?" || ch == "\\" {
                out.append("\\")
            }
            out.append(ch)
        }
        return out
    }

    private final class ProcessControl: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false
        private var timedOut = false
        private var exited = false

        func attach(_ process: Process) -> Bool {
            lock.withLock {
                if cancelled || timedOut { return false }
                self.process = process
                return true
            }
        }

        func markExited() {
            lock.withLock {
                exited = true
            }
        }

        private func terminateWithEscalation(_ proc: Process) {
            guard proc.isRunning else { return }
            let pid = proc.processIdentifier
            proc.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) { [weak self] in
                let shouldKill: Bool = self?.lock.withLock {
                    guard let self else { return false }
                    return !self.exited && proc.isRunning
                } ?? false
                if shouldKill && pid > 0 {
                    kill(pid, SIGKILL)
                }
            }
        }

        func cancel() {
            let proc: Process? = lock.withLock {
                cancelled = true
                return exited ? nil : process
            }
            if let proc {
                terminateWithEscalation(proc)
            }
        }

        func markTimedOut() {
            let proc: Process? = lock.withLock {
                if cancelled { return nil }
                timedOut = true
                return exited ? nil : process
            }
            if let proc {
                terminateWithEscalation(proc)
            }
        }

        func terminateIfCancelled() {
            let proc: Process? = lock.withLock {
                (!exited && (cancelled || timedOut)) ? process : nil
            }
            if let proc {
                terminateWithEscalation(proc)
            }
        }

        var state: (cancelled: Bool, timedOut: Bool) {
            lock.withLock { (cancelled, timedOut) }
        }
    }

    private struct LineBuffer {
        private static let maxLineBytes = 64 * 1024
        private var buffer = Data()

        mutating func append(_ chunk: Data, stripANSI: (String) -> String, emit: (String) -> Void) {
            buffer.append(chunk)
            var cursor = buffer.startIndex
            while cursor < buffer.endIndex,
                  let sepIndex = buffer[cursor...].firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                if sepIndex > cursor {
                    let slice = buffer[cursor..<sepIndex]
                    let text = stripANSI(String(decoding: slice, as: UTF8.self))
                        .trimmingCharacters(in: .whitespaces)
                    if !text.isEmpty { emit(text) }
                }
                cursor = buffer.index(after: sepIndex)
            }
            if cursor > buffer.startIndex {
                buffer.removeSubrange(buffer.startIndex..<cursor)
            }
            // Защита от OOM на потоках без переводов строк
            if buffer.count > Self.maxLineBytes {
                let slice = buffer.prefix(Self.maxLineBytes)
                let text = stripANSI(String(decoding: slice, as: UTF8.self))
                    .trimmingCharacters(in: .whitespaces)
                buffer.removeAll(keepingCapacity: false)
                if !text.isEmpty { emit(text) }
            }
        }

        mutating func flush(stripANSI: (String) -> String, emit: (String) -> Void) {
            guard !buffer.isEmpty else { return }
            let text = stripANSI(String(decoding: buffer, as: UTF8.self))
                .trimmingCharacters(in: .whitespaces)
            buffer.removeAll(keepingCapacity: false)
            if !text.isEmpty { emit(text) }
        }
    }

    private func buildProcessEnvironment(extra: [String: String]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = "/opt/homebrew/bin:\(home)/.local/bin:/usr/local/bin:/usr/bin:/bin"
        env["NO_COLOR"] = "1"
        env["CLICOLOR"] = "0"
        env["TERM"] = "dumb"
        for (k, v) in extra { env[k] = v }
        return env
    }

    func run(
        _ executablePath: String,
        args: [String],
        envExtra: [String: String] = [:],
        stdinData: Data? = nil,
        timeout: Duration? = nil,
        onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> CommandResult {
        let control = ProcessControl()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: executablePath)
                    process.arguments = args
                    process.environment = self.buildProcessEnvironment(extra: envExtra)

                    let outPipe = Pipe()
                    let errPipe = Pipe()
                    let inPipe: Pipe? = stdinData != nil ? Pipe() : nil
                    process.standardOutput = outPipe
                    process.standardError = errPipe
                    if let inPipe {
                        process.standardInput = inPipe
                    }

                    guard control.attach(process) else {
                        try? outPipe.fileHandleForReading.close()
                        try? outPipe.fileHandleForWriting.close()
                        try? errPipe.fileHandleForReading.close()
                        try? errPipe.fileHandleForWriting.close()
                        try? inPipe?.fileHandleForReading.close()
                        try? inPipe?.fileHandleForWriting.close()
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    var timeoutWorkItem: DispatchWorkItem?
                    if let timeout {
                        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
                        if seconds > 0 {
                            let item = DispatchWorkItem {
                                control.markTimedOut()
                            }
                            timeoutWorkItem = item
                            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: item)
                        }
                    }

                    do {
                        try process.run()
                        try? outPipe.fileHandleForWriting.close()
                        try? errPipe.fileHandleForWriting.close()
                        if let inPipe {
                            try? inPipe.fileHandleForReading.close()
                        }
                    } catch {
                        timeoutWorkItem?.cancel()
                        try? outPipe.fileHandleForReading.close()
                        try? outPipe.fileHandleForWriting.close()
                        try? errPipe.fileHandleForReading.close()
                        try? errPipe.fileHandleForWriting.close()
                        try? inPipe?.fileHandleForReading.close()
                        try? inPipe?.fileHandleForWriting.close()
                        continuation.resume(throwing: error)
                        return
                    }

                    control.terminateIfCancelled()

                    let maxCaptureBytes = 32 * 1024 * 1024
                    let lock = NSLock()
                    var outData = Data()
                    var errData = Data()

                    let group = DispatchGroup()
                    let outHandle = outPipe.fileHandleForReading
                    let errHandle = errPipe.fileHandleForReading

                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        var lineBuffer = LineBuffer()
                        defer {
                            if let onLine {
                                lineBuffer.flush(stripANSI: self.stripANSI, emit: onLine)
                            }
                            try? outHandle.close()
                            group.leave()
                        }
                        while true {
                            let chunk = outHandle.availableData
                            if chunk.isEmpty { break }
                            lock.lock()
                            if outData.count < maxCaptureBytes {
                                let remaining = maxCaptureBytes - outData.count
                                outData.append(chunk.prefix(remaining))
                            }
                            lock.unlock()
                            if let onLine {
                                lineBuffer.append(chunk, stripANSI: self.stripANSI, emit: onLine)
                            }
                        }
                    }

                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        var lineBuffer = LineBuffer()
                        defer {
                            if let onLine {
                                lineBuffer.flush(stripANSI: self.stripANSI, emit: onLine)
                            }
                            try? errHandle.close()
                            group.leave()
                        }
                        while true {
                            let chunk = errHandle.availableData
                            if chunk.isEmpty { break }
                            lock.lock()
                            if errData.count < maxCaptureBytes {
                                let remaining = maxCaptureBytes - errData.count
                                errData.append(chunk.prefix(remaining))
                            }
                            lock.unlock()
                            if let onLine {
                                lineBuffer.append(chunk, stripANSI: self.stripANSI, emit: onLine)
                            }
                        }
                    }

                    if let inPipe {
                        if let stdinData {
                            try? inPipe.fileHandleForWriting.write(contentsOf: stdinData)
                        }
                        try? inPipe.fileHandleForWriting.close()
                    }

                    process.waitUntilExit()
                    control.markExited()
                    timeoutWorkItem?.cancel()

                    // Ограничиваем ожидание закрытия пайпов, чтобы дочерний демон, унаследовавший stdout/stderr, не подвесил очередь навсегда.
                    let drainSeconds: Double = (control.state.cancelled || control.state.timedOut) ? 0.5 : 2.0
                    _ = group.wait(timeout: .now() + drainSeconds)

                    let finalState = control.state
                    if finalState.cancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    if finalState.timedOut {
                        continuation.resume(throwing: NSError(
                            domain: "KOFFi.Shell",
                            code: Int(ETIMEDOUT),
                            userInfo: [NSLocalizedDescriptionKey: "Превышено время ожидания операции"]
                        ))
                        return
                    }

                    let (capturedOut, capturedErr) = lock.withLock { (outData, errData) }
                    let finalOut = self.stripANSI(String(decoding: capturedOut, as: UTF8.self))
                    let finalErr = self.stripANSI(String(decoding: capturedErr, as: UTF8.self))
                    continuation.resume(returning: CommandResult(
                        exitCode: process.terminationStatus,
                        stdout: finalOut,
                        stderr: finalErr
                    ))
                }
            }
        } onCancel: {
            control.cancel()
        }
    }

    // MARK: - Безопасное чтение ZIP / IPA в памяти (без записи на диск, защита от Zip-Slip, симлинков, Zip-Bomb и glob-подмены архива)

    /// Info-ZIP `/usr/bin/unzip` интерпретирует `[*]`, `?`, `[` и `]` в самом пути к архиву как glob-шаблон,
    /// что позволяет `App [12].ipa` незаметно открыть соседний `App 1.ipa`. Если путь содержит glob-символы,
    /// создаём временный симлинк с чистым UUID-именем на точный файл.
    func withSafeUnzipArchivePath<T>(for rawPath: String, body: (String) async throws -> T) async rethrows -> T {
        let absPath = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        let hasGlobChars = absPath.contains(where: { $0 == "[" || $0 == "]" || $0 == "*" || $0 == "?" })
        guard hasGlobChars else {
            return try await body(absPath)
        }
        let fm = FileManager.default
        let linkURL = fm.temporaryDirectory.appendingPathComponent("koffi_zip_\(UUID().uuidString).ipa")
        do {
            try fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: absPath)
        } catch {
            return try await body(absPath)
        }
        defer { try? fm.removeItem(at: linkURL) }
        return try await body(linkURL.path)
    }

    func listZipEntries(safeArchivePath: String, timeout: Duration = .seconds(20)) async throws -> [String] {
        let res = try await run("/usr/bin/unzip", args: ["-Z1", safeArchivePath], timeout: timeout)
        guard res.exitCode == 0 || !res.stdout.isEmpty else { return [] }
        return res.stdout.split(separator: "\n").map(String.init)
    }

    /// Извлекает один файл из архива через `unzip -p` напрямую в память с жёстким лимитом `maxBytes`.
    /// Никогда не создаёт файлов или симлинков на диске; при превышении `maxBytes` мгновенно завершает `unzip` и возвращает `nil`.
    func extractZipEntryData(
        safeArchivePath: String,
        entry: String,
        maxBytes: Int,
        timeout: Duration = .seconds(20)
    ) async -> Data? {
        guard maxBytes > 0, !entry.isEmpty, !entry.contains("..") else { return nil }
        let escapedEntry = escapeUnzipPattern(entry)
        let control = ProcessControl()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
                    process.arguments = ["-p", safeArchivePath, escapedEntry]
                    process.environment = self.buildProcessEnvironment(extra: [:])

                    let outPipe = Pipe()
                    process.standardOutput = outPipe
                    process.standardError = FileHandle.nullDevice

                    guard control.attach(process) else {
                        try? outPipe.fileHandleForReading.close()
                        try? outPipe.fileHandleForWriting.close()
                        continuation.resume(returning: nil)
                        return
                    }

                    let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
                    var timeoutItem: DispatchWorkItem?
                    if seconds > 0 {
                        let item = DispatchWorkItem { control.markTimedOut() }
                        timeoutItem = item
                        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: item)
                    }

                    do {
                        try process.run()
                        try? outPipe.fileHandleForWriting.close()
                    } catch {
                        timeoutItem?.cancel()
                        try? outPipe.fileHandleForReading.close()
                        try? outPipe.fileHandleForWriting.close()
                        continuation.resume(returning: nil)
                        return
                    }

                    control.terminateIfCancelled()

                    let outHandle = outPipe.fileHandleForReading
                    var collected = Data()
                    var exceededLimit = false

                    while true {
                        let chunk = outHandle.availableData
                        if chunk.isEmpty { break }
                        if collected.count + chunk.count > maxBytes {
                            exceededLimit = true
                            control.cancel()
                            break
                        }
                        collected.append(chunk)
                    }
                    try? outHandle.close()

                    process.waitUntilExit()
                    control.markExited()
                    timeoutItem?.cancel()

                    let st = control.state
                    if exceededLimit || st.cancelled || st.timedOut || process.terminationStatus != 0 || collected.isEmpty {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(returning: collected)
                    }
                }
            }
        } onCancel: {
            control.cancel()
        }
    }

    /// Проверяет FairPlay DRM исполняемого бинарника прямо в потоке `unzip -p`, не распаковывая сотни мегабайт на диск.
    private func isZipEntryMachOFairPlayEncrypted(
        safeArchivePath: String,
        binaryEntry: String,
        timeout: Duration = .seconds(25)
    ) async -> Bool {
        guard !binaryEntry.isEmpty, !binaryEntry.contains("..") else { return false }
        let escapedEntry = escapeUnzipPattern(binaryEntry)
        let control = ProcessControl()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
                    process.arguments = ["-p", safeArchivePath, escapedEntry]
                    process.environment = self.buildProcessEnvironment(extra: [:])

                    let outPipe = Pipe()
                    process.standardOutput = outPipe
                    process.standardError = FileHandle.nullDevice

                    guard control.attach(process) else {
                        try? outPipe.fileHandleForReading.close()
                        try? outPipe.fileHandleForWriting.close()
                        continuation.resume(returning: false)
                        return
                    }

                    let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
                    var timeoutItem: DispatchWorkItem?
                    if seconds > 0 {
                        let item = DispatchWorkItem { control.markTimedOut() }
                        timeoutItem = item
                        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: item)
                    }

                    do {
                        try process.run()
                        try? outPipe.fileHandleForWriting.close()
                    } catch {
                        timeoutItem?.cancel()
                        try? outPipe.fileHandleForReading.close()
                        try? outPipe.fileHandleForWriting.close()
                        continuation.resume(returning: false)
                        return
                    }

                    control.terminateIfCancelled()

                    let outHandle = outPipe.fileHandleForReading
                    let maxSliceWindow = Self.maxMachOHeaderBytes
                    let maxStreamOffset: UInt64 = 512 * 1024 * 1024 // защита от Zip-Bomb (512 МБ)
                    var streamOffset: UInt64 = 0
                    var initialBuf = Data()
                    initialBuf.reserveCapacity(min(maxSliceWindow, 65_536))

                    while initialBuf.count < maxSliceWindow {
                        let chunk = outHandle.availableData
                        if chunk.isEmpty { break }
                        streamOffset += UInt64(chunk.count)
                        initialBuf.append(chunk)
                    }

                    var isEncrypted = false
                    if let slices = Self.parseFatMachOSlices(from: initialBuf) {
                        let validSlices = slices
                            .filter { $0.offset >= 8 && $0.offset <= maxStreamOffset }
                            .sorted { $0.offset < $1.offset }

                        // Инвариант: carry содержит байты [carryStart ..< streamOffset]
                        var carry = initialBuf
                        var carryStart: UInt64 = 0

                        for idx in validSlices.indices {
                            if control.state.cancelled || control.state.timedOut { break }
                            let slice = validSlices[idx]
                            let nextOffset: UInt64? = (idx + 1 < validSlices.count) ? validSlices[idx + 1].offset : nil
                            var winLen = maxSliceWindow
                            if slice.size > 0 {
                                winLen = min(winLen, Int(min(slice.size, UInt64(maxSliceWindow))))
                            }
                            if let nextOffset, nextOffset > slice.offset {
                                winLen = min(winLen, Int(min(nextOffset - slice.offset, UInt64(maxSliceWindow))))
                            }
                            guard winLen >= 28 else { continue }
                            let targetEnd = slice.offset + UInt64(winLen)

                            var sliceBuf = Data()
                            sliceBuf.reserveCapacity(winLen)

                            // Забираем всё, что уже попало в carry
                            let carryEnd = carryStart + UInt64(carry.count)
                            if slice.offset < carryEnd && targetEnd > carryStart {
                                let overlapStart = max(slice.offset, carryStart)
                                let overlapEnd = min(targetEnd, carryEnd)
                                if overlapEnd > overlapStart {
                                    let localStart = Int(overlapStart - carryStart)
                                    let localEnd = Int(overlapEnd - carryStart)
                                    sliceBuf.append(carry[localStart..<localEnd])
                                }
                            }

                            // Дочитываем из пайпа до targetEnd, отбрасывая промежуточные мегабайты
                            while streamOffset < targetEnd && streamOffset <= maxStreamOffset {
                                let chunk = outHandle.availableData
                                if chunk.isEmpty { break }
                                let chunkStart = streamOffset
                                let chunkEnd = chunkStart + UInt64(chunk.count)
                                streamOffset = chunkEnd

                                if chunkEnd > slice.offset && chunkStart < targetEnd {
                                    let overlapStart = max(slice.offset, chunkStart)
                                    let overlapEnd = min(targetEnd, chunkEnd)
                                    let localStart = Int(overlapStart - chunkStart)
                                    let localEnd = Int(overlapEnd - chunkStart)
                                    sliceBuf.append(chunk[localStart..<localEnd])
                                }

                                // Сохраняем хвост чанка на случай, если следующий слайс начинается внутри него
                                if chunkEnd > targetEnd {
                                    let tailLocal = Int(targetEnd - chunkStart)
                                    carry = Data(chunk[tailLocal...])
                                    carryStart = targetEnd
                                } else {
                                    carry.removeAll(keepingCapacity: true)
                                    carryStart = streamOffset
                                }
                            }

                            if Self.checkMachOSliceData(sliceBuf) {
                                isEncrypted = true
                                break
                            }
                        }
                    } else {
                        isEncrypted = Self.checkMachOSliceData(initialBuf)
                    }

                    try? outHandle.close()
                    if process.isRunning {
                        process.terminate()
                    }
                    process.waitUntilExit()
                    control.markExited()
                    timeoutItem?.cancel()

                    let st = control.state
                    continuation.resume(returning: (!st.cancelled && !st.timedOut) ? isEncrypted : false)
                }
            }
        } onCancel: {
            control.cancel()
        }
    }

    private static func plistString(_ dict: [String: Any], key: String) -> String {
        if let s = dict[key] as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = dict[key] as? NSNumber { return n.stringValue }
        return ""
    }

    func inspectIPA(path: String, checkDRM: Bool = true) async -> InspectedIPAInfo {
        let fallbackName = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
        guard fileSize > 0 else {
            return InspectedIPAInfo(path: path, name: fallbackName, bundleId: "", version: "", minOS: "", fileSizeBytes: 0, isFairPlayEncrypted: false)
        }

        return await withSafeUnzipArchivePath(for: path) { safeArchive in
            do {
                let entries = try await listZipEntries(safeArchivePath: safeArchive, timeout: .seconds(20))
                guard let infoEntry = entries.first(where: {
                    $0.hasPrefix("Payload/") && $0.hasSuffix(".app/Info.plist")
                        && !$0.contains("..") && $0.split(separator: "/").count == 3
                }) else {
                    return InspectedIPAInfo(path: path, name: fallbackName, bundleId: "", version: "", minOS: "", fileSizeBytes: fileSize, isFairPlayEncrypted: false)
                }

                guard let plistData = await extractZipEntryData(
                    safeArchivePath: safeArchive,
                    entry: infoEntry,
                    maxBytes: 8 * 1024 * 1024,
                    timeout: .seconds(20)
                ),
                let plistDict = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any] else {
                    return InspectedIPAInfo(path: path, name: fallbackName, bundleId: "", version: "", minOS: "", fileSizeBytes: fileSize, isFairPlayEncrypted: false)
                }

                let displayName = Self.plistString(plistDict, key: "CFBundleDisplayName")
                let bundleName = Self.plistString(plistDict, key: "CFBundleName")
                let bundleId = Self.plistString(plistDict, key: "CFBundleIdentifier")
                let version = Self.plistString(plistDict, key: "CFBundleShortVersionString")
                let minOS = Self.plistString(plistDict, key: "MinimumOSVersion")

                var isEncrypted = false
                if checkDRM {
                    let execName = Self.plistString(plistDict, key: "CFBundleExecutable")
                    if !execName.isEmpty && !execName.contains("..") && !execName.contains("/") && !execName.contains("\\") {
                        let appDir = String(infoEntry.dropLast("/Info.plist".count))
                        let binaryEntry = "\(appDir)/\(execName)"
                        isEncrypted = await isZipEntryMachOFairPlayEncrypted(
                            safeArchivePath: safeArchive,
                            binaryEntry: binaryEntry,
                            timeout: .seconds(25)
                        )
                    }
                }

                let finalName = !displayName.isEmpty ? displayName : (!bundleName.isEmpty ? bundleName : fallbackName)
                return InspectedIPAInfo(
                    path: path,
                    name: finalName,
                    bundleId: bundleId,
                    version: version,
                    minOS: minOS,
                    fileSizeBytes: fileSize,
                    isFairPlayEncrypted: isEncrypted
                )
            } catch {
                return InspectedIPAInfo(path: path, name: fallbackName, bundleId: "", version: "", minOS: "", fileSizeBytes: fileSize, isFairPlayEncrypted: false)
            }
        }
    }

    func isFairPlayEncrypted(ipaPath: String) async -> Bool {
        await inspectIPA(path: ipaPath, checkDRM: true).isFairPlayEncrypted
    }

    // MARK: - Парсинг Mach-O (Thin 32/64 + Universal Fat 32/64)

    private static let maxMachOHeaderBytes = 262_144

    private static func readU32(_ buf: Data, at offset: Int, bigEndian: Bool = false) -> UInt32? {
        guard offset >= 0, offset + 4 <= buf.count else { return nil }
        let base = buf.startIndex + offset
        let b0 = UInt32(buf[base])
        let b1 = UInt32(buf[base + 1])
        let b2 = UInt32(buf[base + 2])
        let b3 = UInt32(buf[base + 3])
        return bigEndian
            ? ((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
            : (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24))
    }

    private static func readU64(_ buf: Data, at offset: Int, bigEndian: Bool = false) -> UInt64? {
        guard let hi = readU32(buf, at: offset, bigEndian: bigEndian),
              let lo = readU32(buf, at: offset + 4, bigEndian: bigEndian) else { return nil }
        return bigEndian
            ? ((UInt64(hi) << 32) | UInt64(lo))
            : ((UInt64(lo) << 32) | UInt64(hi))
    }

    private static func parseFatMachOSlices(from header: Data) -> [(offset: UInt64, size: UInt64)]? {
        guard header.count >= 28, let topMagic = readU32(header, at: 0) else { return nil }
        // 32-bit Fat Mach-O (FAT_MAGIC / FAT_CIGAM)
        if topMagic == 0xBEBAFECA || topMagic == 0xCAFEBABE {
            let isBE = (topMagic == 0xBEBAFECA)
            guard let nfat = readU32(header, at: 4, bigEndian: isBE) else { return [] }
            var slices: [(UInt64, UInt64)] = []
            for i in 0..<min(Int(nfat), 16) {
                let archEntry = 8 + i * 20
                if let off = readU32(header, at: archEntry + 8, bigEndian: isBE),
                   let sz = readU32(header, at: archEntry + 12, bigEndian: isBE) {
                    slices.append((UInt64(off), UInt64(sz)))
                }
            }
            return slices
        }
        // 64-bit Fat Mach-O (FAT_MAGIC_64 / FAT_CIGAM_64)
        if topMagic == 0xBFBAFECA || topMagic == 0xCAFEBABF {
            let isBE = (topMagic == 0xBFBAFECA)
            guard let nfat = readU32(header, at: 4, bigEndian: isBE) else { return [] }
            var slices: [(UInt64, UInt64)] = []
            for i in 0..<min(Int(nfat), 16) {
                let archEntry = 8 + i * 32
                if let off = readU64(header, at: archEntry + 8, bigEndian: isBE),
                   let sz = readU64(header, at: archEntry + 16, bigEndian: isBE) {
                    slices.append((off, sz))
                }
            }
            return slices
        }
        return nil
    }

    private static func checkMachOSliceData(_ sliceData: Data) -> Bool {
        guard sliceData.count >= 28, let magic = readU32(sliceData, at: 0) else { return false }
        let headerSize: Int
        let isBE: Bool
        switch magic {
        case 0xFEEDFACF:
            headerSize = 32; isBE = false
        case 0xCFFAEDFE:
            headerSize = 32; isBE = true
        case 0xFEEDFACE:
            headerSize = 28; isBE = false
        case 0xCEFAEDFE:
            headerSize = 28; isBE = true
        default:
            return false
        }

        guard let ncmds = readU32(sliceData, at: 16, bigEndian: isBE),
              let sizeofcmds = readU32(sliceData, at: 20, bigEndian: isBE) else { return false }

        let limitEnd = sizeofcmds > 0
            ? min(sliceData.count, headerSize + Int(min(sizeofcmds, UInt32(maxMachOHeaderBytes))))
            : sliceData.count

        var offset = headerSize
        for _ in 0..<min(ncmds, 2048) {
            guard offset + 8 <= limitEnd,
                  let cmd = readU32(sliceData, at: offset, bigEndian: isBE),
                  let cmdsize = readU32(sliceData, at: offset + 4, bigEndian: isBE),
                  cmdsize >= 8 else { break }
            // LC_ENCRYPTION_INFO (0x21, >= 20 байт) или LC_ENCRYPTION_INFO_64 (0x2C, >= 24 байт)
            if (cmd == 0x21 || cmd == 0x2C),
               cmdsize >= 20,
               offset + 20 <= limitEnd,
               let cryptid = readU32(sliceData, at: offset + 16, bigEndian: isBE),
               cryptid != 0 {
                return true
            }
            let nextOffset = offset + Int(cmdsize)
            if nextOffset <= offset || nextOffset > limitEnd { break }
            offset = nextOffset
        }
        return false
    }

    internal static func isMachOFairPlayEncrypted(atPath path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }

        func readChunk(at fileOffset: UInt64, maxLength: Int = maxMachOHeaderBytes) -> Data {
            do {
                try handle.seek(toOffset: fileOffset)
                return try handle.read(upToCount: maxLength) ?? Data()
            } catch {
                return Data()
            }
        }

        let header = readChunk(at: 0, maxLength: 4096)
        if let slices = parseFatMachOSlices(from: header) {
            for slice in slices {
                let sliceData = readChunk(at: slice.offset, maxLength: maxMachOHeaderBytes)
                if checkMachOSliceData(sliceData) {
                    return true
                }
            }
            return false
        }
        return checkMachOSliceData(readChunk(at: 0, maxLength: maxMachOHeaderBytes))
    }
}
