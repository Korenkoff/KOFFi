import SwiftUI

private struct AccountRowView: View {
    let acc: AppleAccountProfile
    let isActive: Bool
    let libCount: Int
    let onOpenLibrary: () -> Void
    let onRelogin: () -> Void
    let onSelect: () -> Void
    let onDelete: () -> Void

    var body: some View {
        GlassListRow(leadingDividerInset: 64) { _ in
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(acc.hasStoredToken ? Color.primary.opacity(0.08) : Color.orange.opacity(0.16))
                        .frame(width: 40, height: 40)
                    Image(systemName: acc.hasStoredToken ? "apple.logo" : "lock.fill")
                        .foregroundStyle(acc.hasStoredToken ? Color.primary : KoffiPalette.warningText)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(acc.label).font(.body.weight(.semibold))
                        Text(acc.region).font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .koffiGlassCapsule()
                    }
                    Text(acc.hasStoredToken ? "\(acc.email) • В библиотеке: \(libCount)" : "\(acc.email) • Нужен повторный вход")
                        .font(.caption)
                        .foregroundStyle(acc.hasStoredToken ? Color.secondary : KoffiPalette.warningText)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                GlassGroup(spacing: 6) {
                    HStack(spacing: 6) {
                        if acc.hasStoredToken {
                            Button(action: onOpenLibrary) {
                                Label("Библиотека", systemImage: "books.vertical.fill")
                            }
                            .koffiGlassButton()
                            .controlSize(.small)
                        }

                        if !acc.hasStoredToken {
                            Button("Войти", action: onRelogin)
                                .koffiGlassButton(prominent: true)
                                .controlSize(.small)
                        } else if isActive {
                            Text("Активен")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(KoffiPalette.successText)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .koffiGlassCapsule(tint: Color.green.opacity(0.22))
                        } else {
                            Button(action: onSelect) {
                                Text("Выбрать")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                            }
                            .koffiGlassButton()
                            .controlSize(.small)
                        }

                        Button(role: .destructive, action: onDelete) {
                            Image(systemName: "trash")
                        }
                        .help("Удалить аккаунт")
                        .koffiGlassIconButton()
                        .controlSize(.small)
                    }
                }
            }
        }
    }
}

struct AccountsView: View {
    @Environment(AppState.self) var state
    let onAddAccount: () -> Void
    let onReloginAccount: (AppleAccountProfile) -> Void
    @State private var accountToDelete: AppleAccountProfile?
    @State private var libraryAccount: AppleAccountProfile?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("Аккаунты").font(.title2.bold())
                        Text("· \(state.accounts.count)")
                            .font(.title3.weight(.medium))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer()
                    Button { onAddAccount() } label: {
                        Label("Добавить аккаунт", systemImage: "plus")
                    }
                    .koffiGlassButton(prominent: true)
                    .controlSize(.small)
                }

                if state.accounts.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "apple.logo").font(.system(size: 40)).foregroundStyle(.secondary)
                        Text("Пока нет добавленных аккаунтов").font(.headline)
                        Text("Токены хранятся локально в зашифрованном сейфе на вашем Mac и передаются без окон Keychain. Пароли никогда не попадают в дампы.")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 400)
                        Button("Войти в Apple Account") { onAddAccount() }
                            .koffiGlassButton(prominent: true)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 50)
                    .koffiGlassPanel(cornerRadius: KoffiRadius.large)
                } else {
                    LazyVStack(spacing: 2) {
                        ForEach(state.accounts) { acc in
                            AccountRowView(
                                acc: acc,
                                isActive: acc.id == state.activeAccountId,
                                libCount: state.libraryCount(for: acc),
                                onOpenLibrary: { libraryAccount = acc },
                                onRelogin: { onReloginAccount(acc) },
                                onSelect: { Task { await state.switchAccount(acc) } },
                                onDelete: { accountToDelete = acc }
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 24)
        }
        .sheet(item: $libraryAccount) { acc in
            AccountLibrarySheet(account: acc)
                .environment(state)
        }
        .alert("Удалить аккаунт?", isPresented: Binding(
            get: { accountToDelete != nil },
            set: { if !$0 { accountToDelete = nil } }
        ), presenting: accountToDelete) { acc in
            Button("Отмена", role: .cancel) { accountToDelete = nil }
            Button("Удалить", role: .destructive) {
                state.removeAccount(acc)
                accountToDelete = nil
            }
        } message: { acc in
            Text("Сохранённый токен и веб-сессия для «\(acc.label)» (\(acc.email)) будут удалены с этого Mac.")
        }
    }
}
