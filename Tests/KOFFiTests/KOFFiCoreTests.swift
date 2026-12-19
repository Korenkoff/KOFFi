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

    // MARK: - Security Audit, Bug-Bash & Resilience Regression Tests

    func testZipWildcardCollisionAndSymlinkTraversalDefense() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("koffi_sec_zip_\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        // 1. Создаём два соседних .ipa: "Sber 1.ipa" и "Sber [12].ipa" (проверка защиты от glob-подмены в Info-ZIP)
        let decoyIPA = tmp.appendingPathComponent("Sber 1.ipa").path
        let targetIPA = tmp.appendingPathComponent("Sber [12].ipa").path
        let symlinkIPA = tmp.appendingPathComponent("Symlink.ipa").path
        let secretTarget = tmp.appendingPathComponent("secret_plist.plist")

        let secretPlist: [String: Any] = [
            "CFBundleDisplayName": "УТЕЧКА ПО СИМЛИНКУ",
            "CFBundleIdentifier": "com.evil.leak",
            "CFBundleShortVersionString": "9.9.9"
        ]
        try PropertyListSerialization.data(fromPropertyList: secretPlist, format: .xml, options: 0).write(to: secretTarget)

        let decoyPlistData = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleDisplayName": "Поддельный IPA", "CFBundleIdentifier": "ru.fake.decoy", "CFBundleShortVersionString": "1.0"],
            format: .binary,
            options: 0
        )
        let targetPlistData = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleDisplayName": "Настоящий Сбер",
                "CFBundleIdentifier": "ru.sber.real",
                "CFBundleShortVersionString": "15.10.0",
                "CFBundleExecutable": "RealExec"
            ],
            format: .binary,
            options: 0
        )
        let decoyPlistFile = tmp.appendingPathComponent("decoy.plist")
        let targetPlistFile = tmp.appendingPathComponent("target.plist")
        try decoyPlistData.write(to: decoyPlistFile)
        try targetPlistData.write(to: targetPlistFile)

        // Создаём зашифрованный Mach-O бинарник для targetIPA
        var machO = Data(count: 128)
        func putLE32(_ v: UInt32, _ off: Int) {
            machO[off] = UInt8(v & 0xFF)
            machO[off + 1] = UInt8((v >> 8) & 0xFF)
            machO[off + 2] = UInt8((v >> 16) & 0xFF)
            machO[off + 3] = UInt8((v >> 24) & 0xFF)
        }
        putLE32(0xFEEDFACF, 0)
        putLE32(1, 16)
        putLE32(24, 20)
        putLE32(0x2C, 32)
        putLE32(24, 36)
        putLE32(1, 48)
        let execFile = tmp.appendingPathComponent("RealExec")
        try machO.write(to: execFile)

        let py = """
        import zipfile
        with zipfile.ZipFile(\(String(reflecting: decoyIPA)), "w") as z:
            z.write(\(String(reflecting: decoyPlistFile.path)), "Payload/Decoy.app/Info.plist")
        with zipfile.ZipFile(\(String(reflecting: targetIPA)), "w") as z:
            z.write(\(String(reflecting: targetPlistFile.path)), "Payload/Real.app/Info.plist")
            z.write(\(String(reflecting: execFile.path)), "Payload/Real.app/RealExec")
        with zipfile.ZipFile(\(String(reflecting: symlinkIPA)), "w") as z:
            zi = zipfile.ZipInfo("Payload/Evil.app/Info.plist")
            zi.create_system = 3
            zi.external_attr = 0o120777 << 16
            z.writestr(zi, \(String(reflecting: secretTarget.path)))
        """
        let buildRes = try await ShellEngine.shared.run("/usr/bin/python3", args: ["-c", py])
        XCTAssertEqual(buildRes.exitCode, 0)

        let realInfo = await ShellEngine.shared.inspectIPA(path: targetIPA, checkDRM: true)
        XCTAssertEqual(realInfo.name, "Настоящий Сбер")
        XCTAssertEqual(realInfo.bundleId, "ru.sber.real")
        XCTAssertEqual(realInfo.version, "15.10.0")
        XCTAssertTrue(realInfo.isFairPlayEncrypted)

        let symInfo = await ShellEngine.shared.inspectIPA(path: symlinkIPA, checkDRM: false)
        XCTAssertNotEqual(symInfo.name, "УТЕЧКА ПО СИМЛИНКУ")
        XCTAssertEqual(symInfo.bundleId, "")
    }

    func testZipEntryOversizedBombCap() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("koffi_bomb_\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let bombIPA = tmp.appendingPathComponent("Bomb.ipa").path
        let py = """
        import zipfile
        with zipfile.ZipFile(\(String(reflecting: bombIPA)), "w", compression=zipfile.ZIP_DEFLATED) as z:
            z.writestr("Payload/Bomb.app/Info.plist", b"A" * (3 * 1024 * 1024))
        """
        let r = try await ShellEngine.shared.run("/usr/bin/python3", args: ["-c", py])
        XCTAssertEqual(r.exitCode, 0)

        // Лимит 512 КБ должен мгновенно прервать чтение 3 МБ записи и вернуть nil
        let data = await ShellEngine.shared.extractZipEntryData(
            safeArchivePath: bombIPA,
            entry: "Payload/Bomb.app/Info.plist",
            maxBytes: 512 * 1024
        )
        XCTAssertNil(data)
    }

    func testFat64AndStreamedIPAFatMachOFairPlayDetection() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("koffi_fat64_\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        // Собираем 64-bit Fat Mach-O (FAT_CIGAM_64 = 0xCAFEBABF в big-endian), слайс на смещении 1.5 МБ
        let sliceOffset: UInt64 = 1_536 * 1024
        var binData = Data(count: Int(sliceOffset) + 128)
        func writeBE32(_ val: UInt32, at off: Int) {
            binData[off] = UInt8((val >> 24) & 0xFF)
            binData[off + 1] = UInt8((val >> 16) & 0xFF)
            binData[off + 2] = UInt8((val >> 8) & 0xFF)
            binData[off + 3] = UInt8(val & 0xFF)
        }
        func writeBE64(_ val: UInt64, at off: Int) {
            writeBE32(UInt32((val >> 32) & 0xFFFFFFFF), at: off)
            writeBE32(UInt32(val & 0xFFFFFFFF), at: off + 4)
        }
        func writeLE32(_ val: UInt32, at off: Int) {
            binData[off] = UInt8(val & 0xFF)
            binData[off + 1] = UInt8((val >> 8) & 0xFF)
            binData[off + 2] = UInt8((val >> 16) & 0xFF)
            binData[off + 3] = UInt8((val >> 24) & 0xFF)
        }

        writeBE32(0xCAFEBABF, at: 0)
        writeBE32(1, at: 4)
        writeBE64(sliceOffset, at: 8 + 8)
        writeBE64(128, at: 8 + 16)

        let base = Int(sliceOffset)
        writeLE32(0xFEEDFACF, at: base)
        writeLE32(1, at: base + 16)
        writeLE32(24, at: base + 20)
        writeLE32(0x2C, at: base + 32)
        writeLE32(24, at: base + 36)
        writeLE32(1, at: base + 48)

        let binURL = tmp.appendingPathComponent("AppBin")
        try binData.write(to: binURL)
        XCTAssertTrue(ShellEngine.isMachOFairPlayEncrypted(atPath: binURL.path))

        // Проверяем также потоковую проверку того же Fat64 бинарника внутри .ipa (через unzip -p)
        let plistURL = tmp.appendingPathComponent("Info.plist")
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleDisplayName": "Fat64App", "CFBundleIdentifier": "com.test.fat64", "CFBundleExecutable": "AppBin"],
            format: .binary,
            options: 0
        )
        try plistData.write(to: plistURL)
        let ipaPath = tmp.appendingPathComponent("Fat64.ipa").path
        let py = """
        import zipfile
        with zipfile.ZipFile(\(String(reflecting: ipaPath)), "w", compression=zipfile.ZIP_DEFLATED) as z:
            z.write(\(String(reflecting: plistURL.path)), "Payload/Fat64App.app/Info.plist")
            z.write(\(String(reflecting: binURL.path)), "Payload/Fat64App.app/AppBin")
        """
        let r = try await ShellEngine.shared.run("/usr/bin/python3", args: ["-c", py])
        XCTAssertEqual(r.exitCode, 0)

        let inspected = await ShellEngine.shared.inspectIPA(path: ipaPath, checkDRM: true)
        XCTAssertTrue(inspected.isFairPlayEncrypted)
    }

    func testKeychainVaultStripsPlaintextPasswordAndEnforces0600Permissions() throws {
        let rawJSON = """
        {
          "email": "user@example.com",
          "password": "MySuperSecretApplePassword!123",
          "password_token": "tok_abc_123",
          "directory_services_id": "987654321",
          "store_front": "143441"
        }
        """
        let cleanData = KeychainVault.sanitizeCredentialJSONData(Data(rawJSON.utf8))
        let cleanText = String(decoding: cleanData, as: UTF8.self)
        XCTAssertFalse(cleanText.contains("MySuperSecretApplePassword"))
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: cleanData) as? [String: Any])
        XCTAssertNil(parsed["password"])
        XCTAssertEqual(parsed["password_token"] as? String, "tok_abc_123")
        XCTAssertEqual(parsed["directory_services_id"] as? String, "987654321")

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("koffi_perm_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let fileURL = tmpDir.appendingPathComponent("test.vault")
        try KeychainVault.writeSecureAtomic(cleanData, to: fileURL)

        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(perms & 0o777, 0o600)
    }

    @MainActor
    func testExpandedLogSanitizationMasksSnakeCaseTokensAndJSONPasswords() {
        let raw = #"{"password":"my \"quoted\" pass","password_token":"secret_tok_999"} --password=eq_secret -p=p12_secret --auth-code=654321 --keychain-passphrase kp_sec X-Apple-GS-Token: gstok_1 Set-Cookie: myacinfo=cookie_val"#
        let clean = AppState.sanitizeLogLine(raw)
        XCTAssertFalse(clean.contains("quoted"))
        XCTAssertFalse(clean.contains("secret_tok_999"))
        XCTAssertFalse(clean.contains("eq_secret"))
        XCTAssertFalse(clean.contains("p12_secret"))
        XCTAssertFalse(clean.contains("654321"))
        XCTAssertFalse(clean.contains("kp_sec"))
        XCTAssertFalse(clean.contains("gstok_1"))
        XCTAssertFalse(clean.contains("cookie_val"))
    }

    func testResilientJSONExtractionIgnoresLogPrefixes() {
        let noisyArray = """
        2026-12-19 [WARNING] DeprecationWarning in [pymobiledevice3]
        [INFO] Connecting to usbmuxd...
        [
          {"UniqueDeviceID": "00008110-001A2B3C4D5E6F00", "DeviceName": "iPhone"}
        ]
        """
        let arr = AppState.extractJSONArray(from: noisyArray)
        XCTAssertEqual(arr?.count, 1)
        XCTAssertEqual(arr?.first?["UniqueDeviceID"] as? String, "00008110-001A2B3C4D5E6F00")

        let noisyObject = """
        [INFO] debug {init}
        {"external_version_id":"864291042","version_string":"15.4.0","release_date":"2026-11-12"}
        """
        let meta = AppState.parseVersionMetaJSON(noisyObject)
        XCTAssertEqual(meta?.displayVersion, "15.4.0")
    }

    func testOldDuplicateIPAsKeepsNewestSemanticVersionOverModifiedDate() {
        let now = Date()
        // Пользователь сначала скачал v15.10.0, а через 10 минут скачал старую v14.2.0
        let newerVersionOlderFile = LocalIPAFile(
            path: "/tmp/app_v15.ipa",
            fileName: "app_v15.ipa",
            appName: "Банк",
            bundleId: "ru.bank.app",
            version: "15.10.0",
            minOS: "15.0",
            fileSizeBytes: 100_000,
            modifiedDate: now.addingTimeInterval(-600)
        )
        let olderVersionNewerFile = LocalIPAFile(
            path: "/tmp/app_v14.ipa",
            fileName: "app_v14.ipa",
            appName: "Банк",
            bundleId: "ru.bank.app",
            version: "v14.2.0",
            minOS: "15.0",
            fileSizeBytes: 90_000,
            modifiedDate: now
        )
        let dupes = AppState.findOldDuplicateIPAs(in: [olderVersionNewerFile, newerVersionOlderFile])
        XCTAssertEqual(dupes.count, 1)
        XCTAssertEqual(dupes.first?.path, "/tmp/app_v14.ipa")
    }

    func testSignedAppRecordHoursLeftDoesNotPrematurelyReportExpired() {
        let now = Date()
        let twentyHoursLeft = SignedAppRecord(
            appName: "Demo",
            ipaPath: "/tmp/demo.ipa",
            accountEmail: "a@b.com",
            isPaidDev: false,
            signedAt: now,
            expiresAt: now.addingTimeInterval(20 * 3600)
        )
        XCTAssertFalse(twentyHoursLeft.isExpired)
        XCTAssertTrue(twentyHoursLeft.isExpiringSoon)
        XCTAssertEqual(twentyHoursLeft.daysLeft, 1)
        XCTAssertTrue(twentyHoursLeft.expirationStatusText.contains("ч."))
        XCTAssertNotEqual(twentyHoursLeft.expirationStatusText, "Истекла")

        let expired = SignedAppRecord(
            appName: "Demo",
            ipaPath: "/tmp/demo.ipa",
            accountEmail: "a@b.com",
            isPaidDev: false,
            signedAt: now.addingTimeInterval(-8 * 86400),
            expiresAt: now.addingTimeInterval(-60)
        )
        XCTAssertTrue(expired.isExpired)
        XCTAssertEqual(expired.daysLeft, 0)
        XCTAssertEqual(expired.expirationStatusText, "Истекла")
    }

    func testBrandDomainWordBoundaryAndDeviceUDIDValidation() {
        XCTAssertNil(IconManager.officialBrandDomain(name: "iOS7 Classic", keywords: "com.demo.pass7"))
        XCTAssertEqual(IconManager.officialBrandDomain(name: "S7 Airlines", keywords: "билеты"), "s7.ru")
        XCTAssertEqual(IconManager.officialBrandDomain(name: "ВТБ Онлайн", keywords: ""), "vtb.ru")

        XCTAssertTrue(CatalogParser.isValidDeviceUDID("00008110-001A2B3C4D5E6F00"))
        XCTAssertTrue(CatalogParser.isValidDeviceUDID("abcdef0123456789abcdef0123456789abcdef01"))
        XCTAssertFalse(CatalogParser.isValidDeviceUDID("-evil-flag"))
        XCTAssertFalse(CatalogParser.isValidDeviceUDID("bad udid with spaces"))
        XCTAssertFalse(CatalogParser.isValidDeviceUDID("short"))
    }

    func testShellEngineLineBufferCapsNewlinelessStream() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var emittedChunks = 0
            func bump() { lock.withLock { emittedChunks += 1 } }
        }
        let counter = Counter()
        // 200 КБ без единого перевода строки — LineBuffer обязан сбросить чанки по 64 КБ без роста памяти
        let py = "import sys; sys.stdout.write('X' * 200000); sys.stdout.flush()"
        let res = try await ShellEngine.shared.run("/usr/bin/python3", args: ["-c", py], timeout: .seconds(10)) { _ in
            counter.bump()
        }
        XCTAssertEqual(res.exitCode, 0)
        XCTAssertGreaterThanOrEqual(counter.emittedChunks, 3)
    }
}
