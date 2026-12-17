import SwiftUI
import AppKit
import UniformTypeIdentifiers

public struct MainView: View {
    @Environment(AppState.self) var state
    @State private var showDevicePopover = false
    @State private var showAccountPopover = false
    @State private var showQueuePopover = false
    @State private var hoverDeviceRow = false
    @State private var hoverAccountRow = false
    @State private var isGlobalIPADropTargeted = false

    public init() {}

    private var selectedDevice: ConnectedDevice? {
        state.devices.first(where: { $0.udid == state.selectedDeviceUDID })
    }

    private var activeAccount: AppleAccountProfile? {
        state.accounts.first(where: { $0.id == state.activeAccountId })
    }

    @ViewBuilder
    private var statusToastContent: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                if state.isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(Color.accentColor)
                }

                if state.isBusy && (state.batchTotalCount > 1 || !state.queuedOperations.isEmpty) {
                    Button {
                        showQueuePopover.toggle()
                    } label: {
                        Text("\(min(state.batchCompletedCount + 1, max(1, state.batchTotalCount))) из \(max(1, state.batchTotalCount))")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .koffiGlassCapsule(tint: Color.accentColor.opacity(0.20))
                    }
                    .buttonStyle(.plain)
                    .help("Показать очередь задач")
                    .popover(isPresented: $showQueuePopover, arrowEdge: .top) {
                        OperationQueuePopover()
                            .environment(state)
                    }
                }

                Text(state.statusText)
                    .font(.caption.weight(.medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(state.statusText)
                Spacer(minLength: 8)
                if !state.progressDetail.isEmpty {
                    Text(state.progressDetail)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if let p = state.progressValue {
                    Text("\(Int(p * 100))%")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if state.isBusy {
                    if state.canCancelCurrentOperation {
                        Button {
                            state.cancelCurrentOperation()
                        } label: {
                            Text("Отмена")
                                .font(.caption2.weight(.semibold))
                        }
                        .koffiGlassButton()
                        .controlSize(.mini)
                        .help("Прервать текущую операцию")
                    }
                } else {
                    Button {
                        withAnimation(.easeOut(duration: 0.25)) {
                            state.statusText = "Готов к работе"
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .help("Скрыть уведомление")
                }
            }
            if let p = state.progressValue {
                ProgressView(value: p)
                    .progressViewStyle(.linear)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, state.progressValue == nil ? 10 : 12)
        .frame(maxWidth: 640)
    }

    public var body: some View {
        @Bindable var state = state
        NavigationSplitView {
            List(SidebarTab.allCases, selection: $state.selectedTab) { tab in
                HStack(spacing: 6) {
                    Label(tab.rawValue, systemImage: tab.icon)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if tab == .library && !state.localIPAs.isEmpty {
                        Text("\(state.localIPAs.count)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else if tab == .installFile && state.expiringSignedCount > 0 {
                        Text("\(state.expiringSignedCount)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(KoffiPalette.warningText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .koffiGlassCapsule(tint: Color.orange.opacity(0.22))
                            .help("Подписей с истекающим сроком (≤ 2 дн.): \(state.expiringSignedCount)")
                    } else if tab == .myDevice && !state.transferQueue.isEmpty {
                        Text("\(state.transferQueue.count)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .font(.body)
                .padding(.vertical, 3)
                .tag(tab)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 215, ideal: 235, max: 260)
            .safeAreaInset(edge: .bottom) {
                GlassGroup(spacing: 8) {
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            showDevicePopover.toggle()
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: selectedDevice == nil ? "iphone.slash" : "iphone.gen3")
                                    .font(.title3)
                                    .foregroundStyle(selectedDevice == nil ? Color.secondary : KoffiPalette.successText)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(selectedDevice?.name ?? "Нет iPhone")
                                        .font(.caption.bold())
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if let storage = state.deviceStorage {
                                        Text("Свободно \(storage.formattedAvailable)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    } else {
                                        Text(selectedDevice == nil ? "Подключите кабель" : "Готов к установке")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: KoffiRadius.sidebarRowHover, style: .continuous)
                                    .fill(hoverDeviceRow ? Color.primary.opacity(0.08) : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { hoverDeviceRow = $0 }
                        .popover(isPresented: $showDevicePopover, arrowEdge: .trailing) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Устройства")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.bottom, 2)

                                if state.devices.isEmpty {
                                    Text("Подключите iPhone по кабелю")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                } else {
                                    ForEach(state.devices) { dev in
                                        PopoverRowButton {
                                            state.selectDevice(udid: dev.udid)
                                            showDevicePopover = false
                                        } label: {
                                            HStack(spacing: 8) {
                                                Image(systemName: dev.udid == state.selectedDeviceUDID ? "checkmark.circle.fill" : "iphone.gen3")
                                                    .foregroundStyle(dev.udid == state.selectedDeviceUDID ? KoffiPalette.successText : Color.secondary)
                                                VStack(alignment: .leading, spacing: 1) {
                                                    Text(dev.name).font(.subheadline.weight(.medium)).lineLimit(1)
                                                    Text("iOS \(dev.iosVersion) • \(dev.connectionType)")
                                                        .font(.caption2).foregroundStyle(.secondary)
                                                }
                                                Spacer()
                                            }
                                        }
                                    }
                                }

                                Divider().padding(.vertical, 2)

                                PopoverRowButton {
                                    showDevicePopover = false
                                    Task {
                                        await state.refreshDevices()
                                        await state.loadDeviceDetails()
                                    }
                                } label: {
                                    Label("Обновить устройства", systemImage: "arrow.clockwise")
                                        .font(.caption.weight(.medium))
                                }
                            }
                            .padding(10)
                            .frame(width: 250)
                        }

                        Divider().opacity(0.45)

                        Button {
                            showAccountPopover.toggle()
                        } label: {
                            HStack(spacing: 7) {
                                if let acc = activeAccount {
                                    Image(systemName: acc.hasStoredToken ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(acc.hasStoredToken ? KoffiPalette.successText : KoffiPalette.warningText)
                                    Text(acc.label)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(acc.region)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                } else {
                                    Image(systemName: "person.crop.circle.badge.plus")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text("Выбрать аккаунт")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    Spacer(minLength: 4)
                                }
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: KoffiRadius.sidebarRowHover, style: .continuous)
                                    .fill(hoverAccountRow ? Color.primary.opacity(0.08) : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(state.isBusy)
                        .onHover { hoverAccountRow = $0 }
                        .popover(isPresented: $showAccountPopover, arrowEdge: .trailing) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Аккаунты Apple")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.bottom, 2)

                                if state.accounts.isEmpty {
                                    Text("Нет добавленных аккаунтов")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                } else {
                                    ForEach(state.accounts) { acc in
                                        PopoverRowButton {
                                            showAccountPopover = false
                                            if acc.hasStoredToken {
                                                Task { await state.switchAccount(acc) }
                                            } else {
                                                state.openLogin(prefill: acc)
                                            }
                                        } label: {
                                            HStack(spacing: 8) {
                                                Image(systemName: acc.id == state.activeAccountId ? "checkmark.circle.fill" : (acc.hasStoredToken ? "person.crop.circle" : "lock.fill"))
                                                    .foregroundStyle(acc.id == state.activeAccountId ? KoffiPalette.successText : (acc.hasStoredToken ? Color.secondary : KoffiPalette.warningText))
                                                VStack(alignment: .leading, spacing: 1) {
                                                    Text(acc.label).font(.subheadline.weight(.medium)).lineLimit(1)
                                                    Text(acc.hasStoredToken ? acc.email : "Нужен повторный вход")
                                                        .font(.caption2)
                                                        .foregroundStyle(acc.hasStoredToken ? Color.secondary : KoffiPalette.warningText)
                                                        .lineLimit(1)
                                                }
                                                Spacer()
                                                Text(acc.region)
                                                    .font(.caption2.weight(.semibold))
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 2)
                                                    .koffiGlassCapsule()
                                            }
                                        }
                                    }
                                }

                                Divider().padding(.vertical, 2)

                                PopoverRowButton {
                                    showAccountPopover = false
                                    state.openLogin(prefill: nil)
                                } label: {
                                    Label("Добавить аккаунт…", systemImage: "plus")
                                        .font(.caption.weight(.medium))
                                }
                            }
                            .padding(10)
                            .frame(width: 270)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .koffiGlassPanel(cornerRadius: KoffiRadius.card, interactive: true)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }
            }
        } detail: {
            ZStack {
                Group {
                    switch state.selectedTab {
                    case .store:
                        StoreView(onRequestLogin: { state.openLogin(prefill: nil) })
                    case .library:
                        LocalLibraryView(onSendToSign: { path in
                            state.openIncomingIPA(path: path)
                        })
                    case .installFile:
                        InstallFileView(incomingPath: $state.pendingInstallFilePath)
                    case .myDevice:
                        MyDeviceView()
                    case .accounts:
                        AccountsView(
                            onAddAccount: { state.openLogin(prefill: nil) },
                            onReloginAccount: { acc in state.openLogin(prefill: acc) }
                        )
                    case .settings:
                        SettingsView()
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaPadding(.bottom, 56)

                if isGlobalIPADropTargeted && state.selectedTab != .installFile {
                    VStack(spacing: 10) {
                        Image(systemName: "arrow.down.doc.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(Color.accentColor)
                        Text("Отпустите .ipa для установки или подписи")
                            .font(.headline)
                    }
                    .padding(28)
                    .koffiGlassPanel(cornerRadius: KoffiRadius.large, tint: Color.accentColor.opacity(0.18))
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .background(SplitViewAnimationFix())
            .overlay(alignment: .bottom) {
                Group {
                    if state.isBusy || state.statusText != "Готов к работе" {
                        GlassGroup(spacing: 8) {
                            Group {
                                if state.progressValue == nil {
                                    statusToastContent
                                        .koffiGlassCapsule()
                                } else {
                                    statusToastContent
                                        .koffiGlassPanel(cornerRadius: KoffiRadius.large)
                                }
                            }
                            .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
                            .padding(.horizontal, 22)
                            .padding(.bottom, 16)
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.easeInOut(duration: 0.25), value: state.isBusy || state.statusText != "Готов к работе")
            }
            .navigationTitle("")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        state.showManualAddSheet = true
                    } label: {
                        Label("По ID", systemImage: "plus")
                    }
                    .help("Добавить приложение по App ID или ссылке")

                    Button {
                        state.openIPAFromMenu()
                    } label: {
                        Label("Открыть .ipa", systemImage: "arrow.down.doc")
                    }
                    .help("Выбрать .ipa файл для установки или подписи (⌘O)")

                    Button {
                        state.openLogin(prefill: nil)
                    } label: {
                        Label("Добавить аккаунт", systemImage: "person.badge.plus")
                    }
                    .help("Добавить Apple Account (⇧⌘A)")

                    Button {
                        Task { await state.syncAllCatalogs() }
                    } label: {
                        Label("Обновить базу", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .help("Обновить каталог приложений (⌘R)")
                    .disabled(state.isSyncingCatalog)
                }
            }
        }
        .searchable(text: $state.storeSearchQuery, placement: .sidebar, prompt: "Поиск приложений, App ID…")
        .onSubmit(of: .search) {
            let q = state.storeSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return }
            state.selectedTab = .store
            Task { await state.searchAppStore(query: q) }
        }
        .onChange(of: state.storeSearchQuery) { _, newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && state.selectedTab != .store {
                state.selectedTab = .store
            }
            if trimmed.isEmpty {
                state.searchResults = []
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isGlobalIPADropTargeted) { providers in
            guard let provider = providers.first else { return false }
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let url = extractDroppedFileURL(from: item) else { return }
                Task { @MainActor in
                    if url.pathExtension.lowercased() == "ipa" {
                        state.openIncomingIPA(url: url)
                    } else {
                        state.statusText = "Поддерживается перетаскивание только файлов .ipa"
                    }
                }
            }
            return true
        }
        .sheet(isPresented: $state.showLoginSheet) {
            AppleLoginSheet(prefill: state.prefillAccountForLogin)
                .environment(state)
        }
        .sheet(isPresented: $state.showManualAddSheet) {
            ManualAddAppSheet()
                .environment(state)
        }
        .sheet(isPresented: $state.showSafetyGuideSheet) {
            SafetyGuideSheet()
        }
        .frame(minWidth: 980, minHeight: 640)
    }
}
