import SwiftUI

struct AppDetailSheet: View {
    @Environment(AppState.self) var state
    @Environment(\.dismiss) var dismiss

    let app: CatalogApp
    let onRequestLogin: () -> Void

    @State private var selectedEditionId: String = ""
    @State private var selectedAccountId: UUID?
    @State private var versions: [AppVersionItem] = []
    @State private var selectedVersionId: String = ""
    @State private var isLoadingVersions = false
    @State private var isLoadingVersionMeta = false
    @State private var inspectTask: Task<Void, Never>?

    private var currentEdition: AppEdition? {
        app.editions.first(where: { $0.id == selectedEditionId }) ?? app.editions.first
    }

    private var targetAccount: AppleAccountProfile? {
        state.accounts.first(where: { $0.id == selectedAccountId })
            ?? state.accounts.first(where: { $0.id == state.activeAccountId })
    }

    private var currentOwnership: OwnershipCheckState {
        guard let ed = currentEdition else { return .unknown }
        return state.ownershipState(accountId: targetAccount?.id, edition: ed)
    }

    private func editionSubtitle(_ ed: AppEdition) -> String {
        var parts = ["ID: \(ed.appId.isEmpty ? ed.bundleId : ed.appId)"]
        if !ed.version.isEmpty { parts.append("v\(ed.version)") }
        if !ed.formattedSize.isEmpty { parts.append(ed.formattedSize) }
        if !ed.minOS.isEmpty { parts.append("iOS \(ed.minOS)+") }
        if !ed.addedDate.isEmpty { parts.append(ed.addedDate) }
        return parts.joined(separator: " • ")
    }

    private func inspectSingleEdition(editionId: String? = nil, accountId: UUID? = nil) {
        inspectTask?.cancel()
        let effEdId = editionId ?? selectedEditionId
        let ed = app.editions.first(where: { $0.id == effEdId }) ?? app.editions.first
        let effAccId = accountId ?? selectedAccountId ?? state.activeAccountId
        let acc = state.accounts.first(where: { $0.id == effAccId })
        guard let ed, let acc, acc.hasStoredToken else { return }
        let targetEdId = ed.id
        let targetAccId = acc.id
        isLoadingVersions = true
        isLoadingVersionMeta = false
        versions = []
        selectedVersionId = ""
        inspectTask = Task {
            let res = await state.checkEditionInAccountLibrary(app: app, edition: ed, account: acc)
            guard !Task.isCancelled,
                  selectedEditionId == targetEdId,
                  (selectedAccountId ?? state.activeAccountId) == targetAccId else { return }
            versions = res.versions
            isLoadingVersions = false

            // Фоново подтягиваем понятные номера версий (v15.4.0) через ipatool version meta
            guard !res.versions.isEmpty else { return }
            isLoadingVersionMeta = true
            let meta = await state.resolveVersionMetadata(
                edition: ed,
                versionIds: res.versions.map(\.versionId),
                account: acc
            )
            guard !Task.isCancelled,
                  selectedEditionId == targetEdId,
                  (selectedAccountId ?? state.activeAccountId) == targetAccId else { return }
            versions = versions.map { item in
                if let info = meta[item.versionId] {
                    return AppVersionItem(
                        versionId: item.versionId,
                        displayVersion: info.displayVersion,
                        releaseDate: info.releaseDate
                    )
                }
                return item
            }
            isLoadingVersionMeta = false
        }
    }

    var body: some View {
        @Bindable var state = state
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                AppIconView(app: app, size: 60)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).font(.title2.bold())
                    Text("\(app.category) • Сборок в базе: \(app.editions.count)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                }
                .koffiGlassIconButton()
                .controlSize(.small)
            }

            if !state.accounts.isEmpty {
                HStack {
                    Text("Аккаунт:").font(.subheadline)
                    Spacer()
                    Picker("Аккаунт", selection: $selectedAccountId) {
                        ForEach(state.accounts) { acc in
                            Text("\(acc.label) [\(acc.region)]").tag(Optional(acc.id))
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 240)
                    .onChange(of: selectedAccountId) { _, newVal in
                        inspectTask?.cancel()
                        inspectTask = nil
                        isLoadingVersions = false
                        isLoadingVersionMeta = false
                        if let idx = state.catalog.firstIndex(where: { $0.id == app.id }) {
                            state.catalog[idx].preferredAccountId = newVal
                            state.saveCatalog()
                        }
                        versions = []
                        selectedVersionId = ""
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("1. Выберите клон (сборку)").font(.headline)

                ScrollView {
                    GlassGroup(spacing: 8) {
                        VStack(spacing: 8) {
                            ForEach(Array(app.editions.enumerated()), id: \.element.id) { idx, ed in
                                let selected = (ed.id == (currentEdition?.id ?? ""))
                                let ownState = state.ownershipState(accountId: targetAccount?.id, edition: ed)

                                Button {
                                    inspectTask?.cancel()
                                    inspectTask = nil
                                    isLoadingVersions = false
                                    isLoadingVersionMeta = false
                                    selectedEditionId = ed.id
                                    versions = []
                                    selectedVersionId = ""
                                    if ownState == .unknown || ownState == .owned {
                                        inspectSingleEdition(editionId: ed.id)
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(ed.title).font(.subheadline.weight(.semibold))
                                                if ed.isAvailableInStore {
                                                    Text("В App Store")
                                                        .font(.caption2.weight(.semibold))
                                                        .padding(.horizontal, 7).padding(.vertical, 2)
                                                        .koffiGlassCapsule(tint: Color.green.opacity(0.20))
                                                        .foregroundStyle(KoffiPalette.successText)
                                                } else if idx == 0 {
                                                    Text("Новейшая")
                                                        .font(.caption2.weight(.semibold))
                                                        .padding(.horizontal, 7).padding(.vertical, 2)
                                                        .koffiGlassCapsule(tint: Color.accentColor.opacity(0.20))
                                                        .foregroundStyle(Color.accentColor)
                                                }
                                            }
                                            Text(editionSubtitle(ed))
                                                .font(.caption2).foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }

                                        Spacer()

                                        switch ownState {
                                        case .checking:
                                            ProgressView().controlSize(.small)
                                        case .owned:
                                            HStack(spacing: 4) {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .foregroundStyle(KoffiPalette.successText)
                                                Text("В библиотеке")
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(KoffiPalette.successText)
                                            }
                                        case .notOwned:
                                            HStack(spacing: 4) {
                                                Image(systemName: "xmark.circle.fill")
                                                    .foregroundStyle(KoffiPalette.dangerText)
                                                Text("Не найдено")
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(KoffiPalette.dangerText)
                                            }
                                        case .unknown:
                                            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                                                .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.5))
                                        }
                                    }
                                    .padding(12)
                                    .koffiGlassPanel(
                                        cornerRadius: KoffiRadius.inner,
                                        tint: selected ? Color.accentColor.opacity(0.16) : nil,
                                        interactive: true
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: KoffiRadius.inner, style: .continuous)
                                            .strokeBorder(selected ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1.2)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(4)
                    }
                }
                .frame(maxHeight: 224)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("2. Версия приложения").font(.headline)
                    if isLoadingVersionMeta {
                        ProgressView().controlSize(.mini)
                        Text("Уточняем номера версий…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if isLoadingVersions {
                        ProgressView().controlSize(.small)
                    } else if targetAccount != nil {
                        Button(versions.isEmpty ? "Проверить / загрузить версии" : "Обновить версии") {
                            inspectSingleEdition()
                        }
                        .koffiGlassButton()
                        .controlSize(.small)
                    }
                }

                if targetAccount == nil {
                    HStack(spacing: 8) {
                        Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(KoffiPalette.warningText)
                        Text("Войдите в Apple Account, чтобы проверять наличие в библиотеке.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    switch currentOwnership {
                    case .owned:
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(KoffiPalette.successText)
                            Text("Найдено в библиотеке «\(targetAccount?.label ?? "")»\(versions.isEmpty ? "" : " • версий: \(versions.count)")")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(KoffiPalette.successText)
                        }
                        if !versions.isEmpty {
                            HStack {
                                Text("Версия:").font(.caption).foregroundStyle(.secondary)
                                Picker("Выберите версию", selection: $selectedVersionId) {
                                    Text("Последняя доступная").tag("")
                                    ForEach(versions) { v in
                                        Text(v.pickerLabel).tag(v.versionId)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                            }
                        }
                    case .notOwned:
                        HStack(spacing: 8) {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(KoffiPalette.dangerText)
                            Text("В библиотеке «\(targetAccount?.label ?? "")» не найдено — выберите другой клон или переключите аккаунт.")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(KoffiPalette.dangerText)
                        }
                    case .checking:
                        Text("Проверяем наличие в библиотеке «\(targetAccount?.label ?? "")»...")
                            .font(.caption).foregroundStyle(.secondary)
                    case .unknown:
                        Text("Нажмите «Проверить / загрузить версии» или синхронизируйте покупки в разделе «Аккаунты → Библиотека».")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Divider()

            HStack {
                Toggle("Установить на iPhone", isOn: $state.installAfterDownload)
                Spacer()
                Button(state.devices.isEmpty ? "Скачать выбранное" : "Установить выбранное") {
                    guard let ed = currentEdition else { return }
                    guard let acc = targetAccount else { onRequestLogin(); return }
                    dismiss()
                    state.downloadFromAppStore(
                        displayName: "\(app.name) (\(ed.title))",
                        cacheIconKey: app.id,
                        appId: ed.appId,
                        bundleId: ed.bundleId,
                        externalVersionId: selectedVersionId,
                        account: acc,
                        installAfter: state.installAfterDownload
                    )
                }
                .koffiGlassButton(prominent: true)
                .disabled(currentEdition == nil)
            }
        }
        .padding(22)
        .frame(width: 560)
        .onAppear {
            let initialAcc = app.preferredAccountId ?? state.activeAccountId
            selectedAccountId = initialAcc
            if let ownedEd = app.editions.first(where: { state.ownershipState(accountId: initialAcc, edition: $0) == .owned }) {
                selectedEditionId = ownedEd.id
                inspectSingleEdition(editionId: ownedEd.id, accountId: initialAcc)
            } else {
                selectedEditionId = app.editions.first?.id ?? ""
            }
        }
        .onDisappear {
            inspectTask?.cancel()
        }
    }
}
