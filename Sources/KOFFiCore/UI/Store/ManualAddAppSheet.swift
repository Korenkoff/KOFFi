import SwiftUI

struct ManualAddAppSheet: View {
    @Environment(AppState.self) var state
    @Environment(\.dismiss) var dismiss
    @State private var manualName = ""
    @State private var manualId = ""
    @State private var validationError = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Добавить приложение по ID").font(.title3.bold())
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                }
                .koffiGlassIconButton()
                .controlSize(.small)
            }

            TextField("Название (например, Сбер Клон)", text: $manualName)
                .koffiInputField()
            TextField("Ссылка из App Store, App ID или Bundle ID", text: $manualId)
                .koffiInputField()
                .onChange(of: manualId) { _, _ in
                    if !validationError.isEmpty { validationError = "" }
                }

            if !validationError.isEmpty {
                Text(validationError)
                    .font(.caption)
                    .foregroundStyle(KoffiPalette.dangerText)
            }

            GlassGroup(spacing: 10) {
                HStack {
                    Button("Отмена") { dismiss() }
                        .koffiGlassButton()
                    Spacer()
                    Button("Добавить") {
                        guard let parsed = CatalogParser.parseManualIdentifier(manualId) else {
                            validationError = "Укажите корректный числовой App ID, ссылку App Store (…/id123456) или Bundle ID."
                            return
                        }
                        let idTag = !parsed.appId.isEmpty ? parsed.appId : parsed.bundleId
                        if let existing = state.catalog.first(where: { app in
                            app.editions.contains(where: {
                                (!parsed.appId.isEmpty && $0.appId == parsed.appId) ||
                                (!parsed.bundleId.isEmpty && $0.bundleId.lowercased() == parsed.bundleId.lowercased())
                            })
                        }) {
                            validationError = "Уже есть в каталоге: «\(existing.name)»."
                            return
                        }
                        let trimmedName = manualName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let edition = AppEdition(
                            id: "manual_\(idTag)_\(UUID().uuidString.prefix(6))",
                            title: "Добавлено вручную",
                            appId: parsed.appId,
                            bundleId: parsed.bundleId
                        )
                        let newApp = CatalogApp(
                            name: trimmedName.isEmpty ? idTag : trimmedName,
                            category: "Свои",
                            editions: [edition],
                            iconSymbol: "app.badge.fill",
                            accentName: "blue"
                        )
                        state.catalog.insert(newApp, at: 0)
                        state.saveCatalog()
                        state.selectedTab = .store
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .koffiGlassButton(prominent: true)
                    .disabled(manualId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(22)
        .frame(width: 420)
    }
}
