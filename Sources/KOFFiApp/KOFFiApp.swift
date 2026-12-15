import SwiftUI
import AppKit
import KOFFiCore

@MainActor
final class KOFFiAppDelegate: NSObject, NSApplicationDelegate {
    var onOpenIPAs: (([URL]) -> Void)?
    var onBecomeActive: (() -> Void)?
    var onTerminate: (() -> Void)?
    private var bufferedOpenURLs: [URL] = []

    func bind(state: AppState, onDismissWizardIfReady: @escaping () -> Void) {
        onOpenIPAs = { [weak state] urls in
            if let ipa = urls.first(where: { $0.pathExtension.lowercased() == "ipa" }) {
                onDismissWizardIfReady()
                state?.openIncomingIPA(url: ipa)
                NSApp.activate()
            }
        }
        onBecomeActive = { [weak state] in
            guard let state, !state.isBusy else { return }
            Task { await state.refreshDevices(silent: true) }
        }
        onTerminate = { [weak state] in
            state?.shutdown()
        }
        if !bufferedOpenURLs.isEmpty {
            let pending = bufferedOpenURLs
            bufferedOpenURLs.removeAll()
            onOpenIPAs?(pending)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let ipas = urls.filter { $0.pathExtension.lowercased() == "ipa" }
        guard !ipas.isEmpty else { return }
        if let onOpenIPAs {
            onOpenIPAs(ipas)
        } else {
            bufferedOpenURLs.append(contentsOf: ipas)
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        onBecomeActive?()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let onTerminate {
            onTerminate()
        } else {
            KeychainVault.shared.clearActiveIpatoolSlotSync()
        }
    }
}

@main
struct KOFFiApp: App {
    @NSApplicationDelegateAdaptor(KOFFiAppDelegate.self) private var appDelegate
    @State private var state = AppState()
    @State private var wizardDismissed = false

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
    }

    private var needsSetup: Bool {
        if wizardDismissed { return false }
        let currentPath = URL(fileURLWithPath: Bundle.main.bundlePath).standardizedFileURL.path
        let userAppsPrefix = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications")
            .standardizedFileURL.path + "/"
        let savedPath = UserDefaults.standard.string(forKey: "koffi.acceptedInstallPath") ?? ""
        let inAcceptedLocation = currentPath.hasPrefix("/Applications/")
            || currentPath.hasPrefix(userAppsPrefix)
            || (!savedPath.isEmpty && currentPath == savedPath)
        return !inAcceptedLocation || !state.missingRequiredTools.isEmpty
    }

    var body: some Scene {
        Window("KOFFi", id: "main") {
            Group {
                if needsSetup {
                    SetupWizardView {
                        wizardDismissed = true
                    }
                } else {
                    MainView()
                }
            }
            .environment(state)
            .onAppear {
                appDelegate.bind(state: state) {
                    if state.missingRequiredTools.isEmpty {
                        wizardDismissed = true
                    }
                }
            }
        }
        .windowStyle(.automatic)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("О KOFFi") {
                    let ver = AppState.appVersion
                    let credits = NSAttributedString(
                        string: "Нативный менеджер приложений iOS для macOS (Apple Silicon).\nРаботает полностью локально без сторонних серверов.",
                        attributes: [
                            .font: NSFont.systemFont(ofSize: 11),
                            .foregroundColor: NSColor.secondaryLabelColor
                        ]
                    )
                    NSApplication.shared.orderFrontStandardAboutPanel(options: [
                        .applicationName: "KOFFi",
                        .applicationVersion: ver,
                        .credits: credits
                    ])
                }
            }

            CommandGroup(replacing: .appSettings) {
                Button("Настройки…") {
                    state.selectedTab = .settings
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandGroup(replacing: .newItem) {
                Button("Установить файл .ipa…") {
                    state.openIPAFromMenu()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Открыть папку загрузок") {
                    NSWorkspace.shared.open(state.downloadsDir)
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Divider()

                Button("Сохранить дамп настроек…") {
                    state.exportDumpFromMenu()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])

                Button("Загрузить дамп настроек…") {
                    state.importDumpFromMenu()
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            }

            CommandMenu("Навигация") {
                Button("Магазин") { state.selectedTab = .store }
                    .keyboardShortcut("1", modifiers: .command)
                Button("Скачанные") { state.selectedTab = .library }
                    .keyboardShortcut("2", modifiers: .command)
                Button("Установить файл") { state.selectedTab = .installFile }
                    .keyboardShortcut("3", modifiers: .command)
                Button("Мой iPhone") { state.selectedTab = .myDevice }
                    .keyboardShortcut("4", modifiers: .command)
                Button("Аккаунты") { state.selectedTab = .accounts }
                    .keyboardShortcut("5", modifiers: .command)
                Button("Настройки") { state.selectedTab = .settings }
                    .keyboardShortcut("6", modifiers: .command)

                Divider()

                Button("Обновить базу приложений") {
                    Task { await state.syncAllCatalogs() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(state.isSyncingCatalog)

                Button("Обновить скачанные файлы") {
                    Task { await state.scanLocalLibrary() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            }

            CommandMenu("Устройство") {
                if state.devices.isEmpty {
                    Text("iPhone не подключён")
                } else {
                    ForEach(state.devices) { dev in
                        Button {
                            state.selectDevice(udid: dev.udid)
                        } label: {
                            let label = "\(dev.name) (iOS \(dev.iosVersion))"
                            if dev.udid == state.selectedDeviceUDID {
                                Text("✓ \(label)")
                            } else {
                                Text(label)
                            }
                        }
                    }
                }

                Divider()

                Button("Обновить список устройств") {
                    Task {
                        await state.refreshDevices()
                        await state.loadDeviceDetails()
                    }
                }
                .keyboardShortcut("u", modifiers: .command)

                Button("Открыть библиотеку устройства") {
                    state.selectedTab = .myDevice
                }
            }

            CommandMenu("Аккаунты") {
                if state.accounts.isEmpty {
                    Text("Нет добавленных аккаунтов")
                } else {
                    ForEach(state.accounts) { acc in
                        Button {
                            if acc.hasStoredToken {
                                Task { await state.switchAccount(acc) }
                            } else {
                                state.openLogin(prefill: acc)
                            }
                        } label: {
                            let label = "\(acc.label) [\(acc.region)]"
                            if acc.id == state.activeAccountId {
                                Text("✓ \(label)")
                            } else {
                                Text(label)
                            }
                        }
                        .disabled(state.isBusy)
                    }
                }

                Divider()

                Button("Добавить Apple Account…") {
                    state.openLogin(prefill: nil)
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])
            }

            CommandGroup(replacing: .help) {
                Button("Памятка по безопасности Apple ID") {
                    state.showSafetyGuideSheet = true
                }

                Button("Открыть журнал событий") {
                    state.openLogsFromMenu()
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])

                Divider()

                Button("Проверить движки") {
                    state.detectTools()
                    state.statusText = state.missingRequiredTools.isEmpty
                        ? "Все основные движки на месте"
                        : "Не найдены: \(state.missingRequiredTools.joined(separator: ", "))"
                }
            }
        }
    }
}
