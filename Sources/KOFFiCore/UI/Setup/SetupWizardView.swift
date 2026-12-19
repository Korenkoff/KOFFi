import SwiftUI
import AppKit
import CryptoKit

private struct RightClickCapture: NSViewRepresentable {
    let onRightClick: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onRightClick: onRightClick)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onRightClick = onRightClick
        context.coordinator.attach(to: nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Coordinator {
        var onRightClick: () -> Void
        private weak var hostView: NSView?
        private var monitor: Any?

        init(onRightClick: @escaping () -> Void) {
            self.onRightClick = onRightClick
        }

        func attach(to view: NSView) {
            hostView = view
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
                let isContextClick = event.type == .rightMouseDown
                    || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
                guard isContextClick, let self, let view = self.hostView, let win = view.window, event.window === win else {
                    return event
                }
                let pt = view.convert(event.locationInWindow, from: nil)
                if view.bounds.contains(pt) {
                    DispatchQueue.main.async {
                        self.onRightClick()
                    }
                    return nil
                }
                return event
            }
        }

        func detach() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit {
            detach()
        }
    }
}

private struct WizardLocationRow: View {
    let title: String
    let subtitle: String
    let icon: String
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.body)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(KoffiPalette.successText)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: KoffiRadius.hover, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : (isHovering ? Color.primary.opacity(0.08) : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

public struct SetupWizardView: View {
    private enum CheckStatus {
        case ready
        case pendingAuto
        case error
    }

    @Environment(AppState.self) var state
    let onFinish: () -> Void

    @State private var isInstalling = false
    @State private var currentStep = ""
    @State private var progress: Double = 0
    @State private var errorMessage = ""
    @State private var installDirectory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true)
    @State private var showInstallLocationPopover = false

    public init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
    }

    private var isAppleSilicon: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    private var targetAppURL: URL {
        installDirectory.appendingPathComponent("KOFFi.app", isDirectory: true)
    }

    private var isInTargetDirectory: Bool {
        let current = URL(fileURLWithPath: Bundle.main.bundlePath).standardizedFileURL.path
        let target = targetAppURL.standardizedFileURL.path
        return current == target
    }

    private var presetLocations: [(title: String, subtitle: String, icon: String, url: URL)] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            ("Программы", "/Applications", "folder.fill", URL(fileURLWithPath: "/Applications", isDirectory: true)),
            ("Мои программы", "~/Applications", "person.crop.rectangle.stack", home.appendingPathComponent("Applications", isDirectory: true)),
            ("Рабочий стол", "~/Desktop", "menubar.dock.rectangle", home.appendingPathComponent("Desktop", isDirectory: true))
        ]
    }

    private var isCustomLocationSelected: Bool {
        let current = installDirectory.standardizedFileURL.path
        return !presetLocations.contains { $0.url.standardizedFileURL.path == current }
    }

    private var installDirectoryDisplayName: String {
        let std = installDirectory.standardizedFileURL.path
        if let preset = presetLocations.first(where: { $0.url.standardizedFileURL.path == std }) {
            return preset.title
        }
        return installDirectory.lastPathComponent
    }

    private var installDirectoryShortPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = installDirectory.standardizedFileURL.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private var installerHeroIcon: NSImage {
        if let named = NSImage(named: NSImage.Name("UIcon")), named.isValid {
            return named
        }
        if let url = Bundle.main.url(forResource: "UIcon", withExtension: "icns"),
           let img = NSImage(contentsOf: url), img.isValid {
            return img
        }
        return NSApp.applicationIconImage
    }

    private var bundledCoreReady: Bool {
        !state.ipatoolPath.isEmpty && !state.zsignPath.isEmpty
    }

    private var allToolsReady: Bool {
        state.missingRequiredTools.isEmpty
    }

    private func chooseCustomInstallDirectory() {
        if let url = pickDirectory(title: "Выберите папку для установки KOFFi", initialURL: installDirectory) {
            installDirectory = url
        }
    }

    @ViewBuilder
    private var locationPopoverContent: some View {
        GlassGroup(spacing: 6) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Местоположение установки")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 2)

                ForEach(presetLocations, id: \.subtitle) { loc in
                    let selected = (installDirectory.standardizedFileURL.path == loc.url.standardizedFileURL.path)
                    WizardLocationRow(
                        title: loc.title,
                        subtitle: loc.subtitle,
                        icon: loc.icon,
                        isSelected: selected
                    ) {
                        installDirectory = loc.url
                        showInstallLocationPopover = false
                    }
                }

                if isCustomLocationSelected {
                    WizardLocationRow(
                        title: installDirectoryDisplayName,
                        subtitle: installDirectoryShortPath,
                        icon: "folder.badge.gearshape",
                        isSelected: true
                    ) {
                        showInstallLocationPopover = false
                    }
                }

                Divider().padding(.vertical, 3)

                WizardLocationRow(
                    title: "Выбрать другую папку…",
                    subtitle: "Указать вручную в Finder",
                    icon: "folder.badge.plus",
                    isSelected: false
                ) {
                    showInstallLocationPopover = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        chooseCustomInstallDirectory()
                    }
                }
            }
            .padding(10)
            .frame(width: 280)
        }
    }

    public var body: some View {
        ZStack {
            VStack(spacing: 18) {
                VStack(spacing: 10) {
                    Image(nsImage: installerHeroIcon)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 176, height: 176)

                    Text("Установка KOFFi")
                        .font(.largeTitle.bold())
                    Text("Проверяем совместимость и подготавливаем всё для работы с iPhone")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }

                VStack(spacing: 0) {
                    checkRow(
                        title: "Совместимость Mac (Apple Silicon)",
                        subtitle: isAppleSilicon ? "Процессор Apple Silicon поддерживается" : "Требуется Mac на Apple Silicon (M1–M4)",
                        status: isAppleSilicon ? .ready : .error
                    )
                    Divider().padding(.leading, 36)
                    checkRow(
                        title: "Папка «\(installDirectoryDisplayName)»",
                        subtitle: isInTargetDirectory
                            ? "Установлено в \(installDirectoryShortPath)"
                            : "Скопируем KOFFi в \(installDirectoryShortPath)",
                        status: isInTargetDirectory ? .ready : .pendingAuto
                    ) {
                        if !isInstalling {
                            Button("Изменить…") {
                                showInstallLocationPopover.toggle()
                            }
                            .koffiGlassButton()
                            .controlSize(.small)
                            .popover(isPresented: $showInstallLocationPopover, arrowEdge: .trailing) {
                                locationPopoverContent
                            }
                        }
                    }
                    Divider().padding(.leading, 36)
                    checkRow(
                        title: "Модули App Store и подписи",
                        subtitle: bundledCoreReady ? "Вшиты внутрь KOFFi" : "Не найдены вшитые ipatool / zsign",
                        status: bundledCoreReady ? .ready : .error
                    )
                    Divider().padding(.leading, 36)
                    checkRow(
                        title: "Модуль подключения iPhone",
                        subtitle: !state.pymobiledevice3Path.isEmpty ? "Готов к работе" : "Скачается автоматически за ~15 секунд",
                        status: !state.pymobiledevice3Path.isEmpty ? .ready : .pendingAuto
                    )
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .koffiGlassPanel(cornerRadius: KoffiRadius.large)
                .frame(maxWidth: 500)

                ZStack {
                    if isInstalling {
                        VStack(spacing: 6) {
                            ProgressView(value: progress)
                                .progressViewStyle(.linear)
                                .frame(maxWidth: 420)
                            Text(currentStep)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .transition(.opacity)
                    } else if !errorMessage.isEmpty {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(KoffiPalette.dangerText)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: 460, minHeight: 40, maxHeight: 40)
                .animation(.snappy(duration: 0.25), value: isInstalling)
                .animation(.snappy(duration: 0.25), value: errorMessage)

                GlassGroup(spacing: 12) {
                    HStack(spacing: 12) {
                        if !isInstalling {
                            Button("Пропустить") {
                                onFinish()
                            }
                            .controlSize(.large)
                            .koffiGlassButton()
                        }

                        Button(actionButtonTitle) {
                            Task { await runAutomaticSetup() }
                        }
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                        .koffiGlassButton(prominent: true)
                        .disabled(isInstalling || !isAppleSilicon)
                        .background(
                            RightClickCapture {
                                guard !isInstalling else { return }
                                showInstallLocationPopover.toggle()
                            }
                        )
                    }
                }
            }
            .padding(28)
        }
        .frame(minWidth: 680, minHeight: 650)
    }

    private var actionButtonTitle: String {
        if isInstalling { return "Устанавливаем..." }
        if isInTargetDirectory && allToolsReady { return "Начать работу" }
        if !isInTargetDirectory && allToolsReady {
            let std = installDirectory.standardizedFileURL.path
            let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop").standardizedFileURL.path
            if std == desktop { return "Установить на «Рабочий стол»" }
            return "Установить в «\(installDirectoryDisplayName)»"
        }
        return "Установить всё автоматически"
    }

    @ViewBuilder
    private func checkRow<Trailing: View>(
        title: String,
        subtitle: String,
        status: CheckStatus,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) -> some View {
        HStack(spacing: 12) {
            Group {
                switch status {
                case .ready:
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(KoffiPalette.successText)
                case .pendingAuto:
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(Color.accentColor)
                case .error:
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(KoffiPalette.dangerText)
                }
            }
            .font(.title3)
            .symbolRenderingMode(.hierarchical)
            .frame(width: 24, alignment: .center)

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            trailing()
        }
        .padding(.vertical, 10)
    }

    private func runAutomaticSetup() async {
        try? FileManager.default.createDirectory(at: installDirectory, withIntermediateDirectories: true)
        errorMessage = ""

        if isInTargetDirectory && allToolsReady {
            onFinish()
            return
        }

        isInstalling = true
        defer { isInstalling = false }

        if state.pymobiledevice3Path.isEmpty {
            do {
                try await installPymobiledevice3Silently()
                state.detectTools()
            } catch {
                errorMessage = "Не удалось установить модуль подключения iPhone: \(error.localizedDescription)"
                return
            }
        }

        if !isInTargetDirectory {
            currentStep = "Копируем KOFFi в папку «\(installDirectoryDisplayName)»..."
            progress = 0.92
            let sourceURL = Bundle.main.bundleURL
            let preferredDir = installDirectory
            do {
                let targetURL = try await Task.detached(priority: .userInitiated) {
                    try Self.copySelfToApplications(sourceURL: sourceURL, installDirectory: preferredDir)
                }.value
                UserDefaults.standard.set(targetURL.standardizedFileURL.path, forKey: "koffi.acceptedInstallPath")
                let actualDir = targetURL.deletingLastPathComponent().standardizedFileURL.path
                let userAppsPath = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Applications").standardizedFileURL.path
                let actualDirName: String
                if actualDir == "/Applications" {
                    actualDirName = "Программы"
                } else if actualDir == userAppsPath {
                    actualDirName = "Мои программы"
                } else {
                    actualDirName = targetURL.deletingLastPathComponent().lastPathComponent
                }
                progress = 1.0
                currentStep = "Запускаем KOFFi из папки «\(actualDirName)»..."
                let config = NSWorkspace.OpenConfiguration()
                config.createsNewApplicationInstance = true
                _ = try await NSWorkspace.shared.openApplication(at: targetURL, configuration: config)
                try? await Task.sleep(for: .milliseconds(300))
                NSApp.terminate(nil)
                return
            } catch {
                errorMessage = "Не удалось скопировать в \(installDirectoryShortPath): \(error.localizedDescription)."
                return
            }
        }

        progress = 1.0
        onFinish()
    }

    private func installPymobiledevice3Silently() async throws {
        let fm = FileManager.default
        let localBin = fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin", isDirectory: true)
        try fm.createDirectory(at: localBin, withIntermediateDirectories: true)
        let uvPath = localBin.appendingPathComponent("uv").path

        if !fm.isExecutableFile(atPath: uvPath) {
            currentStep = "Скачиваем портативный менеджер пакетов..."
            progress = 0.18

            let tmp = fm.temporaryDirectory.appendingPathComponent("koffi_uv_\(UUID().uuidString)")
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            let archive = tmp.appendingPathComponent("uv.tar.gz")
            let archiveURL = URL(string: "https://github.com/astral-sh/uv/releases/latest/download/uv-aarch64-apple-darwin.tar.gz")!
            let shaURL = URL(string: "https://github.com/astral-sh/uv/releases/latest/download/uv-aarch64-apple-darwin.tar.gz.sha256")!

            async let shaFetch = URLSession.shared.data(from: shaURL)
            let (downloadedTempURL, resp) = try await URLSession.shared.download(from: archiveURL)
            if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                try? fm.removeItem(at: downloadedTempURL)
                throw NSError(domain: "KOFFi", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
            }
            try fm.moveItem(at: downloadedTempURL, to: archive)

            // Проверяем контрольную сумму SHA-256 перед распаковкой
            currentStep = "Проверяем контрольную сумму SHA-256..."
            progress = 0.34
            let (shaData, shaResp) = try await shaFetch
            if let http = shaResp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw NSError(domain: "KOFFi", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "Не удалось получить SHA-256 для uv (HTTP \(http.statusCode))"])
            }
            let expectedHash = String(decoding: shaData, as: UTF8.self)
                .split(whereSeparator: \.isWhitespace)
                .first
                .map { String($0).lowercased() } ?? ""
            guard expectedHash.count == 64 && expectedHash.allSatisfy(\.isHexDigit) else {
                throw NSError(domain: "KOFFi", code: 2, userInfo: [NSLocalizedDescriptionKey: "Некорректный формат SHA-256 для uv"])
            }
            let actualHash = try await Task.detached(priority: .userInitiated) {
                try Self.sha256Hex(ofFileAt: archive)
            }.value
            guard actualHash == expectedHash else {
                throw NSError(domain: "KOFFi", code: 3, userInfo: [NSLocalizedDescriptionKey: "Контрольная сумма SHA-256 не совпала — загрузка прервана"])
            }

            currentStep = "Распаковываем компоненты..."
            progress = 0.45
            let tarRes = try await ShellEngine.shared.run("/usr/bin/tar", args: ["-xzf", archive.path, "-C", tmp.path], timeout: .seconds(60))
            guard tarRes.exitCode == 0 else {
                throw NSError(domain: "KOFFi", code: Int(tarRes.exitCode), userInfo: [NSLocalizedDescriptionKey: tarRes.stderr])
            }

            let extractedUV = tmp.appendingPathComponent("uv-aarch64-apple-darwin/uv")
            let vals = try? extractedUV.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard vals?.isSymbolicLink != true, vals?.isRegularFile == true else {
                throw NSError(domain: "KOFFi", code: 4, userInfo: [NSLocalizedDescriptionKey: "В архиве uv обнаружен некорректный файл"])
            }
            try? fm.removeItem(atPath: uvPath)
            try fm.copyItem(at: extractedUV, to: URL(fileURLWithPath: uvPath))
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: uvPath)
        }

        currentStep = "Устанавливаем модуль подключения iPhone (pymobiledevice3)..."
        progress = 0.68
        let installRes = try await ShellEngine.shared.run(
            uvPath,
            args: ["tool", "install", "--force", "--managed-python", "pymobiledevice3"],
            timeout: .seconds(300)
        ) { line in
            Task { @MainActor in
                state.log(line)
            }
        }
        guard installRes.exitCode == 0 else {
            throw NSError(domain: "KOFFi", code: Int(installRes.exitCode), userInfo: [NSLocalizedDescriptionKey: installRes.stderr])
        }
        progress = 0.88
    }

    private nonisolated static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 256 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func copySelfToApplications(sourceURL: URL, installDirectory: URL) throws -> URL {
        let fm = FileManager.default
        let targetDir: URL

        try? fm.createDirectory(at: installDirectory, withIntermediateDirectories: true)
        if fm.isWritableFile(atPath: installDirectory.path) {
            targetDir = installDirectory
        } else {
            let userApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
            try fm.createDirectory(at: userApps, withIntermediateDirectories: true)
            targetDir = userApps
        }

        let destURL = targetDir.appendingPathComponent("KOFFi.app")
        if sourceURL.standardizedFileURL.path == destURL.standardizedFileURL.path {
            return destURL
        }

        let stagingURL = targetDir.appendingPathComponent(".KOFFi.app.staging.\(UUID().uuidString)")
        defer { try? fm.removeItem(at: stagingURL) }
        try fm.copyItem(at: sourceURL, to: stagingURL)

        if fm.fileExists(atPath: destURL.path) {
            _ = try fm.replaceItemAt(destURL, withItemAt: stagingURL, backupItemName: nil, options: [.usingNewMetadataOnly])
        } else {
            try fm.moveItem(at: stagingURL, to: destURL)
        }
        return destURL
    }
}
