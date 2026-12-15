import SwiftUI
import AppKit

private struct CategoryTabButton: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        if isSelected {
            Button(title, action: action)
                .fixedSize(horizontal: true, vertical: false)
                .koffiGlassButton(prominent: true)
                .controlSize(.small)
        } else {
            Button(action: action) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(isHovering ? .primary : .secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(isHovering ? Color.primary.opacity(0.07) : Color.clear)
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.14), value: isHovering)
        }
    }
}

private struct StoreCatalogRowView: View {
    let app: CatalogApp
    let isOwned: Bool
    let actionLabel: String
    let onOpenDetail: () -> Void
    let onAction: () -> Void
    let onRemove: () -> Void

    var body: some View {
        GlassListRow { isHovering in
            HStack(spacing: 12) {
                HStack(spacing: 12) {
                    AppIconView(app: app, size: 46)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(app.name)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if isOwned {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(KoffiPalette.successText)
                                    .help("Есть в покупках активного аккаунта")
                            }
                            if app.hasAvailableEdition {
                                Text("App Store")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .koffiGlassCapsule(tint: Color.green.opacity(0.20))
                                    .foregroundStyle(KoffiPalette.successText)
                            }
                        }

                        HStack(spacing: 5) {
                            Text(app.category)
                                .lineLimit(1)
                            if app.editions.count > 1 {
                                Text("• \(app.editions.count) сб.")
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            if let ed = app.latestEdition, !ed.formattedSize.isEmpty {
                                Text("• \(ed.formattedSize)")
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpenDetail)

                HStack(spacing: 6) {
                    if app.editions.count > 1 {
                        Button(action: onOpenDetail) {
                            Image(systemName: "clock.arrow.circlepath")
                                .foregroundStyle(.primary)
                        }
                        .help("Выбрать клон и версию")
                        .koffiGlassIconButton()
                        .controlSize(.small)
                        .opacity(isHovering ? 1.0 : 0.40)
                        .animation(.easeOut(duration: 0.14), value: isHovering)
                    }

                    Button(action: onAction) {
                        Text(actionLabel)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .koffiGlassButton()
                    .controlSize(.small)
                }
            }
        }
        .contextMenu {
            Button(action: onOpenDetail) {
                Label("Выбрать клон и версию…", systemImage: "list.bullet")
            }
            Button(role: .destructive, action: onRemove) {
                Label("Убрать из каталога", systemImage: "trash")
            }
        }
    }
}

private struct StoreSearchRowView: View {
    let item: AppStoreSearchResult
    let actionLabel: String
    let onAction: () -> Void

    var body: some View {
        GlassListRow { _ in
            HStack(spacing: 12) {
                AsyncImage(url: item.artworkURL) { img in
                    img.resizable().scaledToFill()
                } placeholder: {
                    RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.08))
                }
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(item.developer) • v\(item.version)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button(action: onAction) {
                    Text(actionLabel)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                }
                .fixedSize(horizontal: true, vertical: false)
                .koffiGlassButton()
                .controlSize(.small)
            }
        }
    }
}

struct StoreView: View {
    @Environment(AppState.self) var state
    let onRequestLogin: () -> Void

    @State private var selectedAppForDetail: CatalogApp?

    private var activeAccount: AppleAccountProfile? {
        state.accounts.first(where: { $0.id == state.activeAccountId })
    }

    private var trimmedQuery: String {
        state.storeSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        @Bindable var state = state
        let displayedCatalog = state.filteredAndSortedCatalog(accountId: state.activeAccountId)
        let actionTitle = state.devices.isEmpty ? "Скачать" : "Установить"

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Уровень 1: заголовок, поиск App Store и сортировка
                HStack(alignment: .center, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("Магазин")
                            .font(.title2.bold())
                        Text("· \(displayedCatalog.count)")
                            .font(.title3.weight(.medium))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .fixedSize(horizontal: true, vertical: false)

                    Spacer(minLength: 8)

                    if state.isSearchingStore {
                        ProgressView().controlSize(.small)
                    } else if !trimmedQuery.isEmpty {
                        Button {
                            Task { await state.searchAppStore(query: trimmedQuery) }
                        } label: {
                            Label("Искать в App Store", systemImage: "magnifyingglass")
                        }
                        .koffiGlassButton(prominent: true)
                        .controlSize(.small)
                    }

                    Menu {
                        ForEach(StoreSortOption.allCases) { sort in
                            Button {
                                state.storeSort = sort
                            } label: {
                                if state.storeSort == sort {
                                    Label(sort.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(sort.rawValue)
                                }
                            }
                        }
                    } label: {
                        Label(state.storeSort.shortTitle, systemImage: "arrow.up.arrow.down")
                            .font(.caption.weight(.medium))
                    }
                    .koffiGlassMenu()
                    .controlSize(.small)
                    .help("Порядок сортировки каталога")
                }

                // Уровень 2: лента категорий и быстрый фильтр (никогда не сталкиваются и не обрезаются)
                HStack(alignment: .center, spacing: 12) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(state.categories, id: \.self) { cat in
                                CategoryTabButton(title: cat, isSelected: state.selectedStoreCategory == cat) {
                                    state.selectedStoreCategory = cat
                                }
                            }
                        }
                        .padding(.vertical, 2)
                        .padding(.trailing, 32)
                    }
                    .mask(
                        HStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 32)
                        }
                    )

                    GlassSegmentedControl(
                        options: StoreFilterOption.allCases,
                        selection: $state.storeFilter,
                        title: \.rawValue
                    )
                }

                if !state.missingRequiredTools.isEmpty {
                    HStack(spacing: 14) {
                        Image(systemName: "wrench.and.screwdriver.fill")
                            .font(.title2)
                            .foregroundStyle(KoffiPalette.warningText)
                            .frame(width: 40, height: 40)
                            .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Не установлены движки: \(state.missingRequiredTools.joined(separator: ", "))")
                                .font(.subheadline.weight(.semibold))
                            Text("Скопируйте команду, выполните её в Терминале и нажмите «Проверить».")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        GlassGroup(spacing: 8) {
                            HStack(spacing: 8) {
                                Button("Копировать команду") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(state.toolsInstallCommand, forType: .string)
                                    state.statusText = "Команда установки скопирована в буфер"
                                }
                                .koffiGlassButton(prominent: true)
                                .controlSize(.small)
                                Button("Проверить") { state.detectTools() }
                                    .koffiGlassButton()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .padding(14)
                    .koffiGlassPanel(cornerRadius: KoffiRadius.large, tint: Color.orange.opacity(0.12))
                }

                if state.accounts.isEmpty {
                    HStack(spacing: 14) {
                        Image(systemName: "apple.logo")
                            .font(.title2)
                            .frame(width: 42, height: 42)
                            .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Войдите в Apple Account").font(.subheadline.weight(.semibold))
                            Text("Нужен аккаунт, на котором раньше скачивались удалённые приложения.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Войти") { onRequestLogin() }
                            .koffiGlassButton(prominent: true)
                    }
                    .padding(16)
                    .koffiGlassPanel(cornerRadius: KoffiRadius.large)
                }

                if !state.searchResults.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Найдено в App Store")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 14)], spacing: 2) {
                            ForEach(state.searchResults) { item in
                                StoreSearchRowView(
                                    item: item,
                                    actionLabel: actionTitle
                                ) {
                                    guard let acc = activeAccount else { onRequestLogin(); return }
                                    state.downloadFromAppStore(
                                        displayName: item.name,
                                        appId: item.id,
                                        bundleId: item.bundleId,
                                        account: acc,
                                        installAfter: state.installAfterDownload
                                    )
                                }
                            }
                        }
                        .transaction { $0.animation = nil }
                    }
                    .padding(.bottom, 6)
                }

                if displayedCatalog.isEmpty {
                    ContentUnavailableView {
                        Label("Ничего не найдено", systemImage: state.storeFilter == .ownedInLibrary ? "books.vertical" : "magnifyingglass")
                    } description: {
                        if state.storeFilter == .ownedInLibrary {
                            Text("В покупках активного аккаунта нет совпадений. Синхронизируйте библиотеку в разделе «Аккаунты» или переключите фильтр на «Все».")
                        } else {
                            Text("Попробуйте изменить фильтр или нажмите «Искать в App Store» выше.")
                        }
                    } actions: {
                        if state.selectedStoreCategory != "Все" || !trimmedQuery.isEmpty || state.storeFilter != .all {
                            Button("Сбросить фильтры") {
                                state.selectedStoreCategory = "Все"
                                state.storeFilter = .all
                                state.storeSort = .defaultOrder
                                state.storeSearchQuery = ""
                                state.searchResults = []
                            }
                            .koffiGlassButton()
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                    .koffiGlassPanel(cornerRadius: KoffiRadius.large)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 14)], spacing: 2) {
                        ForEach(displayedCatalog) { app in
                            let effectiveAccId = app.preferredAccountId ?? state.activeAccountId
                            StoreCatalogRowView(
                                app: app,
                                isOwned: state.isAppOwnedInLibrary(app, accountId: effectiveAccId),
                                actionLabel: actionTitle,
                                onOpenDetail: { selectedAppForDetail = app },
                                onAction: {
                                    let targetAcc = state.accounts.first(where: { $0.id == app.preferredAccountId }) ?? activeAccount
                                    guard let acc = targetAcc else { onRequestLogin(); return }
                                    state.smartDownloadApp(
                                        app: app,
                                        account: acc,
                                        installAfter: state.installAfterDownload
                                    )
                                },
                                onRemove: {
                                    state.catalog.removeAll { $0.id == app.id }
                                    state.saveCatalog()
                                }
                            )
                        }
                    }
                    .transaction { $0.animation = nil }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 24)
        }
        .sheet(item: $selectedAppForDetail) { app in
            AppDetailSheet(app: app, onRequestLogin: onRequestLogin)
                .environment(state)
        }
    }
}
