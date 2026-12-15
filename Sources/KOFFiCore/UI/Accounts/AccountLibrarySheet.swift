import SwiftUI

private struct AccountLibraryRowView: View {
    let item: AccountLibraryItem
    let actionLabel: String
    let onVersions: () -> Void
    let onDownload: () -> Void

    var body: some View {
        GlassListRow(horizontalPadding: 10, verticalPadding: 8, leadingDividerInset: 62, trailingDividerInset: 10) { isHovering in
            HStack(spacing: 12) {
                IdentifierIconView(
                    cacheKey: item.catalogAppId ?? "lib_\(item.id)",
                    appId: item.appId,
                    bundleId: item.bundleId,
                    name: item.name,
                    iconUrl: item.iconUrl,
                    size: 40
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(KoffiPalette.successText)
                    }
                    Text("ID: \(item.appId.isEmpty ? item.bundleId : item.appId)\(item.purchaseDate.isEmpty ? "" : " • \(item.purchaseDate.prefix(10))")")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    if isHovering {
                        Button(action: onVersions) {
                            Image(systemName: "clock.arrow.circlepath")
                                .foregroundStyle(.primary)
                        }
                        .help("Выбрать старую версию")
                        .koffiGlassIconButton()
                        .controlSize(.small)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }

                    Button(action: onDownload) {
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
}

struct AccountLibrarySheet: View {
    @Environment(AppState.self) var state
    @Environment(\.dismiss) var dismiss

    let account: AppleAccountProfile

    @State private var searchText = ""
    @State private var quickCheckInput = ""
    @State private var quickCheckResult: Bool? = nil
    @State private var isQuickChecking = false
    @State private var selectedItemForVersions: AccountLibraryItem?
    @State private var showAppleWebSync = false

    private var items: [AccountLibraryItem] {
        let all = state.libraryItems(for: account)
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return all }
        return all.filter {
            $0.name.lowercased().contains(q)
                || $0.editionTitle.lowercased().contains(q)
                || $0.appId.contains(q)
                || $0.bundleId.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Библиотека «\(account.label)»").font(.title2.bold())
                    Text("\(account.email) [\(account.region)] • Приложений: \(state.libraryCount(for: account))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                }
                .koffiGlassIconButton()
                .controlSize(.small)
            }

            HStack(spacing: 8) {
                Button {
                    showAppleWebSync = true
                } label: {
                    Label("Загрузить покупки из Apple ID", systemImage: "safari.fill")
                }
                .koffiGlassButton(prominent: true)
                Spacer()
            }

            HStack(spacing: 8) {
                TextField("Проверить и добавить любой App ID, ссылку или Bundle ID…", text: $quickCheckInput)
                    .koffiInputField()
                if isQuickChecking {
                    ProgressView().controlSize(.small)
                } else if let res = quickCheckResult {
                    Image(systemName: res ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(res ? KoffiPalette.successText : KoffiPalette.dangerText)
                }
                Button("Проверить") {
                    guard !quickCheckInput.isEmpty else { return }
                    isQuickChecking = true
                    quickCheckResult = nil
                    Task {
                        quickCheckResult = await state.checkManualIdentifierInLibrary(
                            name: "",
                            rawId: quickCheckInput,
                            account: account
                        )
                        isQuickChecking = false
                    }
                }
                .koffiGlassButton()
                .disabled(quickCheckInput.isEmpty || isQuickChecking)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Поиск по всей библиотеке аккаунта…", text: $searchText)
                    .textFieldStyle(.plain)
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .koffiGlassCapsule(interactive: true)

            if items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "books.vertical").font(.system(size: 36)).foregroundStyle(.secondary)
                    Text("Библиотека пока пуста").font(.headline)
                    Text("Нажмите «Загрузить покупки из Apple ID» — откроется официальная страница Apple прямо внутри KOFFi, и все ваши приложения автоматически попадут сюда.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .koffiGlassPanel(cornerRadius: KoffiRadius.large)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(items) { item in
                            AccountLibraryRowView(
                                item: item,
                                actionLabel: state.devices.isEmpty ? "Скачать" : "Установить",
                                onVersions: { selectedItemForVersions = item },
                                onDownload: {
                                    dismiss()
                                    state.downloadFromAppStore(
                                        displayName: item.name,
                                        cacheIconKey: item.catalogAppId ?? "lib_\(item.id)",
                                        appId: item.appId,
                                        bundleId: item.bundleId,
                                        account: account,
                                        installAfter: state.installAfterDownload
                                    )
                                }
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(22)
        .frame(width: 640, height: 580)
        .sheet(isPresented: $showAppleWebSync) {
            AppleLibraryWebSheet(account: account)
                .environment(state)
        }
        .sheet(item: $selectedItemForVersions) { item in
            let syntheticApp = CatalogApp(
                id: item.catalogAppId ?? "lib_\(item.id)",
                name: item.name,
                category: item.category,
                iconUrl: item.iconUrl,
                editions: [AppEdition(id: "ed_\(item.id)", title: item.editionTitle, appId: item.appId, bundleId: item.bundleId)],
                preferredAccountId: account.id
            )
            AppDetailSheet(app: syntheticApp, onRequestLogin: {})
                .environment(state)
        }
    }
}
