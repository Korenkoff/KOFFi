using System.Buffers.Binary;
using System.IO.Compression;
using System.Text;
using KOFFi.Core.Models;
using KOFFi.Core.Services;
using KOFFi.Core.State;
using Xunit;

namespace KOFFi.Core.Tests;

public sealed class KOFFiCoreTests
{
    // MARK: - CatalogParser & availability.json

    [Fact]
    public void ParseAvailabilityJson_NewSchema()
    {
        const string json = """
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
        """;

        var map = CatalogParser.ParseAvailabilityJson(Encoding.UTF8.GetBytes(json));

        Assert.True(map.TryGetValue("1010648429", out var tele2));
        Assert.True(tele2.IsAvailable);
        Assert.Equal("6.55.0", tele2.Version);
        Assert.Equal("ru.tele2.selfcare", tele2.BundleId);
        Assert.Equal("15.0", tele2.MinOS);
        Assert.Equal(193835008L, tele2.FileSizeBytes);
        Assert.Equal("https://is1-ssl.mzstatic.com/image/thumb/app/128x128bb.jpg", tele2.IconUrl);

        Assert.True(map.TryGetValue("1095459556", out var nike));
        Assert.False(nike.IsAvailable);
        Assert.Equal("com.nike.omega", nike.BundleId);
        Assert.Equal("https://example.com/icon.png", nike.IconUrl);

        Assert.False(map.ContainsKey("1016489154"));
    }

    [Fact]
    public void ParseOpenCatalogText_WithThreePipeColumns()
    {
        const string text = """
        # Comment
        ## Банки
        Вслед: 6836889555 | вслед, vsled, сбер | 2026-12-04
        ВКонтакте (Вкусняшка: гуляем вместе): 6812868768 | вкусняшка, вк | 2026-12-01
        ВКонтакте (Оригинал): 564177498 | вк
        ТолькоДата: 1234567890 | 2026-11-30
        """;

        var apps = CatalogParser.ParseOpenCatalogText(text, "Банки РФ");
        Assert.Equal(3, apps.Count);

        var vsled = apps.First(a => a.Name == "Вслед");
        Assert.Equal("6836889555", vsled.Editions[0].AppId);
        Assert.Equal("2026-12-04", vsled.Editions[0].AddedDate);
        Assert.Equal("вслед, vsled, сбер", vsled.SearchKeywords);
        Assert.DoesNotContain("|", vsled.SearchKeywords);

        var vk = apps.First(a => a.Name == "ВКонтакте");
        Assert.Equal(2, vk.Editions.Count);
        Assert.Equal("Вкусняшка: гуляем вместе", vk.Editions[0].Title);
        Assert.Equal("2026-12-01", vk.Editions[0].AddedDate);

        var dateOnly = apps.First(a => a.Name == "ТолькоДата");
        Assert.Equal("2026-11-30", dateOnly.Editions[0].AddedDate);
        Assert.Equal("", dateOnly.SearchKeywords);
    }

    [Fact]
    public void RealBundledCatalogFiles_ParseRichMetadata()
    {
        var root = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "..", "..", "..", "..", "..", "Resources", "Catalog"));
        var availPath = Path.Combine(root, "availability.json");
        if (!File.Exists(availPath)) return;

        var built = CatalogParser.BuildAppsFromSources(
            File.ReadAllBytes(Path.Combine(root, "catalog.txt")),
            File.ReadAllBytes(Path.Combine(root, "AppsList.txt")),
            File.ReadAllBytes(availPath));

        Assert.True(built.Apps.Count(a => a.HasAvailableEdition) > 200);
        Assert.True(built.Apps.Count(a => !string.IsNullOrEmpty(a.IconUrl)) > 200);
        Assert.True(built.Apps.SelectMany(a => a.Editions).Count(e => e.FileSizeBytes > 0) > 200);
        Assert.All(built.Apps, a => Assert.DoesNotContain("|", a.SearchKeywords));
    }

    [Fact]
    public void SemanticVersionComparison()
    {
        Assert.True(CatalogParser.IsNewerVersion("15.10.0", "15.4.1"));
        Assert.True(CatalogParser.IsNewerVersion("2.0", "1.9.9"));
        Assert.True(CatalogParser.IsNewerVersion("6.55.1", "6.55"));
        Assert.False(CatalogParser.IsNewerVersion("6.55.0", "6.55.0"));
        Assert.False(CatalogParser.IsNewerVersion("6.54.9", "6.55.0"));
        Assert.False(CatalogParser.IsNewerVersion("", "1.0"));
    }

    [Fact]
    public void ManualIdentifierParser()
    {
        Assert.Equal("492224193", CatalogParser.ParseManualIdentifier("https://apps.apple.com/ru/app/sber/id492224193")?.AppId);
        Assert.Equal("492224193", CatalogParser.ParseManualIdentifier("492224193")?.AppId);
        Assert.Equal("ru.sberbank.sberbankonline", CatalogParser.ParseManualIdentifier("ru.sberbank.sberbankonline")?.BundleId);
        Assert.Null(CatalogParser.ParseManualIdentifier("https://example.com/no-id-here"));
        Assert.Null(CatalogParser.ParseManualIdentifier("invalid bundle with spaces"));
        Assert.Null(CatalogParser.ParseManualIdentifier("-flag-injection"));
    }

    // MARK: - ErrorDiagnostics & Log Sanitization

    [Fact]
    public void TwoFactorPromptDetection()
    {
        Assert.False(ErrorDiagnostics.IsTwoFactorPrompt("http status code 500 internal server error"));
        Assert.False(ErrorDiagnostics.IsTwoFactorPrompt("json decode error: unexpected eof"));
        Assert.True(ErrorDiagnostics.IsTwoFactorPrompt("missing --auth-code for 2fa"));
        Assert.True(ErrorDiagnostics.IsTwoFactorPrompt("enter two-factor verification code"));
    }

    [Fact]
    public void IpatoolErrorClassification()
    {
        Assert.Equal(IpatoolErrorKind.AuthExpired, ErrorDiagnostics.ClassifyIpatoolError("401 Unauthorized: invalid token"));
        Assert.Equal(IpatoolErrorKind.Transient, ErrorDiagnostics.ClassifyIpatoolError("HTTP 429 rate limit exceeded"));
        Assert.Equal(IpatoolErrorKind.NotOwned, ErrorDiagnostics.ClassifyIpatoolError("license is required; please purchase"));
        Assert.Equal(IpatoolErrorKind.Other, ErrorDiagnostics.ClassifyIpatoolError("disk write error"));
    }

    [Fact]
    public void InstallAndZsignErrorDiagnostics()
    {
        Assert.Contains("Разблокируйте", ErrorDiagnostics.ExplainInstallError("DeviceLocked: passcode protected", "iPhone"));
        Assert.Contains("Режим разработчика", ErrorDiagnostics.ExplainInstallError("DeveloperMode not enabled", "iPhone"));
        Assert.Contains("недостаточно свободной памяти", ErrorDiagnostics.ExplainInstallError("NotEnoughSpace on device", "iPhone"));
        Assert.Contains("Bundle ID", ErrorDiagnostics.ExplainInstallError("MismatchedApplicationIdentifierEntitlement", "iPhone"));
        Assert.Contains("Неверный пароль", ErrorDiagnostics.ExplainZsignError("PKCS12 mac verify failure"));
        Assert.Contains("просрочен", ErrorDiagnostics.ExplainZsignError("provisioning profile expired"));
    }

    [Fact]
    public void LogSanitizationMasksSecrets()
    {
        var line1 = AppState.SanitizeLogLine("""ipatool auth login --email a@b.c --password "my secret pass" --auth-code 123456""");
        Assert.DoesNotContain("my secret pass", line1);
        Assert.DoesNotContain("123456", line1);
        Assert.Contains("--password ***", line1);
        Assert.Contains("--auth-code ***", line1);

        var line2 = AppState.SanitizeLogLine("zsign -p s3cr3t -k cert.p12 Authorization: Bearer eyJhbGciOi...");
        Assert.DoesNotContain("s3cr3t", line2);
        Assert.DoesNotContain("eyJhbGciOi", line2);
    }

    [Fact]
    public void ParseVersionMetaJson()
    {
        const string sample = """{"external_version_id":"864291042","version_string":"15.4.0","release_date":"2026-11-12T10:00:00Z"}""";
        var parsed = AppState.ParseVersionMetaJson(sample);
        Assert.NotNull(parsed);
        Assert.Equal("15.4.0", parsed!.Value.DisplayVersion);
        Assert.Equal("2026-11-12T10:00:00Z", parsed.Value.ReleaseDate);
    }

    // MARK: - IPA Inspector (XML Plist + Mach-O FairPlay) & ANSI Strip

    [Fact]
    public void IpaInspector_ReadsXmlPlistAndMachOFairPlay()
    {
        var tmp = Path.Combine(Path.GetTempPath(), $"koffi_test_ipa_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmp);
        try
        {
            const string xmlPlist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>CFBundleDisplayName</key><string>Тест Банк</string>
                <key>CFBundleIdentifier</key><string>ru.test.bank</string>
                <key>CFBundleShortVersionString</key><string>3.14.1</string>
                <key>MinimumOSVersion</key><string>15.0</string>
                <key>CFBundleExecutable</key><string>DemoBin</string>
            </dict>
            </plist>
            """;

            // Minimal 64-bit Mach-O header with LC_ENCRYPTION_INFO_64 (0x2C) and cryptid = 1
            var macho = new byte[64];
            BinaryPrimitives.WriteUInt32LittleEndian(macho.AsSpan(0, 4), 0xFEEDFACFu);
            BinaryPrimitives.WriteUInt32LittleEndian(macho.AsSpan(16, 4), 1u);   // ncmds = 1
            BinaryPrimitives.WriteUInt32LittleEndian(macho.AsSpan(32, 4), 0x2Cu); // LC_ENCRYPTION_INFO_64
            BinaryPrimitives.WriteUInt32LittleEndian(macho.AsSpan(36, 4), 24u);   // cmdsize
            BinaryPrimitives.WriteUInt32LittleEndian(macho.AsSpan(48, 4), 1u);    // cryptid = 1

            var ipaPath = Path.Combine(tmp, "Demo.ipa");
            using (var zip = ZipFile.Open(ipaPath, ZipArchiveMode.Create))
            {
                var infoEntry = zip.CreateEntry("Payload/Demo.app/Info.plist");
                using (var s = infoEntry.Open()) s.Write(Encoding.UTF8.GetBytes(xmlPlist));

                var binEntry = zip.CreateEntry("Payload/Demo.app/DemoBin");
                using (var s = binEntry.Open()) s.Write(macho);
            }

            var info = IpaInspector.Inspect(ipaPath, checkDrm: true);
            Assert.Equal("Тест Банк", info.Name);
            Assert.Equal("ru.test.bank", info.BundleId);
            Assert.Equal("3.14.1", info.Version);
            Assert.Equal("15.0", info.MinOS);
            Assert.True(info.IsFairPlayEncrypted);
        }
        finally
        {
            Directory.Delete(tmp, recursive: true);
        }
    }

    [Fact]
    public void BinaryPlistReader_ParsesAuthenticBinaryPlist00()
    {
        // Authentic Apple bplist00 containing UTF-16BE Russian string, ASCII strings, bool, and array of ints
        var bytes = Convert.FromBase64String(
            "YnBsaXN0MDDVAQIDBAUGBwgJCl8QE0NGQnVuZGxlRGlzcGxheU5hbWVfEBJDRkJ1bmRsZUlkZW50aWZpZXJfEBpDRkJ1bmRsZVNob3J0VmVyc2lvblN0cmluZ18QEkxTUmVxdWlyZXNJUGhvbmVPU15VSURldmljZUZhbWlseWgEIQQxBDUEQAQRBDAEPQQ6XxAacnUuc2JlcmJhbmsuc2JlcmJhbmtvbmxpbmVWMTYuMS4wCaILDBABEAIIEyk+W3B/kK20tbi6AAAAAAAAAQEAAAAAAAAADQAAAAAAAAAAAAAAAAAAALw=");

        var dict = BinaryPlistReader.ReadDictionary(bytes);

        Assert.Equal("СберБанк", dict["CFBundleDisplayName"]);
        Assert.Equal("ru.sberbank.sberbankonline", dict["CFBundleIdentifier"]);
        Assert.Equal("16.1.0", dict["CFBundleShortVersionString"]);
        Assert.Equal(true, dict["LSRequiresIPhoneOS"]);
        var family = Assert.IsType<List<object?>>(dict["UIDeviceFamily"]);
        Assert.Equal([1L, 2L], family.Select(x => Convert.ToInt64(x)).ToArray());
    }

    [Fact]
    public void ShellEngine_StripAnsi()
    {
        Assert.Equal("OK", ShellEngine.StripAnsi("\u001B[32mOK\u001B[0m"));
        Assert.Equal("50%", ShellEngine.StripAnsi("\u001B[?25l50%\u001B[?25h"));
        Assert.Equal("plain text", ShellEngine.StripAnsi("plain text"));
    }

    // MARK: - Models, Availability Refresh & Vault Serialization

    [Fact]
    public void SignedAppRecord_ExpiringSoonThreshold()
    {
        var now = DateTimeOffset.UtcNow;
        var expiring = new SignedAppRecord { AppName = "Demo", IpaPath = "a.ipa", AccountEmail = "a@b.com", IsPaidDev = false, SignedAt = now, ExpiresAt = now.AddHours(20) };
        var fresh = new SignedAppRecord { AppName = "Demo", IpaPath = "a.ipa", AccountEmail = "a@b.com", IsPaidDev = false, SignedAt = now, ExpiresAt = now.AddDays(5) };
        var paid = new SignedAppRecord { AppName = "Dev", IpaPath = "b.ipa", AccountEmail = "a@b.com", IsPaidDev = true, SignedAt = now, ExpiresAt = now.AddDays(300) };

        Assert.True(expiring.IsExpiringSoon);
        Assert.False(fresh.IsExpiringSoon);
        Assert.False(paid.IsExpiringSoon);
    }

    [Fact]
    public void EditionFormattedSize_AndVersionPickerLabel()
    {
        var ed = new AppEdition { Id = "1", Title = "App", AppId = "1", BundleId = "ru.app", FileSizeBytes = 150_000_000, MinOS = "15.0" };
        Assert.False(string.IsNullOrEmpty(ed.FormattedSize));

        var vNamed = new AppVersionItem { VersionId = "864291042", DisplayVersion = "15.4.0", ReleaseDate = "2026-04-01" };
        Assert.Equal("v15.4.0 (864291042) • 2026-04-01", vNamed.PickerLabel);

        var vRaw = new AppVersionItem { VersionId = "864291042" };
        Assert.Equal("Сборка 864291042", vRaw.PickerLabel);
    }

    [Fact]
    public void ApplyAvailabilityMeta_RefreshesStaleVersionAndSize()
    {
        var apps = new List<CatalogApp>
        {
            new()
            {
                Id = "sber",
                Name = "Сбер",
                Category = "Банки",
                Editions =
                [
                    new()
                    {
                        Id = "ed_1",
                        Title = "Клон",
                        AppId = "6756011002",
                        BundleId = "ru.old.bundle",
                        Version = "1.0.0",
                        IsAvailableInStore = false,
                        FileSizeBytes = 100_000,
                        MinOS = "14.0"
                    }
                ]
            }
        };

        var freshMeta = new Dictionary<string, AvailabilityMeta>
        {
            ["6756011002"] = new(true, "https://example.com/icon.png", "2.5.0", "ru.new.bundle", 250_000_000, "15.0")
        };

        CatalogParser.ApplyAvailabilityMeta(freshMeta, apps);
        var ed = apps[0].Editions[0];
        Assert.True(ed.IsAvailableInStore);
        Assert.Equal("2.5.0", ed.Version);
        Assert.Equal("ru.new.bundle", ed.BundleId);
        Assert.Equal(250_000_000L, ed.FileSizeBytes);
        Assert.Equal("15.0", ed.MinOS);
        Assert.Equal("https://example.com/icon.png", apps[0].IconUrl);
    }

    [Fact]
    public async Task CredentialVault_ExclusiveSlotAndAesGcmRoundTrip()
    {
        var tmpDir = Path.Combine(Path.GetTempPath(), $"koffi_vault_test_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmpDir);
        try
        {
            var platform = new HeadlessPlatformServices(appData: tmpDir);
            var vault = new CredentialVault(platform);

            // 1. Encrypt & verify stored session
            var accId = Guid.NewGuid();
            var secret = Encoding.UTF8.GetBytes("""{"email":"test@apple.com","passwordToken":"tok123"}""");
            await vault.SaveCapturedTokenAsync(secret, accId);
            Assert.True(vault.HasStoredSession(accId));

            // 2. Exclusive slot FIFO serialization
            int active = 0;
            int maxActive = 0;
            var lockObj = new object();

            await Task.WhenAll(Enumerable.Range(0, 4).Select(_ => vault.WithExclusiveSlotAsync(async () =>
            {
                lock (lockObj)
                {
                    active++;
                    maxActive = Math.Max(maxActive, active);
                }
                await Task.Delay(25);
                lock (lockObj) active--;
                return true;
            })));

            Assert.Equal(1, maxActive);

            // 3. Delete account wipes vault file
            vault.DeleteAccountData(accId);
            Assert.False(vault.HasStoredSession(accId));
        }
        finally
        {
            Directory.Delete(tmpDir, recursive: true);
        }
    }

    [Fact]
    public void SafeDump_ExportAndImport_NeverStoresTokens()
    {
        var tmpDir = Path.Combine(Path.GetTempPath(), $"koffi_dump_test_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmpDir);
        try
        {
            var platform = new HeadlessPlatformServices(appData: tmpDir, downloads: Path.Combine(tmpDir, "dl"));
            var state = new AppState(platform, startBackgroundTasks: false);
            state.Accounts.Add(new AppleAccountProfile
            {
                Label = "Банки РФ",
                Email = "user@example.com",
                Region = "RU",
                HasStoredToken = true
            });

            var dumpPath = Path.Combine(tmpDir, "dump.json");
            state.ExportSafeDump(dumpPath);
            var rawJson = File.ReadAllText(dumpPath);

            Assert.Contains("user@example.com", rawJson);
            Assert.DoesNotContain("hasStoredToken", rawJson);
            Assert.DoesNotContain("passwordToken", rawJson);

            var state2 = new AppState(new HeadlessPlatformServices(appData: Path.Combine(tmpDir, "app2"), downloads: Path.Combine(tmpDir, "dl2")), startBackgroundTasks: false);
            state2.ImportSafeDump(dumpPath, replaceExisting: true);
            Assert.Single(state2.Accounts);
            Assert.Equal("user@example.com", state2.Accounts[0].Email);
            Assert.False(state2.Accounts[0].HasStoredToken);
            state.Shutdown();
            state2.Shutdown();
        }
        finally
        {
            try { Directory.Delete(tmpDir, recursive: true); } catch { }
        }
    }

    [Fact]
    public async Task OperationQueue_ExecutesReliablyWithAsyncUiDispatcher()
    {
        var tmpDir = Path.Combine(Path.GetTempPath(), $"koffi_queue_test_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmpDir);
        try
        {
            var asyncPlatform = new AsyncSimulatedPlatformServices(tmpDir);
            var state = new AppState(asyncPlatform, startBackgroundTasks: false);

            var done = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            var executedOrder = new List<int>();

            state.EnqueueOperation("Op 1", "", async _ =>
            {
                await Task.Delay(20);
                lock (executedOrder) executedOrder.Add(1);
            });
            state.EnqueueOperation("Op 2", "", async _ =>
            {
                await Task.Delay(10);
                lock (executedOrder) executedOrder.Add(2);
                done.TrySetResult(true);
            });

            var completed = await Task.WhenAny(done.Task, Task.Delay(3000));
            Assert.Same(done.Task, completed);
            Assert.Equal([1, 2], executedOrder);
            state.Shutdown();
        }
        finally
        {
            try { Directory.Delete(tmpDir, recursive: true); } catch { }
        }
    }

    [Fact]
    public void IpaInspector_UncrushesAppleCgbiPngToStandardRgbaPng()
    {
        // Build a synthetic 2x1 Apple CgBI PNG:
        // Pixel 0: straight RGBA (200, 100, 50, 255) -> premul BGRA (50, 100, 200, 255)
        // Pixel 1: straight RGBA (255, 128, 0, 128) -> premul BGRA (0, 64, 128, 128)
        // Encoded with PNG Sub filter (filter byte = 1) and raw DEFLATE (no zlib header, like Apple CgBI)
        byte[] rawPixelsBgra = [50, 100, 200, 255, 0, 64, 128, 128];
        byte[] filteredRow = new byte[1 + 8];
        filteredRow[0] = 1; // Sub filter
        for (int i = 0; i < 4; i++) filteredRow[1 + i] = rawPixelsBgra[i];
        for (int i = 4; i < 8; i++) filteredRow[1 + i] = (byte)(rawPixelsBgra[i] - rawPixelsBgra[i - 4]);

        byte[] rawDeflated;
        using (var ms = new MemoryStream())
        {
            using (var ds = new DeflateStream(ms, CompressionLevel.Fastest, leaveOpen: true))
                ds.Write(filteredRow, 0, filteredRow.Length);
            rawDeflated = ms.ToArray();
        }

        byte[] ihdr = new byte[13];
        BinaryPrimitives.WriteInt32BigEndian(ihdr.AsSpan(0, 4), 2); // width
        BinaryPrimitives.WriteInt32BigEndian(ihdr.AsSpan(4, 4), 1); // height
        ihdr[8] = 8; // bit depth
        ihdr[9] = 6; // RGBA

        static void AppendChunk(Stream s, string type, byte[] payload)
        {
            Span<byte> len = stackalloc byte[4];
            BinaryPrimitives.WriteUInt32BigEndian(len, (uint)payload.Length);
            s.Write(len);
            s.Write(Encoding.ASCII.GetBytes(type));
            s.Write(payload);
            s.Write(new byte[4]); // dummy CRC for CgBI input
        }

        byte[] cgbiPng;
        using (var png = new MemoryStream())
        {
            png.Write([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
            AppendChunk(png, "CgBI", [0x50, 0x00, 0x20, 0x02]);
            AppendChunk(png, "IHDR", ihdr);
            AppendChunk(png, "IDAT", rawDeflated);
            AppendChunk(png, "IEND", []);
            cgbiPng = png.ToArray();
        }

        Assert.True(IpaInspector.IsCgbiPng(cgbiPng));
        var standard = IpaInspector.UncrushCgbiPng(cgbiPng);
        Assert.NotNull(standard);
        Assert.False(IpaInspector.IsCgbiPng(standard!));

        // Verify IHDR is first chunk after 8-byte PNG signature
        Assert.Equal("IHDR", Encoding.ASCII.GetString(standard!, 12, 4));

        // Locate IDAT and decompress via standard ZLibStream
        int pos = 8;
        byte[]? idat = null;
        while (pos + 12 <= standard!.Length)
        {
            int len = (int)BinaryPrimitives.ReadUInt32BigEndian(standard.AsSpan(pos, 4));
            var type = Encoding.ASCII.GetString(standard, pos + 4, 4);
            if (type == "IDAT")
            {
                idat = standard.AsSpan(pos + 8, len).ToArray();
                break;
            }
            pos += 12 + len;
        }
        Assert.NotNull(idat);

        using var zSrc = new MemoryStream(idat!);
        using var zStr = new ZLibStream(zSrc, CompressionMode.Decompress);
        using var outMs = new MemoryStream();
        zStr.CopyTo(outMs);
        var decoded = outMs.ToArray();

        Assert.Equal(9, decoded.Length); // filter byte 0 + 2 RGBA pixels
        Assert.Equal(0, decoded[0]);
        // Pixel 0: exact RGBA (200, 100, 50, 255)
        Assert.Equal((byte)200, decoded[1]);
        Assert.Equal((byte)100, decoded[2]);
        Assert.Equal((byte)50, decoded[3]);
        Assert.Equal((byte)255, decoded[4]);
        // Pixel 1: unpremultiplied RGBA (~255, ~128, 0, 128)
        Assert.Equal((byte)255, decoded[5]);
        Assert.InRange(decoded[6], (byte)127, (byte)129);
        Assert.Equal((byte)0, decoded[7]);
        Assert.Equal((byte)128, decoded[8]);
    }

    [Fact]
    public void AppState_FlushPendingWrites_AndThreadSafeBundleLookup()
    {
        var tmpDir = Path.Combine(Path.GetTempPath(), $"koffi_flush_test_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmpDir);
        try
        {
            var platform = new HeadlessPlatformServices(appData: tmpDir, downloads: Path.Combine(tmpDir, "dl"));
            var state = new AppState(platform, startBackgroundTasks: false);
            state.AcceptedInstallPath = @"C:\Users\Test\AppData\Local\Programs\KOFFi";
            state.Shutdown(); // must flush pending async JSON writes synchronously before returning

            var settingsPath = Path.Combine(tmpDir, "settings.json");
            Assert.True(File.Exists(settingsPath));
            var raw = File.ReadAllText(settingsPath);
            Assert.Contains("Programs", raw);

            // Thread-safe bundle lookup uses CatalogAppIdByBundleId dictionary
            Assert.Equal("492224193", state.FindCatalogAppId("ru.sberbank.sberbankonline"));
        }
        finally
        {
            try { Directory.Delete(tmpDir, recursive: true); } catch { }
        }
    }

    [Fact]
    public void DependencyManifest_PinsVersionsAndOnlyUpgradesOnNewKoffiRelease()
    {
        var tmpDir = Path.Combine(Path.GetTempPath(), $"koffi_deps_test_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmpDir);
        try
        {
            Assert.StartsWith("pymobiledevice3==", DependencyManifest.GetPinnedPymobiledevice3PackageSpec());

            // 1. Fresh state (no file yet) -> does not flag upgrade (normal missing-tool check handles first install)
            Assert.Null(DependencyManifest.LoadState(tmpDir));
            Assert.False(DependencyManifest.NeedsDependencyUpgrade(null, "2.25"));

            // 2. Save state for v2.25 with current pinned pymobiledevice3
            DependencyManifest.SaveState(tmpDir, "2.25", "3.12");
            var loaded = DependencyManifest.LoadState(tmpDir);
            Assert.NotNull(loaded);
            Assert.Equal("2.25", loaded!.KoffiVersion);
            Assert.Equal(DependencyManifest.PinnedPymobiledevice3Version, loaded.Pymobiledevice3Version);

            // Same KOFFi version -> never triggers dependency update
            Assert.False(DependencyManifest.NeedsDependencyUpgrade(loaded, "2.25"));
            // Newer KOFFi version with SAME pinned dependency version -> still no unnecessary reinstall
            Assert.False(DependencyManifest.NeedsDependencyUpgrade(loaded, "2.26"));

            // 3. Simulate older KOFFi v2.24 with older pymobiledevice3 -> newer KOFFi v2.25 triggers upgrade
            DependencyManifest.SaveState(tmpDir, "2.24", "3.12", installedPymdVersion: "4.0.0");
            var older = DependencyManifest.LoadState(tmpDir);
            Assert.True(DependencyManifest.NeedsDependencyUpgrade(older, "2.25"));
            // Same KOFFi version v2.24 -> still stays frozen for stability
            Assert.False(DependencyManifest.NeedsDependencyUpgrade(older, "2.24"));
        }
        finally
        {
            try { Directory.Delete(tmpDir, recursive: true); } catch { }
        }
    }

    // MARK: - v2.27 Security, Stability & Performance Regression Suite

    [Fact]
    public async Task CredentialVault_StripsPlaintextPasswordFromCredentialJsonAndVault()
    {
        var raw = Encoding.UTF8.GetBytes("""
        {
          "email": "user@apple.com",
          "password": "MySuperSecretApplePassword!",
          "password_token": "tok_abc_123",
          "directory_services_id": "987654321"
        }
        """);

        var cleanBytes = CredentialVault.SanitizeCredentialJsonBytes(raw);
        var cleanText = Encoding.UTF8.GetString(cleanBytes);
        Assert.DoesNotContain("MySuperSecretApplePassword!", cleanText);
        Assert.Contains("tok_abc_123", cleanText);
        Assert.Contains("987654321", cleanText);

        var tmpDir = Path.Combine(Path.GetTempPath(), $"koffi_vault_pw_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmpDir);
        try
        {
            var vault = new CredentialVault(new HeadlessPlatformServices(appData: tmpDir));
            var accId = Guid.NewGuid();
            await vault.SaveCapturedTokenAsync(raw, accId);

            var vaultFileBytes = await File.ReadAllBytesAsync(Path.Combine(tmpDir, "Vault", $"{accId}.vault"));
            Assert.DoesNotContain("MySuperSecretApplePassword!", Encoding.UTF8.GetString(vaultFileBytes));
            Assert.True(vault.HasStoredSession(accId));
        }
        finally
        {
            try { Directory.Delete(tmpDir, recursive: true); } catch { }
        }
    }

    [Fact]
    public void CredentialVault_SecureDeletePreservesSymlinkTarget()
    {
        var tmpDir = Path.Combine(Path.GetTempPath(), $"koffi_secwipe_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmpDir);
        try
        {
            var realTargetDir = Path.Combine(tmpDir, "real_adi");
            Directory.CreateDirectory(realTargetDir);
            var protectedFile = Path.Combine(realTargetDir, "adi.pb");
            File.WriteAllText(protectedFile, "IMPORTANT_ADI_DATA");

            var sessionDir = Path.Combine(tmpDir, "session");
            Directory.CreateDirectory(sessionDir);
            var secretFile = Path.Combine(sessionDir, "credentials.json");
            File.WriteAllText(secretFile, """{"password_token":"secret"}""");

            var linkDir = Path.Combine(sessionDir, "adi");
            try
            {
                Directory.CreateSymbolicLink(linkDir, realTargetDir);
            }
            catch
            {
                // Symlink creation may require Developer Mode on some Windows policies
            }

            CredentialVault.SecureWipeDirectory(sessionDir);

            Assert.False(Directory.Exists(sessionDir));
            Assert.True(File.Exists(protectedFile));
            Assert.Equal("IMPORTANT_ADI_DATA", File.ReadAllText(protectedFile));
        }
        finally
        {
            try { Directory.Delete(tmpDir, recursive: true); } catch { }
        }
    }

    [Fact]
    public void ExpandedLogSanitization_MasksSnakeCaseTokensJsonPasswordsAndHeaders()
    {
        const string raw = """{"password":"my \"quoted\" pass","password_token":"secret_tok_999"} --password=eq_secret -p=p12_secret --auth-code=654321 --keychain-passphrase kp_sec X-Apple-GS-Token: gstok_1 Set-Cookie: myacinfo=cookie_val""";
        var clean = AppState.SanitizeLogLine(raw);

        Assert.DoesNotContain("quoted", clean);
        Assert.DoesNotContain("secret_tok_999", clean);
        Assert.DoesNotContain("eq_secret", clean);
        Assert.DoesNotContain("p12_secret", clean);
        Assert.DoesNotContain("654321", clean);
        Assert.DoesNotContain("kp_sec", clean);
        Assert.DoesNotContain("gstok_1", clean);
        Assert.DoesNotContain("cookie_val", clean);
    }

    [Fact]
    public void SemanticVersionComparison_HandlesLeadingVPrefix()
    {
        Assert.True(CatalogParser.IsNewerVersion("v15.10.0", "14.2.0"));
        Assert.True(CatalogParser.IsNewerVersion("15.10.0", "v14.2.0"));
        Assert.True(CatalogParser.IsNewerVersion("V2.0.1", "v2.0.0"));
        Assert.False(CatalogParser.IsNewerVersion("v1.2.3", "1.2.3"));
        Assert.False(CatalogParser.IsNewerVersion("v14.2.0", "15.10.0"));
    }

    [Fact]
    public void OldDuplicateIpas_KeepsNewestSemanticVersionOverModifiedDate()
    {
        var now = DateTimeOffset.UtcNow;
        var newerVersionOlderFile = new LocalIpaFile
        {
            Path = "/tmp/app_v15.ipa",
            FileName = "app_v15.ipa",
            AppName = "Банк",
            BundleId = "ru.bank.app",
            Version = "15.10.0",
            MinOS = "15.0",
            FileSizeBytes = 100_000,
            ModifiedDate = now.AddMinutes(-10)
        };
        var olderVersionNewerFile = new LocalIpaFile
        {
            Path = "/tmp/app_v14.ipa",
            FileName = "app_v14.ipa",
            AppName = "Банк",
            BundleId = "ru.bank.app",
            Version = "v14.2.0",
            MinOS = "15.0",
            FileSizeBytes = 90_000,
            ModifiedDate = now
        };
        var equalVersionOlderDate = new LocalIpaFile
        {
            Path = "/tmp/app_v15_oldcopy.ipa",
            FileName = "app_v15_oldcopy.ipa",
            AppName = "Банк",
            BundleId = "ru.bank.app",
            Version = "v15.10.0",
            MinOS = "15.0",
            FileSizeBytes = 100_000,
            ModifiedDate = now.AddMinutes(-30)
        };

        var dupes = AppState.FindOldDuplicateIpas([olderVersionNewerFile, equalVersionOlderDate, newerVersionOlderFile]);
        Assert.Equal(2, dupes.Count);
        Assert.DoesNotContain(dupes, d => d.Path == "/tmp/app_v15.ipa");
        Assert.Contains(dupes, d => d.Path == "/tmp/app_v14.ipa");
        Assert.Contains(dupes, d => d.Path == "/tmp/app_v15_oldcopy.ipa");
    }

    [Fact]
    public void SignedAppRecord_Sub24HourCountdownAndCeilingDays()
    {
        var now = DateTimeOffset.UtcNow;

        var sub24h = new SignedAppRecord
        {
            AppName = "Demo",
            IpaPath = "demo.ipa",
            AccountEmail = "a@b.com",
            IsPaidDev = false,
            SignedAt = now.AddDays(-6),
            ExpiresAt = now.AddHours(5.2)
        };
        Assert.False(sub24h.IsExpired);
        Assert.Equal(1, sub24h.DaysLeft);
        Assert.Equal("Осталось 6 ч.", sub24h.ExpirationStatusText);
        Assert.DoesNotContain("Истекла", sub24h.StatusSubtitle);

        var justSigned7d = new SignedAppRecord
        {
            AppName = "Demo",
            IpaPath = "demo.ipa",
            AccountEmail = "a@b.com",
            IsPaidDev = false,
            SignedAt = now,
            ExpiresAt = now.AddDays(6.95)
        };
        Assert.Equal(7, justSigned7d.DaysLeft);
        Assert.Equal("Осталось 7 дн.", justSigned7d.ExpirationStatusText);

        var expired = new SignedAppRecord
        {
            AppName = "Demo",
            IpaPath = "demo.ipa",
            AccountEmail = "a@b.com",
            IsPaidDev = false,
            SignedAt = now.AddDays(-8),
            ExpiresAt = now.AddSeconds(-30)
        };
        Assert.True(expired.IsExpired);
        Assert.Equal(0, expired.DaysLeft);
        Assert.Equal("Истекла", expired.ExpirationStatusText);
    }

    [Fact]
    public void ResilientJsonExtraction_IgnoresNoisyCliLogPrefixes()
    {
        const string noisyArray = """
        2026-12-19 [WARNING] DeprecationWarning in [pymobiledevice3]
        [INFO] Connecting to usbmuxd...
        [
          {"UniqueDeviceID": "00008110-001A2B3C4D5E6F00", "DeviceName": "iPhone"}
        ]
        """;

        using var arrDoc = AppState.ExtractJsonArray(noisyArray);
        Assert.NotNull(arrDoc);
        Assert.Equal(1, arrDoc!.RootElement.GetArrayLength());
        Assert.Equal("00008110-001A2B3C4D5E6F00", arrDoc.RootElement[0].GetProperty("UniqueDeviceID").GetString());

        const string noisyObject = """
        [INFO] debug {init}
        {"external_version_id":"864291042","version_string":"15.4.0","release_date":"2026-11-12"}
        """;
        var meta = AppState.ParseVersionMetaJson(noisyObject);
        Assert.NotNull(meta);
        Assert.Equal("15.4.0", meta!.Value.DisplayVersion);
    }

    [Fact]
    public void IpaInspector_Streams64BitFatMachOAndSlicesBeyond1MB()
    {
        var tmp = Path.Combine(Path.GetTempPath(), $"koffi_fat64_test_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmp);
        try
        {
            const string xmlPlist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0">
            <dict>
                <key>CFBundleDisplayName</key><string>Fat64 App</string>
                <key>CFBundleIdentifier</key><string>ru.fat64.app</string>
                <key>CFBundleShortVersionString</key><string>2.0.0</string>
                <key>CFBundleExecutable</key><string>Fat64Bin</string>
            </dict>
            </plist>
            """;

            // Build a 64-bit Universal Fat Mach-O (0xCAFEBABF big-endian) with 2 slices:
            // Slice 0 at offset 4096 (unencrypted cryptid = 0)
            // Slice 1 at offset 2,200,000 (> 2 MB! Beyond the old 1 MB cutoff, encrypted cryptid = 1)
            const int slice0Offset = 4096;
            const int slice1Offset = 2_200_000;
            var fatBin = new byte[slice1Offset + 128];

            BinaryPrimitives.WriteUInt32BigEndian(fatBin.AsSpan(0, 4), 0xCAFEBABFu); // FAT_MAGIC_64
            BinaryPrimitives.WriteUInt32BigEndian(fatBin.AsSpan(4, 4), 2u);          // nfat_arch = 2

            // fat_arch_64 #0 (32 bytes starting at offset 8)
            BinaryPrimitives.WriteUInt64BigEndian(fatBin.AsSpan(8 + 8, 8), slice0Offset);
            BinaryPrimitives.WriteUInt64BigEndian(fatBin.AsSpan(8 + 16, 8), 64UL);

            // fat_arch_64 #1 (32 bytes starting at offset 40)
            BinaryPrimitives.WriteUInt64BigEndian(fatBin.AsSpan(40 + 8, 8), slice1Offset);
            BinaryPrimitives.WriteUInt64BigEndian(fatBin.AsSpan(40 + 16, 8), 64UL);

            // Slice 0 header (cryptid = 0)
            BinaryPrimitives.WriteUInt32LittleEndian(fatBin.AsSpan(slice0Offset, 4), 0xFEEDFACFu);
            BinaryPrimitives.WriteUInt32LittleEndian(fatBin.AsSpan(slice0Offset + 16, 4), 1u);
            BinaryPrimitives.WriteUInt32LittleEndian(fatBin.AsSpan(slice0Offset + 32, 4), 0x2Cu);
            BinaryPrimitives.WriteUInt32LittleEndian(fatBin.AsSpan(slice0Offset + 36, 4), 24u);
            BinaryPrimitives.WriteUInt32LittleEndian(fatBin.AsSpan(slice0Offset + 48, 4), 0u);

            // Slice 1 header at 2.2 MB (cryptid = 1)
            BinaryPrimitives.WriteUInt32LittleEndian(fatBin.AsSpan(slice1Offset, 4), 0xFEEDFACFu);
            BinaryPrimitives.WriteUInt32LittleEndian(fatBin.AsSpan(slice1Offset + 16, 4), 1u);
            BinaryPrimitives.WriteUInt32LittleEndian(fatBin.AsSpan(slice1Offset + 32, 4), 0x2Cu);
            BinaryPrimitives.WriteUInt32LittleEndian(fatBin.AsSpan(slice1Offset + 36, 4), 24u);
            BinaryPrimitives.WriteUInt32LittleEndian(fatBin.AsSpan(slice1Offset + 48, 4), 1u);

            var ipaPath = Path.Combine(tmp, "Fat64.ipa");
            using (var zip = ZipFile.Open(ipaPath, ZipArchiveMode.Create))
            {
                using (var s = zip.CreateEntry("Payload/Fat64.app/Info.plist").Open())
                    s.Write(Encoding.UTF8.GetBytes(xmlPlist));
                using (var s = zip.CreateEntry("Payload/Fat64.app/Fat64Bin").Open())
                    s.Write(fatBin);
            }

            var inspected = IpaInspector.Inspect(ipaPath, checkDrm: true);
            Assert.True(inspected.IsValidIpa);
            Assert.True(inspected.IsFairPlayEncrypted);
        }
        finally
        {
            try { Directory.Delete(tmp, recursive: true); } catch { }
        }
    }

    [Fact]
    public void BrandDomainWordBoundary_AndDeviceUdidValidation()
    {
        Assert.Null(IconService.OfficialBrandDomain("iOS7 Classic", "com.demo.pass7"));
        Assert.Equal("s7.ru", IconService.OfficialBrandDomain("S7 Airlines", "билеты"));
        Assert.Equal("vtb.ru", IconService.OfficialBrandDomain("ВТБ Онлайн", ""));
        Assert.Equal("vk.com", IconService.OfficialBrandDomain("ВК Видео", ""));

        Assert.True(CatalogParser.IsValidDeviceUdid("00008110-001A2B3C4D5E6F00"));
        Assert.True(CatalogParser.IsValidDeviceUdid("abcdef0123456789abcdef0123456789abcdef01"));
        Assert.False(CatalogParser.IsValidDeviceUdid("-evil-flag"));
        Assert.False(CatalogParser.IsValidDeviceUdid("bad udid with spaces"));
        Assert.False(CatalogParser.IsValidDeviceUdid("short"));
    }

    [Fact]
    public void AnisetteUrlSanitization_AndSafeDumpHardening()
    {
        Assert.Equal("https://new.ani.sidestore.io", AppState.SanitizeAnisetteUrl("https://new.ani.sidestore.io"));
        Assert.Equal("http://127.0.0.1:6969", AppState.SanitizeAnisetteUrl("http://127.0.0.1:6969"));
        Assert.Equal("http://localhost:6969", AppState.SanitizeAnisetteUrl("http://localhost:6969"));
        Assert.Null(AppState.SanitizeAnisetteUrl("http://evil-remote.example.com:6969"));
        Assert.Null(AppState.SanitizeAnisetteUrl("https://good.example.com\n--evil"));

        var tmpDir = Path.Combine(Path.GetTempPath(), $"koffi_dumpharden_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmpDir);
        try
        {
            var dumpPath = Path.Combine(tmpDir, "untrusted_dump.json");
            var orphanId = Guid.NewGuid();
            File.WriteAllText(dumpPath, $$"""
            {
              "schemaVersion": 2,
              "settings": {
                "anisetteServerURL": "http://evil-remote.example.com",
                "installAfterDownload": false
              },
              "accounts": [
                { "id": "{{Guid.NewGuid()}}", "label": "FlagInject", "email": "-evil@apple.com", "region": "RU" },
                { "id": "{{Guid.NewGuid()}}", "label": "Valid", "email": "valid@apple.com", "region": "bad_reg" },
                { "id": "{{Guid.NewGuid()}}", "label": "Dup", "email": "VALID@apple.com", "region": "US" }
              ],
              "catalog": [
                {
                  "id": "demo_app",
                  "name": "Демо Банк",
                  "category": "Банки",
                  "iconUrl": "http://cdn.example.com/icon.png",
                  "preferredAccountId": "{{orphanId}}",
                  "editions": [
                    { "id": "ed1", "title": "Основная", "appId": "492224193", "bundleId": "", "fileSizeBytes": -500 },
                    { "id": "bad", "title": "Плохая", "appId": "abc", "bundleId": "-flag" }
                  ]
                }
              ],
              "signedHistory": []
            }
            """);

            var state = new AppState(new HeadlessPlatformServices(appData: tmpDir, downloads: Path.Combine(tmpDir, "dl")), startBackgroundTasks: false);
            state.ImportSafeDump(dumpPath, replaceExisting: true);

            // Insecure remote HTTP Anisette URL was rejected; default HTTPS preserved
            Assert.Equal("https://new.ani.sidestore.io", state.AnisetteServerUrl);
            Assert.False(state.InstallAfterDownload);

            // Flag-injected & duplicate emails were filtered out; invalid region normalized to RU
            Assert.Single(state.Accounts);
            Assert.Equal("valid@apple.com", state.Accounts[0].Email);
            Assert.Equal("RU", state.Accounts[0].Region);

            // Catalog item icon upgraded to https, negative size clamped, bad edition stripped, orphan account cleared
            var importedApp = Assert.Single(state.Catalog);
            Assert.Equal("https://cdn.example.com/icon.png", importedApp.IconUrl);
            Assert.Null(importedApp.PreferredAccountId);
            var ed = Assert.Single(importedApp.Editions);
            Assert.Equal(0L, ed.FileSizeBytes);

            state.Shutdown();
        }
        finally
        {
            try { Directory.Delete(tmpDir, recursive: true); } catch { }
        }
    }

    [Fact]
    public async Task ShellEngine_LineBufferFlushesNewlinelessStreamIn64KbChunks()
    {
        if (!File.Exists("/usr/bin/python3") && string.IsNullOrEmpty(ShellEngine.Shared.FindBinary("python3")))
            return;

        var pyBin = File.Exists("/usr/bin/python3") ? "/usr/bin/python3" : ShellEngine.Shared.FindBinary("python3");
        int emittedChunks = 0;

        var res = await ShellEngine.Shared.RunAsync(
            pyBin,
            ["-c", "import sys; sys.stdout.write('X' * 200000); sys.stdout.flush()"],
            timeout: TimeSpan.FromSeconds(10),
            onLine: _ => Interlocked.Increment(ref emittedChunks));

        Assert.Equal(0, res.ExitCode);
        Assert.True(emittedChunks >= 3);
    }

    [Fact]
    public void StreamLineThrottle_CoalescesHighFrequencyTicksButAlwaysPassesDiagnostics()
    {
        var throttle = new StreamLineThrottle(minIntervalMs: 60);
        Assert.True(throttle.ShouldEmit("10% 5.0 MB/s"));
        Assert.False(throttle.ShouldEmit("11% 5.1 MB/s"));
        Assert.True(throttle.ShouldEmit("Error: connection reset"));
        Assert.True(throttle.ShouldEmit("100% Complete"));
    }

    [Fact]
    public void IconService_DiskCacheIndexHitsInMemoryAndInvalidatesCleanly()
    {
        var tmpDir = Path.Combine(Path.GetTempPath(), $"koffi_iconidx_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmpDir);
        try
        {
            var platform = new HeadlessPlatformServices(appData: tmpDir);
            var prePath = Path.Combine(tmpDir, "IconCacheV2", IconService.GetHashedFileName("sberbank"));
            Directory.CreateDirectory(Path.GetDirectoryName(prePath)!);
            File.WriteAllBytes(prePath, new byte[512]);

            var icons = new IconService(platform);
            Assert.Null(icons.TryGetCachedPath("unknown_app"));
            var hit = icons.TryGetCachedPath("sberbank");
            Assert.Equal(prePath, hit);

            icons.InvalidateCachedEntry(prePath);
            Assert.Null(icons.TryGetCachedPath("sberbank"));
        }
        finally
        {
            try { Directory.Delete(tmpDir, recursive: true); } catch { }
        }
    }

    // MARK: - Pass 2 Deep Security, Fault-Tolerance & Performance Audit Tests

    [Fact]
    public void BinaryPlistReader_BlocksDagBillionLaughsAnd32BitUtf16Overflow()
    {
        // 1. Construct a non-cyclic DAG Billion-Laughs bplist00:
        // Object 0..13: each array of 15 refs pointing to object (i + 1), Object 14: leaf string "X"
        // Virtual tree size = 15^14 (~2.9 * 10^16 nodes) in < 400 bytes, with ZERO cycles!
        const int depthLevels = 14;
        const int fanout = 15;
        int numObjects = depthLevels + 1;

        using var body = new MemoryStream();
        body.Write("bplist00"u8);
        var offsets = new int[numObjects];

        for (int i = 0; i < depthLevels; i++)
        {
            offsets[i] = (int)body.Position;
            body.WriteByte((byte)(0xA0 | fanout)); // Array of 15 elements
            for (int f = 0; f < fanout; f++)
            {
                body.WriteByte((byte)(i + 1)); // all 15 slots point to next level
            }
        }
        offsets[depthLevels] = (int)body.Position;
        body.WriteByte(0x51); // 1-char ASCII string
        body.WriteByte((byte)'X');

        int offsetTablePos = (int)body.Position;
        for (int i = 0; i < numObjects; i++)
        {
            body.WriteByte((byte)offsets[i]);
        }

        Span<byte> trailer = stackalloc byte[32];
        trailer.Clear();
        trailer[6] = 1; // offsetIntSize = 1
        trailer[7] = 1; // objectRefSize = 1
        BinaryPrimitives.WriteInt64BigEndian(trailer.Slice(8, 8), numObjects);
        BinaryPrimitives.WriteInt64BigEndian(trailer.Slice(16, 8), 0); // topObject = 0
        BinaryPrimitives.WriteInt64BigEndian(trailer.Slice(24, 8), offsetTablePos);
        body.Write(trailer);

        var sw = System.Diagnostics.Stopwatch.StartNew();
        var dagResult = BinaryPlistReader.Read(body.ToArray());
        sw.Stop();

        Assert.Null(dagResult);
        Assert.True(sw.ElapsedMilliseconds < 1000, $"DAG bomb took too long: {sw.ElapsedMilliseconds}ms");

        // 2. Construct a bplist00 with UTF-16BE string charLen = 0x40000005 (32-bit charLen * 2 overflow test)
        using var ovf = new MemoryStream();
        ovf.Write("bplist00"u8);
        int objPos = (int)ovf.Position;
        ovf.WriteByte(0x6F); // UTF-16BE string with extended length
        ovf.WriteByte(0x12); // 4-byte integer length follows
        Span<byte> hugeCharLen = stackalloc byte[4];
        BinaryPrimitives.WriteUInt32BigEndian(hugeCharLen, 0x4000_0005u);
        ovf.Write(hugeCharLen);
        ovf.Write(new byte[16]);

        int ovfTablePos = (int)ovf.Position;
        ovf.WriteByte((byte)objPos);

        trailer.Clear();
        trailer[6] = 1;
        trailer[7] = 1;
        BinaryPrimitives.WriteInt64BigEndian(trailer.Slice(8, 8), 1);
        BinaryPrimitives.WriteInt64BigEndian(trailer.Slice(16, 8), 0);
        BinaryPrimitives.WriteInt64BigEndian(trailer.Slice(24, 8), ovfTablePos);
        ovf.Write(trailer);

        var ovfDict = BinaryPlistReader.ReadDictionary(ovf.ToArray());
        Assert.Empty(ovfDict);
    }

    [Fact]
    public void CredentialVault_RecursivelyStripsNestedPasswordsAndPassphrases()
    {
        var raw = Encoding.UTF8.GetBytes("""
        {
          "account": {
            "email": "nested@apple.com",
            "Password": "NestedPlaintextPassword1!",
            "keychain": {
              "passphrase": "NestedKeychainPassphrase2!"
            },
            "password_token": "keep_this_session_token"
          },
          "profiles": [
            { "password": "ArrayPlaintextPassword3!", "dsid": "112233" }
          ]
        }
        """);

        var sanitized = Encoding.UTF8.GetString(CredentialVault.SanitizeCredentialJsonBytes(raw));

        Assert.DoesNotContain("NestedPlaintextPassword1!", sanitized);
        Assert.DoesNotContain("NestedKeychainPassphrase2!", sanitized);
        Assert.DoesNotContain("ArrayPlaintextPassword3!", sanitized);
        Assert.Contains("keep_this_session_token", sanitized);
        Assert.Contains("112233", sanitized);
        Assert.Contains("nested@apple.com", sanitized);
    }

    [Fact]
    public void AppState_SanitizeLocalPath_BlocksRemoteUncNtlmLeakAndPreservesParallelsAndLocalDrives()
    {
        // Remote SMB / WebDAV UNC & device namespace paths must be rejected before File.Exists/Directory.Exists
        Assert.Null(AppState.SanitizeLocalPath(@"\\evil.attacker.com\share\ipatool.exe"));
        Assert.Null(AppState.SanitizeLocalPath(@"//evil.attacker.com/share/zsign.exe"));
        Assert.Null(AppState.SanitizeLocalPath(@"\\?\UNC\evil.attacker.com\share\downloads"));
        Assert.Null(AppState.SanitizeLocalPath(@"\\.\pipe\spoofed_pipe"));
        Assert.Null(AppState.SanitizeLocalPath(@"\\?\GLOBALROOT\Device\Harddisk0"));
        Assert.Null(AppState.SanitizeLocalPath("-cli-flag-injection"));
        Assert.Null(AppState.SanitizeLocalPath("https://evil.attacker.com/tool.exe"));
        Assert.Null(AppState.SanitizeLocalPath("C:\\bad\npath\\tool.exe"));

        // Valid Windows local drives, long-path drive prefix, Parallels host shares, and Unix test paths
        Assert.Equal(@"C:\Users\korenkoff\AppData\Local\Programs\KOFFi\Helpers\ipatool.exe",
            AppState.SanitizeLocalPath(@"C:\Users\korenkoff\AppData\Local\Programs\KOFFi\Helpers\ipatool.exe"));
        Assert.Equal(@"\\?\C:\Very\Long\Path\ipatool.exe",
            AppState.SanitizeLocalPath(@"\\?\C:\Very\Long\Path\ipatool.exe"));
        Assert.Equal(@"\\Mac\Home\Desktop\KOFFi for Windows",
            AppState.SanitizeLocalPath(@"\\Mac\Home\Desktop\KOFFi for Windows"));
        Assert.Equal(@"\\psf\Home\Downloads\KOFFi",
            AppState.SanitizeLocalPath(@"\\psf\Home\Downloads\KOFFi"));
        Assert.Equal("/tmp/koffi_local_test",
            AppState.SanitizeLocalPath("/tmp/koffi_local_test"));
    }

    [Fact]
    public async Task AtomicFileOperations_ValidatesPeHeadersBlocksZipBombAndMovesAtomically()
    {
        var tmpDir = Path.Combine(Path.GetTempPath(), $"koffi_pe_test_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmpDir);
        try
        {
            // 1. Valid minimal Windows PE ("MZ" + e_lfanew -> "PE\0\0")
            var validPe = new byte[2048];
            validPe[0] = 0x4D; // 'M'
            validPe[1] = 0x5A; // 'Z'
            BinaryPrimitives.WriteInt32LittleEndian(validPe.AsSpan(0x3C, 4), 0x80);
            validPe[0x80] = 0x50; // 'P'
            validPe[0x81] = 0x45; // 'E'
            validPe[0x82] = 0x00;
            validPe[0x83] = 0x00;
            Assert.True(AtomicFileOperations.IsValidWindowsPeBytes(validPe));

            byte[] validZipBytes;
            using (var ms = new MemoryStream())
            {
                using (var z = new ZipArchive(ms, ZipArchiveMode.Create, leaveOpen: true))
                {
                    using var s = z.CreateEntry("bin/ipatool-rs.exe").Open();
                    s.Write(validPe);
                }
                validZipBytes = ms.ToArray();
            }

            var outExe = Path.Combine(tmpDir, "ipatool.exe");
            AtomicFileOperations.ExtractValidatedPeFromZipBytes(
                validZipBytes,
                n => n.StartsWith("ipatool", StringComparison.OrdinalIgnoreCase) && n.EndsWith(".exe", StringComparison.OrdinalIgnoreCase),
                outExe);
            Assert.True(File.Exists(outExe));
            Assert.Equal(2048, new FileInfo(outExe).Length);

            // 2. Fake "MZ" file without valid "PE\0\0" signature must be rejected
            var fakeMz = new byte[2048];
            fakeMz[0] = 0x4D;
            fakeMz[1] = 0x5A;
            BinaryPrimitives.WriteInt32LittleEndian(fakeMz.AsSpan(0x3C, 4), 0x80);
            Assert.False(AtomicFileOperations.IsValidWindowsPeBytes(fakeMz));

            // 3. Oversized uncompressed entry exceeding maxUncompressedBytes (Zip Bomb defense) must throw InvalidDataException
            Assert.Throws<InvalidDataException>(() =>
                AtomicFileOperations.ExtractValidatedPeFromZipBytes(
                    validZipBytes,
                    n => n.EndsWith(".exe", StringComparison.OrdinalIgnoreCase),
                    Path.Combine(tmpDir, "bomb.exe"),
                    maxUncompressedBytes: 1024));

            // 4. Atomic MoveWithRetryAsync overwrites target cleanly
            var src = Path.Combine(tmpDir, "part.bin");
            var dst = Path.Combine(tmpDir, "final.bin");
            await File.WriteAllBytesAsync(src, [1, 2, 3, 4]);
            await File.WriteAllBytesAsync(dst, [9]);
            await AtomicFileOperations.MoveWithRetryAsync(src, dst);
            Assert.False(File.Exists(src));
            Assert.Equal([1, 2, 3, 4], await File.ReadAllBytesAsync(dst));
        }
        finally
        {
            try { Directory.Delete(tmpDir, recursive: true); } catch { }
        }
    }

    [Fact]
    public async Task IpaInspector_ExtractsLegacyIconPrefixAndAccountLibraryResolvesRemovedCatalogApps()
    {
        var tmpDir = Path.Combine(Path.GetTempPath(), $"koffi_legacyicon_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmpDir);
        try
        {
            // Minimal valid standard PNG (> 250 bytes so icon cache accepts it)
            var pngPayload = new byte[320];
            byte[] pngSig = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
            pngSig.CopyTo(pngPayload, 0);

            var ipaPath = Path.Combine(tmpDir, "Legacy.ipa");
            using (var zip = ZipFile.Open(ipaPath, ZipArchiveMode.Create))
            {
                using var s = zip.CreateEntry("Payload/Legacy.app/Icon-60@3x.png").Open();
                s.Write(pngPayload);
            }

            var (_, embeddedBytes) = IpaInspector.ExtractIconSourceFromIpa(ipaPath);
            Assert.NotNull(embeddedBytes);
            Assert.Equal(320, embeddedBytes!.Length);

            // Removed RU app in Apple purchase JSON (only adamId, no title/icon on Apple's lookup servers)
            var catalog = new List<CatalogApp>
            {
                new()
                {
                    Id = "sberbank",
                    Name = "СберБанк Онлайн",
                    Category = "Банки",
                    IconUrl = "https://cdn.example.com/sber.png",
                    Editions =
                    [
                        new() { Id = "ed1", Title = "Вслед", AppId = "6836889555", BundleId = "ru.sber.vsled" }
                    ]
                }
            };
            var account = new AppleAccountProfile { Label = "RU", Email = "test@apple.com", Region = "RU" };
            const string capturedJson = """{"purchases":[{"adamId":"6836889555","purchaseDate":"2026-12-05"}]}""";

            var items = await AccountLibraryService.Shared.ExtractPurchasesFromCapturedJsonAsync(capturedJson, account, catalog);
            var item = Assert.Single(items);
            Assert.Equal("СберБанк Онлайн", item.Name);
            Assert.Equal("Вслед", item.EditionTitle);
            Assert.Equal("ru.sber.vsled", item.BundleId);
            Assert.Equal("https://cdn.example.com/sber.png", item.IconUrl);
        }
        finally
        {
            try { Directory.Delete(tmpDir, recursive: true); } catch { }
        }
    }

    /// <summary>
    /// Simulates a single-threaded WPF Dispatcher where InvokeOnUI is asynchronous fire-and-forget (BeginInvoke)
    /// while InvokeOnUIAsync awaits completion in FIFO order on the UI lane.
    /// </summary>
    private sealed class AsyncSimulatedPlatformServices(string appData) : IPlatformServices
    {
        private readonly SemaphoreSlim _uiLane = new(1, 1);

        public void InvokeOnUI(Action action) => _ = InvokeOnUIAsync(action);

        public async Task InvokeOnUIAsync(Action action)
        {
            await _uiLane.WaitAsync().ConfigureAwait(false);
            try
            {
                await Task.Delay(5).ConfigureAwait(false);
                action();
            }
            finally
            {
                _uiLane.Release();
            }
        }

        public async Task<T> InvokeOnUIAsync<T>(Func<T> func)
        {
            await _uiLane.WaitAsync().ConfigureAwait(false);
            try
            {
                await Task.Delay(5).ConfigureAwait(false);
                return func();
            }
            finally
            {
                _uiLane.Release();
            }
        }
        public bool IsApplicationActive() => true;
        public string GetMachineIdentifier() => "test-machine";
        public string GetAppDataDirectory() => appData;
        public string GetDefaultDownloadsDirectory() => Path.Combine(appData, "dl");
        public string GetAppBaseDirectory() => AppContext.BaseDirectory;
        public bool MoveToTrash(string path) => true;
        public void OpenFolder(string path) { }
        public void RevealFileInExplorer(string filePath) { }
        public void DeleteAccountWebData(Guid accountId) { }
        public void SyncExpiringSignatureNotifications(IReadOnlyList<SignedAppRecord> records) { }
        public void StartUsbMonitor(Action onDeviceChanged) { }
        public void StopUsbMonitor() { }
        public bool IsAppleMobileDeviceServiceReady() => true;
    }
}
