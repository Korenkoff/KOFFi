import SwiftUI
import AppKit

private struct LocalIPARowView<Icon: View>: View {
    let appName: String
    let subtitle: String
    let fileName: String
    @ViewBuilder let icon: () -> Icon
    let onSign: () -> Void
    let onInstall: () -> Void
    let onRevealInFinder: () -> Void
    let onTrash: () -> Void

    var body: some View {
        GlassListRow { _ in
            HStack(spacing: 12) {
                icon()

                VStack(alignment: .leading, spacing: 2) {
                    Text(appName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(fileName)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    Button("Подписать", action: onSign)
                        .fixedSize(horizontal: true, vertical: false)
                        .koffiGlassButton()
                        .controlSize(.small)

                    Button(action: onInstall) {
                        Text("Установить")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .koffiGlassButton()
                    .controlSize(.small)

                    Button(role: .destructive, action: onTrash) {
                        Image(systemName: "trash")
                    }
                    .help("Переместить в Корзину")
                    .koffiGlassIconButton()
                    .controlSize(.small)
                }
            }
        }
        .contextMenu {
            Button(action: onRevealInFinder) {
                Label("Показать в Finder", systemImage: "folder")
            }
            Button(role: .destructive, action: onTrash) {
                Label("Переместить в Корзину", systemImage: "trash")
            }
        }
    }
}

struct LocalLibraryView: View {
    @Environment(AppState.self) var state
    let onSendToSign: (String) -> Void

    @State private var searchQuery = ""
    @State private var sortOption: LibrarySortOption = .newest
    @State private var showCleanupConfirm = false

    private var duplicateCount: Int {
        state.oldDuplicateLocalIPAs().count
    }

    private var displayedIPAs: [LocalIPAFile] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered: [LocalIPAFile]
        if q.isEmpty {
            filtered = state.localIPAs
        } else {
            filtered = state.localIPAs.filter {
                $0.appName.lowercased().contains(q)
                    || $0.bundleId.lowercased().contains(q)
                    || $0.fileName.lowercased().contains(q)
            }
        }
        switch sortOption {
        case .newest:
            return filtered.sorted { $0.modifiedDate > $1.modifiedDate }
        case .largest:
            return filtered.sorted { $0.fileSizeBytes > $1.fileSizeBytes }
        case .name:
            return filtered.sorted { $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending }
        }
    }

    var body: some View {
        let files = displayedIPAs
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("Скачанные")
                            .font(.title2.bold())
                        Text("· \(state.localIPAs.count)")
                            .font(.title3.weight(.medium))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        if state.totalLocalIPAsSizeBytes > 0 {
                            Text("(\(state.formattedTotalLocalIPAsSize))")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }

                    Spacer()

                    GlassGroup(spacing: 8) {
                        HStack(spacing: 8) {
                            if duplicateCount > 0 {
                                Button {
                                    showCleanupConfirm = true
                                } label: {
                                    Label("Удалить дубликаты (\(duplicateCount))", systemImage: "sparkles")
                                }
                                .koffiGlassButton()
                                .controlSize(.small)
                                .help("Переместить старые копии одних и тех же приложений в Корзину")
                            }

                            Button {
                                NSWorkspace.shared.open(state.downloadsDir)
                            } label: {
                                Label("Папка", systemImage: "folder")
                            }
                            .koffiGlassButton()
                            .controlSize(.small)

                            Button {
                                Task { await state.scanLocalLibrary() }
                            } label: {
                                Label("Обновить", systemImage: "arrow.clockwise")
                            }
                            .koffiGlassButton()
                            .controlSize(.small)
                        }
                    }
                }

                if !state.localIPAs.isEmpty {
                    HStack(spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("Поиск по названию, файлу или Bundle ID…", text: $searchQuery)
                                .textFieldStyle(.plain)
                            if !searchQuery.isEmpty {
                                Button { searchQuery = "" } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .koffiGlassCapsule(interactive: true)

                        Picker("Сортировка", selection: $sortOption) {
                            ForEach(LibrarySortOption.allCases) { opt in
                                Text(opt.rawValue).tag(opt)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 240)
                    }
                }

                if state.isScanningLibrary && state.localIPAs.isEmpty {
                    ProgressView("Сканируем скачанные .ipa...")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 50)
                } else if state.localIPAs.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "tray")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                        Text("Пока нет скачанных файлов")
                            .font(.headline)
                        Text("Все .ipa из Магазина, с iPhone или после подписи появятся здесь.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 360)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 52)
                    .koffiGlassPanel(cornerRadius: KoffiRadius.large)
                } else if files.isEmpty {
                    ContentUnavailableView.search(text: searchQuery)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                        .koffiGlassPanel(cornerRadius: KoffiRadius.large)
                } else {
                    LazyVStack(spacing: 2) {
                        ForEach(files) { file in
                            LocalIPARowView(
                                appName: file.appName,
                                subtitle: "v\(file.version.isEmpty ? "—" : file.version) • \(file.formattedSize)\(file.minOS.isEmpty ? "" : " • iOS \(file.minOS)+")",
                                fileName: file.fileName,
                                icon: { LocalIPAIconView(file: file, size: 46) },
                                onSign: { onSendToSign(file.path) },
                                onInstall: {
                                    state.installIPA(path: file.path, displayName: file.appName)
                                },
                                onRevealInFinder: {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)])
                                },
                                onTrash: { state.moveLocalIPAToTrash(file) }
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 24)
        }
        .onAppear {
            Task { await state.scanLocalLibrary() }
        }
        .alert("Удалить старые дубликаты?", isPresented: $showCleanupConfirm) {
            Button("Отмена", role: .cancel) {}
            Button("Переместить в Корзину", role: .destructive) {
                state.trashOldDuplicateIPAs()
            }
        } message: {
            Text("Для каждого приложения с несколькими файлами .ipa останется только самая свежая версия, а \(duplicateCount) старых копий будут перемещены в Корзину.")
        }
    }
}
