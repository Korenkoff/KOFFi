import SwiftUI
import UniformTypeIdentifiers

struct InstallFileView: View {
    @Environment(AppState.self) var state
    @Binding var incomingPath: String?

    @State private var inspected: InspectedIPAInfo?
    @State private var isInspectingIPA = false
    @State private var loadGeneration = 0
    @State private var mode: InstallMode = .appStoreRestore
    @State private var isDropTargeted = false

    @State private var p12Path = ""
    @State private var p12Password = ""
    @State private var provisionPath = ""
    @State private var showAdvancedSign = false
    @State private var customBundleId = ""
    @State private var customName = ""
    @State private var dylibPath = ""
    @State private var installAfterSign = true

    @State private var appleEmail = ""
    @State private var applePassword = ""
    @State private var apple2FA = ""
    @FocusState private var focusApplePassword: Bool

    private func loadIPA(path: String, forcedMode: InstallMode? = nil) {
        loadGeneration += 1
        let myGen = loadGeneration
        isInspectingIPA = true
        Task {
            let info = await ShellEngine.shared.inspectIPA(path: path, checkDRM: true)
            guard loadGeneration == myGen else { return }
            inspected = info
            isInspectingIPA = false
            if let forcedMode {
                mode = forcedMode
            } else {
                mode = info.isFairPlayEncrypted ? .appStoreRestore : .freeAppleID
            }
        }
    }

    private func consumePendingResignIfNeeded() {
        guard let req = state.pendingResignRequest else { return }
        state.pendingResignRequest = nil
        appleEmail = req.accountEmail
        applePassword = ""
        apple2FA = ""
        loadIPA(path: req.ipaPath, forcedMode: req.isPaidDev ? .paidDeveloper : .freeAppleID)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            focusApplePassword = true
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Установить файл .ipa").font(.title2.bold())
                    Text("Перетащите файл — KOFFi сам определит, нужна ли подпись")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Button {
                    if let p = pickFile(extensions: ["ipa"]) { loadIPA(path: p) }
                } label: {
                    VStack(spacing: 10) {
                        if isInspectingIPA {
                            ProgressView()
                                .controlSize(.large)
                                .frame(height: 38)
                            Text("Анализируем .ipa…").font(.headline)
                            Text("Читаем Info.plist и проверяем подпись FairPlay").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Image(systemName: inspected == nil ? "arrow.down.doc.fill" : "checkmark.circle.fill")
                                .font(.system(size: 38))
                                .foregroundStyle(inspected == nil ? Color.accentColor : KoffiPalette.successText)

                            if let info = inspected {
                                Text(info.name).font(.title3.bold())
                                Text(
                                    info.isFairPlayEncrypted
                                        ? "Оригинальный файл из App Store • Версия \(info.version.isEmpty ? "—" : info.version)"
                                        : "Расшифрованный файл • Версия \(info.version.isEmpty ? "—" : info.version) • Нужна подпись"
                                )
                                .font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("Перетащите файл .ipa сюда").font(.headline)
                                Text("или нажмите, чтобы выбрать на Mac").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                    .koffiGlassPanel(
                        cornerRadius: KoffiRadius.large,
                        tint: isDropTargeted ? Color.accentColor.opacity(0.16) : nil,
                        interactive: true
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: KoffiRadius.large, style: .continuous)
                            .strokeBorder(
                                isDropTargeted ? Color.accentColor : Color.primary.opacity(0.14),
                                style: StrokeStyle(lineWidth: 1.4, dash: inspected == nil ? [7] : [])
                            )
                    )
                }
                .buttonStyle(.plain)
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                    guard let provider = providers.first else { return false }
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                        guard let url = extractDroppedFileURL(from: item) else { return }
                        Task { @MainActor in
                            switch url.pathExtension.lowercased() {
                            case "ipa":
                                loadIPA(path: url.path)
                            case "p12":
                                p12Path = url.path
                                mode = .certificateP12
                                state.statusText = "Выбран сертификат: \(url.lastPathComponent)"
                            case "mobileprovision":
                                provisionPath = url.path
                                mode = .certificateP12
                                state.statusText = "Выбран профиль: \(url.lastPathComponent)"
                            case "dylib":
                                dylibPath = url.path
                                showAdvancedSign = true
                                mode = .certificateP12
                                state.statusText = "Выбран твик: \(url.lastPathComponent)"
                            default:
                                state.statusText = "Поддерживается перетаскивание файлов .ipa, .p12, .mobileprovision и .dylib"
                            }
                        }
                    }
                    return true
                }

                Text("Как установить").font(.headline)

                GlassGroup(spacing: 10) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(InstallMode.allCases) { m in
                            let selected = (mode == m)
                            Button { mode = m } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: m.icon)
                                        .font(.title3)
                                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                        .frame(width: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(m.rawValue).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                        Text(m.subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                    Spacer()
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.5))
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                                .koffiGlassPanel(
                                    cornerRadius: KoffiRadius.inner,
                                    tint: selected ? Color.accentColor.opacity(0.15) : nil,
                                    interactive: true
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: KoffiRadius.inner, style: .continuous)
                                        .strokeBorder(selected ? Color.accentColor.opacity(0.6) : Color.clear, lineWidth: 1.2)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                switch mode {
                case .appStoreRestore:
                    SectionCard(title: "Прямая установка на iPhone", icon: "iphone.and.arrow.forward") {
                        HStack {
                            Text("Подходит для оригиналов из App Store. Просто нажмите «Установить».")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Установить на iPhone") {
                                guard let info = inspected else { return }
                                state.installIPA(path: info.path, displayName: info.name)
                            }
                            .koffiGlassButton(prominent: true)
                            .disabled(inspected == nil)
                        }
                    }

                case .certificateP12:
                    SectionCard(title: "Подпись своим сертификатом", icon: "key.fill") {
                        VStack(spacing: 10) {
                            HStack {
                                TextField("Сертификат (.p12) — нигде не сохраняется", text: $p12Path).koffiInputField()
                                Button("Выбрать") { if let p = pickFile(extensions: ["p12"]) { p12Path = p } }.koffiGlassButton()
                            }
                            SecureField("Пароль от сертификата (если есть)", text: $p12Password).koffiInputField()
                            HStack {
                                TextField("Профиль (.mobileprovision)", text: $provisionPath).koffiInputField()
                                Button("Выбрать") { if let p = pickFile(extensions: ["mobileprovision"]) { provisionPath = p } }.koffiGlassButton()
                            }

                            DisclosureGroup("Дополнительно (переименовать, сменить ID, твик)", isExpanded: $showAdvancedSign) {
                                VStack(spacing: 8) {
                                    HStack {
                                        TextField("Новое название", text: $customName).koffiInputField()
                                        TextField("Новый Bundle ID", text: $customBundleId).koffiInputField()
                                    }
                                    HStack {
                                        TextField("Файл .dylib (опционально)", text: $dylibPath).koffiInputField()
                                        Button("Выбрать") { if let p = pickFile(extensions: ["dylib"]) { dylibPath = p } }.koffiGlassButton()
                                    }
                                }
                                .padding(.top, 8)
                            }
                            .font(.caption)

                            HStack {
                                Toggle("Сразу установить на iPhone", isOn: $installAfterSign)
                                Spacer()
                                Button("Подписать и установить") {
                                    guard let info = inspected else { return }
                                    let pwd = p12Password
                                    p12Password = ""
                                    state.signWithP12AndInstall(
                                        ipaPath: info.path, p12Path: p12Path, p12Password: pwd,
                                        provisionPath: provisionPath, customBundleId: customBundleId,
                                        customName: customName, dylibPath: dylibPath, installAfter: installAfterSign
                                    )
                                }
                                .koffiGlassButton(prominent: true)
                                .disabled(inspected == nil || p12Path.isEmpty || provisionPath.isEmpty)
                            }
                        }
                    }

                case .freeAppleID, .paidDeveloper:
                    let isPaid = (mode == .paidDeveloper)
                    SectionCard(title: isPaid ? "Подпись через аккаунт разработчика" : "Бесплатная подпись на 7 дней", icon: "apple.logo") {
                        VStack(alignment: .leading, spacing: 10) {
                            if state.sideloadCLIPath.isEmpty {
                                HStack(spacing: 10) {
                                    Image(systemName: "wrench.and.screwdriver.fill")
                                        .foregroundStyle(KoffiPalette.warningText)
                                    Text("Для подписи через Apple ID требуется утилита emload или splice. Укажите её в Настройках → Для продвинутых.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Настройки") {
                                        state.openProToolsInSettings()
                                    }
                                    .koffiGlassButton()
                                    .controlSize(.small)
                                }
                                .padding(10)
                                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: KoffiRadius.field, style: .continuous))
                            } else if !isPaid {
                                Text("Совет: для бесплатной 7-дневной подписи лучше использовать отдельный Apple Account, а не основной с iCloud.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            TextField("Email Apple Account", text: $appleEmail).koffiInputField()
                            SecureField("Пароль (не сохраняется)", text: $applePassword)
                                .koffiInputField()
                                .focused($focusApplePassword)
                            TextField("Код 2FA (если пришёл на iPhone)", text: $apple2FA).koffiInputField()
                            HStack {
                                Text(isPaid ? "Действует 1 год без лимита приложений." : "Через 7 дней приложение нужно будет обновить.")
                                    .font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button("Установить на iPhone") {
                                    guard let info = inspected else { return }
                                    let pwd = applePassword
                                    let code = apple2FA
                                    applePassword = ""
                                    apple2FA = ""
                                    state.signWithAppleID(
                                        ipaPath: info.path, email: appleEmail, password: pwd, authCode: code, isPaidDev: isPaid
                                    )
                                }
                                .koffiGlassButton(prominent: true)
                                .disabled(inspected == nil || appleEmail.isEmpty || applePassword.isEmpty || state.sideloadCLIPath.isEmpty)
                            }
                        }
                    }
                }

                if !state.signedRecords.isEmpty {
                    Text("Срок действия подписей").font(.headline)
                    VStack(spacing: 10) {
                        ForEach(state.signedRecords) { rec in
                            let fileExists = !rec.ipaPath.isEmpty && FileManager.default.fileExists(atPath: rec.ipaPath)
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rec.appName).font(.body.weight(.medium))
                                    Text("\(rec.accountEmail) • \(rec.expirationStatusText)")
                                        .font(.caption)
                                        .foregroundStyle(rec.isExpiringSoon ? KoffiPalette.warningText : Color.secondary)
                                }
                                Spacer()
                                Text(rec.isPaidDev ? "1 год" : "7 дней")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(rec.isExpiringSoon ? KoffiPalette.warningText : Color.primary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .koffiGlassCapsule(tint: rec.isExpiringSoon ? Color.orange.opacity(0.24) : nil)

                                if fileExists {
                                    Button {
                                        state.requestResign(record: rec)
                                    } label: {
                                        Label("Переподписать", systemImage: "arrow.triangle.2.circlepath")
                                    }
                                    .koffiGlassButton(prominent: rec.isExpiringSoon)
                                    .controlSize(.small)
                                } else {
                                    Text("Файл перемещён")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .help("Исходный .ipa файл больше не найден по сохранённому пути")
                                }

                                Button(role: .destructive) {
                                    state.removeSignedRecord(rec)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .koffiGlassIconButton()
                                .controlSize(.small)
                            }
                            .padding(14)
                            .koffiGlassPanel(cornerRadius: KoffiRadius.inner)
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 24)
        }
        .onAppear {
            if let path = incomingPath {
                loadIPA(path: path)
                incomingPath = nil
            }
            consumePendingResignIfNeeded()
        }
        .onChange(of: incomingPath) { _, newPath in
            if let path = newPath {
                loadIPA(path: path)
                incomingPath = nil
            }
        }
        .onChange(of: state.pendingResignRequest) { _, _ in
            consumePendingResignIfNeeded()
        }
    }
}
