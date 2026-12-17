import SwiftUI
import AppKit

private struct DeviceAppRowView: View {
    let app: DeviceInstalledApp
    let hasLocal: Bool
    let updateInfo: DeviceAppUpdateInfo?
    let otherDevices: [ConnectedDevice]
    let onExport: (_ targetUDID: String?, _ exactVersion: Bool) -> Void
    let onCopyBundleId: () -> Void
    let onUninstall: () -> Void

    var body: some View {
        GlassListRow(verticalPadding: 9, leadingDividerInset: 68) { _ in
            HStack(spacing: 12) {
                IdentifierIconView(
                    cacheKey: "dev_\(app.bundleId)",
                    appId: app.appId,
                    bundleId: app.bundleId,
                    name: app.name,
                    size: 44
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(app.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if hasLocal {
                            Text("На Mac")
                                .font(.system(size: 9, weight: .semibold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .koffiRowBadge(tint: .green)
                                .foregroundStyle(KoffiPalette.successText)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if let upd = updateInfo {
                            Text("↑ v\(upd.latestVersion)")
                                .font(.system(size: 9, weight: .semibold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .koffiRowBadge(tint: .accentColor)
                                .foregroundStyle(Color.accentColor)
                                .fixedSize(horizontal: true, vertical: false)
                                .help("В каталоге доступна более новая версия v\(upd.latestVersion)")
                        }
                    }

                    Text("\(app.bundleId)\(app.version.isEmpty ? "" : " • v\(app.version)")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if !app.appleAccountEmail.isEmpty {
                        HStack(spacing: 3) {
                            Image(systemName: "person.crop.circle")
                                .font(.system(size: 9))
                            Text(app.appleAccountEmail)
                                .lineLimit(1)
                        }
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    if !app.externalVersionId.isEmpty {
                        Menu {
                            Button("Последняя доступная") { onExport(nil, false) }
                            Button("Установленная (\(app.version.isEmpty ? app.externalVersionId : "v\(app.version)"))") {
                                onExport(nil, true)
                            }
                        } label: {
                            Text("Выгрузить")
                                .font(.caption.weight(.semibold))
                        } primaryAction: {
                            onExport(nil, false)
                        }
                        .menuStyle(.button)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .fixedSize(horizontal: true, vertical: false)
                    } else {
                        Button {
                            onExport(nil, false)
                        } label: {
                            Text("Выгрузить")
                                .font(.caption.weight(.semibold))
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .koffiRowButton()
                    }

                    if otherDevices.count == 1, let target = otherDevices.first {
                        Button {
                            onExport(target.udid, false)
                        } label: {
                            Text("На \(target.name)")
                                .font(.caption.weight(.semibold))
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .koffiRowButton()
                    } else if otherDevices.count > 1 {
                        Menu("На другой") {
                            ForEach(otherDevices) { target in
                                Button(target.name) { onExport(target.udid, false) }
                            }
                        }
                        .menuStyle(.button)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
        }
        .contextMenu {
            Button("Выгрузить последнюю версию") { onExport(nil, false) }
            if !app.externalVersionId.isEmpty {
                Button("Выгрузить точную установленную версию") { onExport(nil, true) }
            }
            Button("Скопировать Bundle ID", action: onCopyBundleId)
            Divider()
            Button(role: .destructive, action: onUninstall) {
                Label("Удалить с iPhone…", systemImage: "trash")
            }
        }
    }
}

struct MyDeviceView: View {
    private static let gridColumns = [GridItem(.adaptive(minimum: 340), spacing: 14)]

    @Environment(AppState.self) var state
    @State private var appFilter = ""
    @State private var onlyUpdates = false
    @State private var appToUninstall: DeviceInstalledApp?

    private var selectedDevice: ConnectedDevice? {
        state.devices.first(where: { $0.udid == state.selectedDeviceUDID })
    }

    private var otherDevices: [ConnectedDevice] {
        state.devices.filter { $0.udid != state.selectedDeviceUDID }
    }

    private var updatesCount: Int {
        state.deviceUpdatesByBundleId.count
    }

    private var filteredApps: [DeviceInstalledApp] {
        let q = appFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let updates = state.deviceUpdatesByBundleId
        return state.deviceApps.filter { app in
            if onlyUpdates && updates[app.bundleId.lowercased()] == nil { return false }
            if q.isEmpty { return true }
            return app.name.lowercased().contains(q)
                || app.bundleId.lowercased().contains(q)
                || app.appleAccountEmail.lowercased().contains(q)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("Мой iPhone").font(.title2.bold())
                        if !state.deviceApps.isEmpty {
                            Text("· \(state.deviceApps.count)")
                                .font(.title3.weight(.medium))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    Spacer()
                    Button {
                        Task {
                            await state.refreshDevices()
                            await state.loadDeviceDetails()
                        }
                    } label: {
                        Label("Обновить", systemImage: "arrow.clockwise")
                    }
                    .koffiGlassButton()
                    .controlSize(.small)
                }

                if !state.transferQueue.isEmpty {
                    SectionCard(title: "Готово к переносу на другой iPhone (\(state.transferQueue.count))", icon: "iphone.and.arrow.right.outward") {
                        VStack(spacing: 8) {
                            ForEach(state.transferQueue) { item in
                                HStack(spacing: 12) {
                                    IdentifierIconView(
                                        cacheKey: "dev_\(item.bundleId)",
                                        appId: "",
                                        bundleId: item.bundleId,
                                        name: item.name,
                                        size: 38
                                    )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name).font(.subheadline.weight(.semibold))
                                        Text("Выгружено с «\(item.sourceDeviceName)»")
                                            .font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Spacer()

                                    GlassGroup(spacing: 6) {
                                        HStack(spacing: 6) {
                                            if state.devices.isEmpty {
                                                Text("Подключите второй iPhone")
                                                    .font(.caption2).foregroundStyle(.secondary)
                                            } else if state.devices.count == 1, let dev = state.devices.first {
                                                Button {
                                                    state.installIPA(path: item.ipaPath, displayName: item.name, targetUDID: dev.udid)
                                                } label: {
                                                    Text("Установить на \(dev.name)")
                                                        .fontWeight(.semibold)
                                                        .foregroundStyle(.primary)
                                                }
                                                .koffiGlassButton()
                                                .controlSize(.small)
                                            } else {
                                                Menu("Установить на…") {
                                                    ForEach(state.devices) { dev in
                                                        Button(dev.name) {
                                                            state.installIPA(path: item.ipaPath, displayName: item.name, targetUDID: dev.udid)
                                                        }
                                                    }
                                                }
                                                .koffiGlassMenu()
                                                .controlSize(.small)
                                            }

                                            Button {
                                                state.transferQueue.removeAll { $0.id == item.id }
                                            } label: {
                                                Image(systemName: "xmark")
                                            }
                                            .koffiGlassIconButton()
                                            .controlSize(.small)
                                        }
                                    }
                                }
                                .padding(10)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: KoffiRadius.inner, style: .continuous))
                            }
                        }
                    }
                }

                if let dev = selectedDevice {
                    SectionCard(title: dev.name, icon: "iphone.gen3") {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("iOS \(dev.iosVersion) • Подключение: \(dev.connectionType)")
                                    .font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                if state.devices.count > 1 {
                                    Text("Подключено устройств: \(state.devices.count)")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 9).padding(.vertical, 3)
                                        .koffiGlassCapsule(tint: Color.green.opacity(0.20))
                                        .foregroundStyle(KoffiPalette.successText)
                                }
                            }

                            if let storage = state.deviceStorage {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text("Память iPhone").font(.subheadline.weight(.medium))
                                        Spacer()
                                        Text("Свободно \(storage.formattedAvailable) из \(storage.formattedTotal)")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(storage.availableBytes < 2_000_000_000 ? KoffiPalette.warningText : KoffiPalette.successText)
                                    }
                                    ProgressView(value: storage.usedFraction)
                                        .progressViewStyle(.linear)
                                        .tint(storage.availableBytes < 2_000_000_000 ? KoffiPalette.warningText : Color.accentColor)
                                }
                            } else if state.isLoadingDeviceInfo {
                                ProgressView("Читаем данные с iPhone...").controlSize(.small)
                            }
                        }
                    }

                    HStack(spacing: 10) {
                        Text("Установленные приложения (\(filteredApps.count))")
                            .font(.headline)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        if updatesCount > 0 {
                            Button {
                                onlyUpdates.toggle()
                            } label: {
                                Label("Обновления (\(updatesCount))", systemImage: "arrow.up.circle.fill")
                                    .font(.caption.weight(.semibold))
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            .koffiGlassButton(prominent: onlyUpdates)
                            .controlSize(.small)
                        }
                        Spacer(minLength: 8)
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("Название, Bundle ID или Apple ID…", text: $appFilter)
                                .textFieldStyle(.plain)
                            if !appFilter.isEmpty {
                                Button { appFilter = "" } label: {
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
                        .frame(minWidth: 185, maxWidth: 260)
                    }

                    if state.isLoadingDeviceInfo && state.deviceApps.isEmpty {
                        ProgressView("Загружаем библиотеку устройства...").frame(maxWidth: .infinity).padding(.vertical, 30)
                    } else if filteredApps.isEmpty {
                        Text(onlyUpdates ? "Нет приложений с доступными обновлениями в каталоге." : "Список пуст или разблокируйте iPhone и нажмите «Доверять».")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        let localSet = state.localBundleIds
                        let updatesMap = state.deviceUpdatesByBundleId
                        LazyVGrid(columns: Self.gridColumns, spacing: 2) {
                            ForEach(filteredApps) { app in
                                let key = app.bundleId.lowercased()
                                DeviceAppRowView(
                                    app: app,
                                    hasLocal: localSet.contains(key),
                                    updateInfo: updatesMap[key],
                                    otherDevices: otherDevices,
                                    onExport: { targetUDID, exact in
                                        state.exportDeviceAppAndTransfer(app, targetDeviceUDID: targetUDID, useExactInstalledVersion: exact)
                                    },
                                    onCopyBundleId: {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(app.bundleId, forType: .string)
                                        state.statusText = "Скопировано: \(app.bundleId)"
                                    },
                                    onUninstall: {
                                        appToUninstall = app
                                    }
                                )
                            }
                        }
                        .transaction { $0.animation = nil }
                    }
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "iphone.slash").font(.system(size: 44)).foregroundStyle(.secondary)
                        Text("iPhone не подключён").font(.headline)
                        Text("Подключите iPhone или iPad к Mac кабелем, разблокируйте экран и нажмите «Доверять этому компьютеру».")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 60)
                    .koffiGlassPanel(cornerRadius: KoffiRadius.large)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 24)
        }
        .onAppear {
            if selectedDevice != nil && state.deviceApps.isEmpty && !state.isLoadingDeviceInfo {
                Task { await state.loadDeviceDetails() }
            }
        }
        .alert("Удалить приложение с iPhone?", isPresented: Binding(
            get: { appToUninstall != nil },
            set: { if !$0 { appToUninstall = nil } }
        ), presenting: appToUninstall) { app in
            Button("Отмена", role: .cancel) { appToUninstall = nil }
            Button("Удалить", role: .destructive) {
                state.uninstallDeviceApp(app)
                appToUninstall = nil
            }
        } message: { app in
            Text("Приложение «\(app.name)» (\(app.bundleId)) и его данные будут удалены с «\(selectedDevice?.name ?? "iPhone")».")
        }
    }
}
