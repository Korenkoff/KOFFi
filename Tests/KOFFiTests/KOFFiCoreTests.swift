import XCTest
@testable import KOFFiCore

final class KOFFiCoreTests: XCTestCase {

    // MARK: - CatalogParser & availability.json

    func testParseAvailabilityJSONNewSchema() throws {
        let json = """
        {
          "apps": {
            "1010648429": {
              "st": true,
              "c": ["ru", "us"],
              "i": "https://is1-ssl.mzstatic.com/image/thumb/app/128x128bb.jpg",
              "m": "15.0",
              "v": "6.55.0",
              "s": 193835008,
              "b": "ru.tele2.selfcare"
            },
            "1095459556": {
              "st": false,
              "c": ["tr", "us"],
              "i": "http://example.com/icon.png",
              "m": "18.0",
              "v": "26.51.2",
              "s": 227387392,
              "b": "com.nike.omega"
            },
            "1016489154": {
              "st": false
            }
          }
        }
        """
        let map = CatalogParser.parseAvailabilityJSON(Data(json.utf8))
        let tele2 = try XCTUnwrap(map["1010648429"])
        XCTAssertTrue(tele2.isAvailable)
        XCTAssertEqual(tele2.version, "6.55.0")
        XCTAssertEqual(tele2.bundleId, "ru.tele2.selfcare")
        XCTAssertEqual(tele2.minOS, "15.0")
        XCTAssertEqual(tele2.fileSizeBytes, 193835008)
        XCTAssertEqual(tele2.iconUrl, "https://is1-ssl.mzstatic.com/image/thumb/app/128x128bb.jpg")

        let nike = try XCTUnwrap(map["1095459556"])
        XCTAssertFalse(nike.isAvailable)
        XCTAssertEqual(nike.bundleId, "com.nike.omega")
        XCTAssertEqual(nike.iconUrl, "https://example.com/icon.png")

        XCTAssertNil(map["1016489154"])
    }

    func testParseOpenCatalogTextWithThreePipeColumns() {
        let text = """
        # Comment
        ## Банки
        Вслед: 6836889555 | вслед, vsled, сбер | 2026-12-04
        ВКонтакте (Вкусняшка: гуляем вместе): 6812868768 | вкусняшка, вк | 2026-12-01
        ВКонтакте (Оригинал): 564177498 | вк
        ТолькоДата: 1234567890 | 2026-11-30
        """
        let apps = CatalogParser.parseOpenCatalogText(text, defaultCategory: "Банки РФ")
        XCTAssertEqual(apps.count, 3)

        let vsled = apps.first { $0.name == "Вслед" }
        XCTAssertEqual(vsled?.editions.first?.appId, "6836889555")
        XCTAssertEqual(vsled?.editions.first?.addedDate, "2026-12-04")
        XCTAssertEqual(vsled?.searchKeywords, "вслед, vsled, сбер")
        XCTAssertFalse(vsled?.searchKeywords.contains("|") ?? true)

        let vk = apps.first { $0.name == "ВКонтакте" }
        XCTAssertEqual(vk?.editions.count, 2)
        XCTAssertEqual(vk?.editions.first?.title, "Вкусняшка: гуляем вместе")
        XCTAssertEqual(vk?.editions.first?.addedDate, "2026-12-01")

        let dateOnly = apps.first { $0.name == "ТолькоДата" }
        XCTAssertEqual(dateOnly?.editions.first?.addedDate, "2026-11-30")
        XCTAssertEqual(dateOnly?.searchKeywords, "")
    }

    func testRealBundledCatalogFilesParseRichMetadata() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/Catalog")
        let availURL = root.appendingPathComponent("availability.json")
        guard FileManager.default.fileExists(atPath: availURL.path) else {
            throw XCTSkip("Resources/Catalog/availability.json отсутствует")
        }
        let availData = try Data(contentsOf: availURL)
        let catData = try Data(contentsOf: root.appendingPathComponent("catalog.txt"))
        let listData = try Data(contentsOf: root.appendingPathComponent("AppsList.txt"))

        let built = CatalogParser.buildAppsFromSources(catalogTxtData: catData, appsListData: listData, availData: availData)
        XCTAssertGreaterThan(built.apps.filter(\.hasAvailableEdition).count, 200)
        XCTAssertGreaterThan(built.apps.filter { !($0.iconUrl ?? "").isEmpty }.count, 200)
        XCTAssertGreaterThan(built.apps.flatMap(\.editions).filter { $0.fileSizeBytes > 0 }.count, 200)
        XCTAssertTrue(built.apps.allSatisfy { !$0.searchKeywords.contains("|") })
    }

    func testSemanticVersionComparison() {
        XCTAssertTrue(CatalogParser.isNewerVersion("15.10.0", than: "15.4.1"))
        XCTAssertTrue(CatalogParser.isNewerVersion("2.0", than: "1.9.9"))
        XCTAssertTrue(CatalogParser.isNewerVersion("6.55.1", than: "6.55"))
        XCTAssertFalse(CatalogParser.isNewerVersion("6.55.0", than: "6.55.0"))
        XCTAssertFalse(CatalogParser.isNewerVersion("6.54.9", than: "6.55.0"))
        XCTAssertFalse(CatalogParser.isNewerVersion("", than: "1.0"))
    }

    func testManualIdentifierParser() {
        XCTAssertEqual(CatalogParser.parseManualIdentifier("https://apps.apple.com/ru/app/sber/id492224193")?.appId, "492224193")
        XCTAssertEqual(CatalogParser.parseManualIdentifier("492224193")?.appId, "492224193")
        XCTAssertEqual(CatalogParser.parseManualIdentifier("ru.sberbank.sberbankonline")?.bundleId, "ru.sberbank.sberbankonline")
        XCTAssertNil(CatalogParser.parseManualIdentifier("https://example.com/no-id-here"))
        XCTAssertNil(CatalogParser.parseManualIdentifier("invalid bundle with spaces"))
        XCTAssertNil(CatalogParser.parseManualIdentifier("-flag-injection"))
    }

    // MARK: - ErrorDiagnostics & Log Sanitization

    func testTwoFactorPromptDetection() {
        XCTAssertFalse(ErrorDiagnostics.isTwoFactorPrompt("http status code 500 internal server error"))
        XCTAssertFalse(ErrorDiagnostics.isTwoFactorPrompt("json decode error: unexpected eof"))
        XCTAssertTrue(ErrorDiagnostics.isTwoFactorPrompt("missing --auth-code for 2fa"))
        XCTAssertTrue(ErrorDiagnostics.isTwoFactorPrompt("enter two-factor verification code"))
    }

    func testIpatoolErrorClassification() {
        XCTAssertEqual(ErrorDiagnostics.classifyIpatoolError("401 Unauthorized: invalid token"), .authExpired)
        XCTAssertEqual(ErrorDiagnostics.classifyIpatoolError("HTTP 429 rate limit exceeded"), .transient)
        XCTAssertEqual(ErrorDiagnostics.classifyIpatoolError("license is required; please purchase"), .notOwned)
        XCTAssertEqual(ErrorDiagnostics.classifyIpatoolError("disk write error"), .other)
    }

    func testInstallAndZsignErrorDiagnostics() {
        XCTAssertTrue(ErrorDiagnostics.explainInstallError("DeviceLocked: passcode protected", deviceName: "iPhone").contains("Разблокируйте"))
        XCTAssertTrue(ErrorDiagnostics.explainInstallError("DeveloperMode not enabled", deviceName: "iPhone").contains("Режим разработчика"))
        XCTAssertTrue(ErrorDiagnostics.explainInstallError("NotEnoughSpace on device", deviceName: "iPhone").contains("недостаточно свободной памяти"))
        XCTAssertTrue(ErrorDiagnostics.explainInstallError("MismatchedApplicationIdentifierEntitlement", deviceName: "iPhone").contains("Bundle ID"))
        XCTAssertTrue(ErrorDiagnostics.explainZsignError("PKCS12 mac verify failure").contains("Неверный пароль"))
        XCTAssertTrue(ErrorDiagnostics.explainZsignError("provisioning profile expired").contains("просрочен"))
    }

    @MainActor
    func testLogSanitizationMasksSecrets() {
        let line1 = AppState.sanitizeLogLine(#"ipatool auth login --email a@b.c --password "my secret pass" --auth-code 123456"#)
        XCTAssertFalse(line1.contains("my secret pass"))
        XCTAssertFalse(line1.contains("123456"))
        XCTAssertTrue(line1.contains("--password ***"))
        XCTAssertTrue(line1.contains("--auth-code ***"))

        let line2 = AppState.sanitizeLogLine(#"zsign -p s3cr3t -k cert.p12 Authorization: Bearer eyJhbGciOi..."#)
        XCTAssertFalse(line2.contains("s3cr3t"))
        XCTAssertFalse(line2.contains("eyJhbGciOi"))
    }

    func testParseVersionMetaJSON() {
        let sample = #"{"external_version_id":"864291042","version_string":"15.4.0","release_date":"2026-11-12T10:00:00Z"}"#
        let parsed = AppState.parseVersionMetaJSON(sample)
        XCTAssertEqual(parsed?.displayVersion, "15.4.0")
        XCTAssertEqual(parsed?.releaseDate, "2026-11-12T10:00:00Z")
    }

    // MARK: - ShellEngine (UTF-8 LineBuffer, Timeout, Cancellation, Binary Plist IPA)

    func testShellEngineUTF8SplitChunks() async throws {
        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            private var list: [String] = []
            func add(_ s: String) { lock.withLock { list.append(s) } }
            var values: [String] { lock.withLock { list } }
        }
        let collector = Collector()
        let py = """
        import sys
        data = "Привет 50%\\rГотово 100% 10 MB/s\\nХвост без перевода".encode("utf-8")
        for i in range(0, len(data), 3):
            sys.stdout.buffer.write(data[i:i+3])
            sys.stdout.buffer.flush()
        """
        let res = try await ShellEngine.shared.run("/usr/bin/python3", args: ["-c", py], timeout: .seconds(10)) { line in
            collector.add(line)
        }
        XCTAssertEqual(res.exitCode, 0)
        XCTAssertEqual(collector.values, ["Привет 50%", "Готово 100% 10 MB/s", "Хвост без перевода"])
    }

    func testShellEngineTimeoutAndCancellation() async {
        do {
            _ = try await ShellEngine.shared.run("/bin/sleep", args: ["30"], timeout: .milliseconds(300))
            XCTFail("Ожидался таймаут ETIMEDOUT")
        } catch let err as NSError {
            XCTAssertEqual(err.domain, "KOFFi.Shell")
            XCTAssertEqual(err.code, Int(ETIMEDOUT))
        }

        let task = Task {
            try await ShellEngine.shared.run("/bin/sleep", args: ["30"])
        }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Ожидалась CancellationError")
        } catch is CancellationError {
            // OK
        } catch {
            XCTFail("Неожиданная ошибка отмены: \(error)")
        }
    }

    func testShellEngineInspectBinaryPlistIPA() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("koffi_test_ipa_\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        let appDir = tmp.appendingPathComponent("Payload/Demo.app", isDirectory: true)
        try fm.createDirectory(at: appDir, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "CFBundleDisplayName": "Тест Банк",
            "CFBundleIdentifier": "ru.test.bank",
            "CFBundleShortVersionString": "3.14.1",
            "MinimumOSVersion": "15.0"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        let plistPath = appDir.appendingPathComponent("Info.plist").path
        try plistData.write(to: URL(fileURLWithPath: plistPath))

        let ipaPath = tmp.appendingPathComponent("Demo.ipa").path
        let pyZip = """
        import zipfile
        with zipfile.ZipFile("\(ipaPath)", "w") as z:
            z.write("\(plistPath)", "Payload/Demo.app/Info.plist")
        """
        let r = try await ShellEngine.shared.run("/usr/bin/python3", args: ["-c", pyZip])
        XCTAssertEqual(r.exitCode, 0)

        let info = await ShellEngine.shared.inspectIPA(path: ipaPath, checkDRM: false)
        XCTAssertEqual(info.name, "Тест Банк")
        XCTAssertEqual(info.bundleId, "ru.test.bank")
        XCTAssertEqual(info.version, "3.14.1")
        XCTAssertEqual(info.minOS, "15.0")
    }

    func testShellEngineEscapeAndANSI() {
        XCTAssertEqual(ShellEngine.shared.escapeUnzipPattern("Payload/App [1]*.png"), #"Payload/App \[1\]\*.png"#)
        XCTAssertEqual(ShellEngine.shared.stripANSI("\u{001B}[32mOK\u{001B}[0m"), "OK")
        XCTAssertEqual(ShellEngine.shared.stripANSI("\u{001B}[?25l50%\u{001B}[?25h"), "50%")
        XCTAssertEqual(ShellEngine.shared.stripANSI("plain text"), "plain text")
    }

    // MARK: - USBDeviceMonitor & Models

    func testUSBDeviceMonitorMatchingDictionaryUsesPropertyMatch() {
        let dict = USBDeviceMonitor.makeAppleUSBMatchingDict() as NSDictionary?
        XCTAssertNotNil(dict)
        XCTAssertEqual(dict?["IOProviderClass"] as? String, "IOUSBHostDevice")
        let propMatch = dict?["IOPropertyMatch"] as? [String: Any]
        XCTAssertEqual((propMatch?["idVendor"] as? NSNumber)?.intValue, 0x05ac)
    }

    func testSignedAppRecordExpiringSoonThreshold() {
        let now = Date()
        let expiring1Day = SignedAppRecord(
            appName: "Demo",
            ipaPath: "/tmp/demo.ipa",
            accountEmail: "a@b.com",
            isPaidDev: false,
            signedAt: now,
            expiresAt: Calendar.current.date(byAdding: .hour, value: 20, to: now)!
        )
        let fresh5Days = SignedAppRecord(
            appName: "Demo",
            ipaPath: "/tmp/demo.ipa",
            accountEmail: "a@b.com",
            isPaidDev: false,
            signedAt: now,
            expiresAt: Calendar.current.date(byAdding: .day, value: 5, to: now)!
        )
        let paidDevFresh = SignedAppRecord(
            appName: "Dev",
            ipaPath: "/tmp/dev.ipa",
            accountEmail: "a@b.com",
            isPaidDev: true,
            signedAt: now,
            expiresAt: Calendar.current.date(byAdding: .day, value: 300, to: now)!
        )
        XCTAssertTrue(expiring1Day.isExpiringSoon)
        XCTAssertFalse(fresh5Days.isExpiringSoon)
        XCTAssertFalse(paidDevFresh.isExpiringSoon)
    }

    func testEditionFormattedSizeAndVersionPickerLabel() {
        let ed = AppEdition(id: "1", title: "App", appId: "1", bundleId: "ru.app", fileSizeBytes: 150_000_000, minOS: "15.0")
        XCTAssertFalse(ed.formattedSize.isEmpty)

        let vNamed = AppVersionItem(versionId: "864291042", displayVersion: "15.4.0", releaseDate: "2026-04-01")
        XCTAssertEqual(vNamed.pickerLabel, "v15.4.0 (864291042) • 2026-04-01")
        let vRaw = AppVersionItem(versionId: "864291042")
        XCTAssertEqual(vRaw.pickerLabel, "Сборка 864291042")
    }

    func testExtractDroppedFileURLHandlesAllTypes() {
        let u = URL(fileURLWithPath: "/tmp/Test.ipa")
        XCTAssertEqual(extractDroppedFileURL(from: u as NSURL), u)
        XCTAssertEqual(extractDroppedFileURL(from: u.dataRepresentation as NSData), u)
        XCTAssertEqual(extractDroppedFileURL(from: u.absoluteString as NSString), u)
    }

    func testApplyAvailabilityMetaRefreshesStaleVersionAndSize() {
        var apps = [
            CatalogApp(
                id: "sber",
                name: "Сбер",
                category: "Банки",
                editions: [
                    AppEdition(
                        id: "ed_1",
                        title: "Клон",
                        appId: "6756011002",
                        bundleId: "ru.old.bundle",
                        version: "1.0.0",
                        isAvailableInStore: false,
                        fileSizeBytes: 100_000,
                        minOS: "14.0"
                    )
                ]
            )
        ]
        let freshMeta: [String: AvailabilityMeta] = [
            "6756011002": AvailabilityMeta(
                isAvailable: true,
                iconUrl: "https://example.com/icon.png",
                version: "2.5.0",
                bundleId: "ru.new.bundle",
                fileSizeBytes: 250_000_000,
                minOS: "15.0"
            )
        ]
        CatalogParser.applyAvailabilityMeta(freshMeta, to: &apps)
        let ed = apps[0].editions[0]
        XCTAssertTrue(ed.isAvailableInStore)
        XCTAssertEqual(ed.version, "2.5.0")
        XCTAssertEqual(ed.bundleId, "ru.new.bundle")
        XCTAssertEqual(ed.fileSizeBytes, 250_000_000)
        XCTAssertEqual(ed.minOS, "15.0")
        XCTAssertEqual(apps[0].iconUrl, "https://example.com/icon.png")
    }

    func testPendingResignRequestHasUniqueIdsAndSortShortTitles() {
        let a = PendingResignRequest(ipaPath: "/tmp/a.ipa", accountEmail: "a@b.com", isPaidDev: false)
        let b = PendingResignRequest(ipaPath: "/tmp/a.ipa", accountEmail: "a@b.com", isPaidDev: false)
        XCTAssertNotEqual(a, b)
        for opt in StoreSortOption.allCases {
            XCTAssertFalse(opt.shortTitle.isEmpty)
        }
    }

    func testFastFileSizeFormatting() {
        XCTAssertEqual(KoffiFormat.fileSize(0), "")
        XCTAssertEqual(KoffiFormat.fileSize(512), "512 Б")
        XCTAssertEqual(KoffiFormat.fileSize(42_000), "42 КБ")
        XCTAssertEqual(KoffiFormat.fileSize(15_400_000), "15,4 МБ")
        XCTAssertEqual(KoffiFormat.fileSize(193_835_008), "194 МБ")
        XCTAssertEqual(KoffiFormat.fileSize(1_250_000_000), "1,25 ГБ")
    }

    func testFatMachOFairPlayDetectionBeyondOneMegabyte() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("koffi_fat_macho_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Собираем универсальный (Fat) Mach-O, где зашифрованный arm64-слайс лежит на смещении 2 МБ (> 1 МБ)
        let sliceOffset: UInt32 = 2 * 1024 * 1024
        var fileData = Data(count: Int(sliceOffset) + 128)

        func writeBE32(_ val: UInt32, at off: Int) {
            fileData[off] = UInt8((val >> 24) & 0xFF)
            fileData[off + 1] = UInt8((val >> 16) & 0xFF)
            fileData[off + 2] = UInt8((val >> 8) & 0xFF)
            fileData[off + 3] = UInt8(val & 0xFF)
        }
        func writeLE32(_ val: UInt32, at off: Int) {
            fileData[off] = UInt8(val & 0xFF)
            fileData[off + 1] = UInt8((val >> 8) & 0xFF)
            fileData[off + 2] = UInt8((val >> 16) & 0xFF)
            fileData[off + 3] = UInt8((val >> 24) & 0xFF)
        }

        // FAT_CIGAM (0xCAFEBABE в big-endian) + 1 слайс на смещении 2 МБ
        writeBE32(0xCAFEBABE, at: 0)
        writeBE32(1, at: 4)
        writeBE32(sliceOffset, at: 8 + 8)

        // MH_MAGIC_64 (0xFEEDFACF), ncmds = 1, LC_ENCRYPTION_INFO_64 (0x2C), cmdsize = 24, cryptid = 1
        let base = Int(sliceOffset)
        writeLE32(0xFEEDFACF, at: base)
        writeLE32(1, at: base + 16)
        writeLE32(0x2C, at: base + 32)
        writeLE32(24, at: base + 36)
        writeLE32(1, at: base + 48)

        try fileData.write(to: tmp)
        XCTAssertTrue(ShellEngine.isMachOFairPlayEncrypted(atPath: tmp.path))
    }

    // MARK: - KeychainVault FIFO Serialization

    func testKeychainVaultExclusiveSlotSerialization() async {
        let lock = NSLock()
        var active = 0
        var maxActive = 0
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    await KeychainVault.shared.withExclusiveSlot {
                        lock.withLock {
                            active += 1
                            maxActive = max(maxActive, active)
                        }
                        try? await Task.sleep(for: .milliseconds(25))
                        lock.withLock { active -= 1 }
                    }
                }
            }
        }
        XCTAssertEqual(maxActive, 1)
    }
}
