import SwiftUI
import AppKit

struct SettingsView: View {
    @Environment(AppState.self) var state
    @State private var replaceOnImport = false
    @State private var showProTools = false
    @State private var showLogs = false

    private static let dumpDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        return df
    }()

    private static let lastSyncFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .short
        df.timeStyle = .short
        return df
    }()

    private var defaultDumpName: String {
        "KOFFi-dump-\(Self.dumpDateFormatter.string(from: Date())).json"
    }

    private var lastSyncLabel: String {
        guard let date = state.lastCatalogSync else { return "Ещё не обновлялась" }
        return Self.lastSyncFormatter.string(from: date)
    }

    @ViewBuilder
    private func engineRow(name: String, path: Binding<String>, optional: Bool = false) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(path.wrappedValue.isEmpty ? (optional ? Color.secondary.opacity(0.5) : KoffiPalette.dangerText) : KoffiPalette.successText)
                .frame(width: 8, height: 8)
            Text(name).frame(width: 145, alignment: .leading)
            TextField(optional ? "опционально" : "не найден", text: path)
                .koffiInputField(verticalPadding: 6)
        }
        .font(.caption)
    }

    var body: some View {
        @Bindable var state = state
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Настройки").font(.title2.bold())

                SectionCard(title: "База приложений", icon: "icloud.and.arrow.down") {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Открытые источники • \(state.catalog.count) прил.")
                                .font(.subheadline.weight(.medium))
                            Text("Последнее обновление: \(lastSyncLabel)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Обновить сейчас") {
                            Task { await state.syncAllCatalogs() }
                        }
                        .koffiGlassButton(prominent: true)
                        .disabled(state.isSyncingCatalog)
                    }
                }

                SectionCard(title: "Резервная копия и перенос (Дамп)", icon: "externaldrive.badge.checkmark") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Сохраняет список приложений, привязки к аккаунтам и настройки. Из соображений безопасности сохраняются только email — пароли на другом Mac нужно ввести заново, а сертификаты не сохраняются вообще.")
                            .font(.caption).foregroundStyle(.secondary)

                        Toggle("Полностью заменять текущие настройки при импорте", isOn: $replaceOnImport).font(.caption)

                        HStack(spacing: 10) {
                            Button {
                                if let url = saveDumpFile(defaultName: defaultDumpName) { state.exportSafeDump(to: url) }
                            } label: { Label("Сохранить дамп…", systemImage: "square.and.arrow.up") }
                            .koffiGlassButton(prominent: true)

                            Button {
                                if let path = pickFile(extensions: ["json"]) {
                                    state.importSafeDump(from: URL(fileURLWithPath: path), replaceExisting: replaceOnImport)
                                }
                            } label: { Label("Загрузить дамп…", systemImage: "square.and.arrow.down") }
                            .koffiGlassButton()
                        }
                    }
                }

                SectionCard(title: "Основные", icon: "slider.horizontal.3") {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("Сразу устанавливать приложения на iPhone после скачивания", isOn: $state.installAfterDownload)
                        Divider()
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Папка загрузок").font(.subheadline.weight(.medium))
                                Text(state.downloadsDir.path)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            GlassGroup(spacing: 6) {
                                HStack(spacing: 6) {
                                    Button("Изменить…") {
                                        if let url = pickDirectory(title: "Выберите папку для скачанных .ipa", initialURL: state.downloadsDir) {
                                            state.setDownloadsDirectory(url)
                                        }
                                    }
                                    .koffiGlassButton()
                                    .controlSize(.small)

                                    if state.customDownloadsPath != nil {
                                        Button("По умолчанию") {
                                            state.resetDownloadsDirectory()
                                        }
                                        .koffiGlassButton()
                                        .controlSize(.small)
                                    }

                                    Button("Finder") {
                                        NSWorkspace.shared.open(state.downloadsDir)
                                    }
                                    .koffiGlassButton()
                                    .controlSize(.small)
                                }
                            }
                        }
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Кэш иконок").font(.subheadline.weight(.medium))
                                Text("Иконки из App Store и скачанных .ipa").font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Очистить кэш иконок") {
                                IconManager.shared.clearCache()
                                state.statusText = "Кэш иконок очищен"
                            }
                            .koffiGlassButton()
                            .controlSize(.small)
                        }
                    }
                }

                DisclosureGroup("Для продвинутых (движки ARM64, Anisette, журнал)", isExpanded: $showProTools) {
                    VStack(alignment: .leading, spacing: 10) {
                        engineRow(name: "ipatool", path: $state.ipatoolPath)
                        engineRow(name: "zsign", path: $state.zsignPath)
                        engineRow(name: "pymobiledevice3", path: $state.pymobiledevice3Path)
                        engineRow(name: "7-day CLI (emload)", path: $state.sideloadCLIPath, optional: true)
                        LabeledContent("Anisette сервер") {
                            TextField("", text: $state.anisetteServerURL)
                                .koffiInputField(verticalPadding: 6)
                        }
                        .font(.caption)

                        HStack {
                            Button("Найти движки") { state.detectTools(forceReset: true) }.koffiGlassButton()
                            Button(showLogs ? "Скрыть журнал" : "Журнал (\(state.logs.count))") { showLogs.toggle() }.koffiGlassButton()
                            Button("Сбросить каталог") { state.resetCatalogToDefaults() }.koffiGlassButton()
                        }

                        if showLogs {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 3) {
                                    ForEach(Array(state.logs.enumerated()), id: \.offset) { _, line in
                                        Text(line).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                                    }
                                }
                                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(height: 160)
                            .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                    .padding(.top, 12)
                }
                .padding(18)
                .koffiGlassPanel(cornerRadius: KoffiRadius.large)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 24)
        }
        .onAppear {
            if !state.missingRequiredTools.isEmpty { showProTools = true }
            if state.openProToolsSignal > 0 { showProTools = true }
            if state.openLogsSignal > 0 {
                showProTools = true
                showLogs = true
            }
        }
        .onChange(of: state.openProToolsSignal) { _, _ in
            showProTools = true
        }
        .onChange(of: state.openLogsSignal) { _, _ in
            showProTools = true
            showLogs = true
        }
    }
}
