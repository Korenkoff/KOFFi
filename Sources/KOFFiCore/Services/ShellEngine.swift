import Foundation

struct CommandResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

final class ShellEngine: @unchecked Sendable {
    static let shared = ShellEngine()

    private let searchPaths: [String] = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let bundledHelpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers").path
        return [
            bundledHelpers,
            "/opt/homebrew/bin",
            "\(home)/.local/bin",
            "\(home)/.cargo/bin",
            "/usr/local/bin",
            "/usr/bin"
        ]
    }()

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

        func attach(_ process: Process) -> Bool {
            lock.withLock {
                if cancelled || timedOut { return false }
                self.process = process
                return true
            }
        }

        private func terminateWithEscalation(_ proc: Process) {
            guard proc.isRunning else { return }
            let pid = proc.processIdentifier
            proc.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
                if proc.isRunning {
                    kill(pid, SIGKILL)
                }
            }
        }

        func cancel() {
            let proc: Process? = lock.withLock {
                cancelled = true
                return process
            }
            if let proc {
                terminateWithEscalation(proc)
            }
        }

        func markTimedOut() {
            let proc: Process? = lock.withLock {
                if cancelled { return nil }
                timedOut = true
                return process
            }
            if let proc {
                terminateWithEscalation(proc)
            }
        }

        func terminateIfCancelled() {
            let proc: Process? = lock.withLock {
                (cancelled || timedOut) ? process : nil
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
        }

        mutating func flush(stripANSI: (String) -> String, emit: (String) -> Void) {
            guard !buffer.isEmpty else { return }
            let text = stripANSI(String(decoding: buffer, as: UTF8.self))
                .trimmingCharacters(in: .whitespaces)
            buffer.removeAll(keepingCapacity: false)
            if !text.isEmpty { emit(text) }
        }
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

                    var env = ProcessInfo.processInfo.environment
                    let home = FileManager.default.homeDirectoryForCurrentUser.path
                    env["PATH"] = "/opt/homebrew/bin:\(home)/.local/bin:/usr/local/bin:/usr/bin:/bin"
                    env["NO_COLOR"] = "1"
                    env["CLICOLOR"] = "0"
                    env["TERM"] = "dumb"
                    for (k, v) in envExtra { env[k] = v }
                    process.environment = env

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
                    timeoutWorkItem?.cancel()
                    group.wait()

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

                    let finalOut = self.stripANSI(String(decoding: outData, as: UTF8.self))
                    let finalErr = self.stripANSI(String(decoding: errData, as: UTF8.self))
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

    private static func plistString(_ dict: [String: Any], key: String) -> String {
        if let s = dict[key] as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = dict[key] as? NSNumber { return n.stringValue }
        return ""
    }

    func inspectIPA(path: String, checkDRM: Bool = true) async -> InspectedIPAInfo {
        let fallbackName = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("koffi_inspect_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        do {
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            let list = try await run("/usr/bin/unzip", args: ["-Z1", path], timeout: .seconds(20))
            guard let infoEntry = list.stdout
                .split(separator: "\n")
                .map(String.init)
                .first(where: {
                    $0.hasPrefix("Payload/") && $0.hasSuffix(".app/Info.plist")
                        && !$0.contains("..") && $0.split(separator: "/").count == 3
                })
            else {
                return InspectedIPAInfo(path: path, name: fallbackName, bundleId: "", version: "", minOS: "", fileSizeBytes: fileSize, isFairPlayEncrypted: false)
            }

            let tmpRoot = tmp.standardizedFileURL.path + "/"
            _ = try await run("/usr/bin/unzip", args: ["-qq", "-o", path, escapeUnzipPattern(infoEntry), "-d", tmp.path], timeout: .seconds(20))
            let plistURL = tmp.appendingPathComponent(infoEntry).standardizedFileURL
            guard plistURL.path.hasPrefix(tmpRoot) else {
                return InspectedIPAInfo(path: path, name: fallbackName, bundleId: "", version: "", minOS: "", fileSizeBytes: fileSize, isFairPlayEncrypted: false)
            }
            let plistData = try Data(contentsOf: plistURL)
            let plistDict = (try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any]) ?? [:]

            let displayName = Self.plistString(plistDict, key: "CFBundleDisplayName")
            let bundleName = Self.plistString(plistDict, key: "CFBundleName")
            let bundleId = Self.plistString(plistDict, key: "CFBundleIdentifier")
            let version = Self.plistString(plistDict, key: "CFBundleShortVersionString")
            let minOS = Self.plistString(plistDict, key: "MinimumOSVersion")

            var isEncrypted = false
            if checkDRM {
                let execName = Self.plistString(plistDict, key: "CFBundleExecutable")
                if !execName.isEmpty && !execName.contains("..") && !execName.contains("/") {
                    let appDir = infoEntry.replacingOccurrences(of: "/Info.plist", with: "")
                    let binaryEntry = "\(appDir)/\(execName)"
                    _ = try? await run("/usr/bin/unzip", args: ["-qq", "-o", path, escapeUnzipPattern(binaryEntry), "-d", tmp.path], timeout: .seconds(30))
                    let binaryURL = tmp.appendingPathComponent(binaryEntry).standardizedFileURL
                    if binaryURL.path.hasPrefix(tmpRoot) {
                        isEncrypted = Self.isMachOFairPlayEncrypted(atPath: binaryURL.path)
                    }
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

    func isFairPlayEncrypted(ipaPath: String) async -> Bool {
        await inspectIPA(path: ipaPath, checkDRM: true).isFairPlayEncrypted
    }

    internal static func isMachOFairPlayEncrypted(atPath path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }

        func readU32(_ buf: Data, at offset: Int, bigEndian: Bool = false) -> UInt32? {
            guard offset >= 0, offset + 4 <= buf.count else { return nil }
            let b0 = UInt32(buf[offset])
            let b1 = UInt32(buf[offset + 1])
            let b2 = UInt32(buf[offset + 2])
            let b3 = UInt32(buf[offset + 3])
            return bigEndian
                ? ((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
                : (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24))
        }

        func readChunk(at fileOffset: UInt64, maxLength: Int = 65_536) -> Data {
            do {
                try handle.seek(toOffset: fileOffset)
                return try handle.read(upToCount: maxLength) ?? Data()
            } catch {
                return Data()
            }
        }

        func checkMachOSlice(at fileOffset: UInt64) -> Bool {
            let sliceData = readChunk(at: fileOffset, maxLength: 65_536)
            guard sliceData.count >= 28, let magic = readU32(sliceData, at: 0) else { return false }
            let headerSize: Int
            if magic == 0xFEEDFACF { headerSize = 32 }
            else if magic == 0xFEEDFACE { headerSize = 28 }
            else { return false }

            guard let ncmds = readU32(sliceData, at: 16) else { return false }
            var offset = headerSize
            for _ in 0..<min(ncmds, 512) {
                guard let cmd = readU32(sliceData, at: offset),
                      let cmdsize = readU32(sliceData, at: offset + 4),
                      cmdsize >= 8 else { break }
                if (cmd == 0x21 || cmd == 0x2C), let cryptid = readU32(sliceData, at: offset + 16), cryptid != 0 {
                    return true
                }
                offset += Int(cmdsize)
                if offset >= sliceData.count { break }
            }
            return false
        }

        let header = readChunk(at: 0, maxLength: 4096)
        guard header.count >= 28, let topMagic = readU32(header, at: 0) else { return false }
        if topMagic == 0xBEBAFECA || topMagic == 0xCAFEBABE {
            let isBE = (topMagic == 0xBEBAFECA)
            guard let nfat = readU32(header, at: 4, bigEndian: isBE) else { return false }
            for i in 0..<min(Int(nfat), 8) {
                let archEntry = 8 + i * 20
                if let sliceOffset = readU32(header, at: archEntry + 8, bigEndian: isBE),
                   checkMachOSlice(at: UInt64(sliceOffset)) {
                    return true
                }
            }
            return false
        }
        return checkMachOSlice(at: 0)
    }
}
