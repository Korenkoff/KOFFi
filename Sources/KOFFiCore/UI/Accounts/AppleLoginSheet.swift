import SwiftUI

struct AppleLoginSheet: View {
    @Environment(AppState.self) var state
    @Environment(\.dismiss) var dismiss
    let prefill: AppleAccountProfile?

    @State private var label = ""
    @State private var region = "RU"
    @State private var email = ""
    @State private var password = ""
    @State private var authCode = ""
    @State private var needs2FA = false
    @State private var errorMsg = ""

    private let regions = ["RU", "US", "IN", "TR", "KZ", "BY", "GB"]

    private func submit() {
        guard !email.isEmpty, !password.isEmpty, (!needs2FA || !authCode.isEmpty), !state.isBusy else { return }
        errorMsg = ""
        Task {
            let res = await state.addAndLoginAccount(
                label: label, email: email, password: password, region: region, authCode: authCode
            )
            switch res {
            case .success:
                password = ""
                authCode = ""
                dismiss()
            case .needsTwoFactor:
                needs2FA = true
            case .failed(let msg):
                errorMsg = msg
            }
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Spacer()
                Button { password = ""; dismiss() } label: {
                    Image(systemName: "xmark")
                }
                .koffiGlassIconButton()
                .controlSize(.small)
            }

            Image(systemName: "apple.logo").font(.system(size: 36))
            Text(needs2FA ? "Подтверждение входа" : "Вход в Apple Account").font(.title2.bold())
            Text(needs2FA ? "На ваш iPhone отправлен 6-значный код." : "Пароль используется только для входа и не сохраняется в дампы.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)

            if !needs2FA {
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        TextField("Название (например: Банки РФ)", text: $label)
                            .koffiInputField()
                        Picker("Регион", selection: $region) {
                            ForEach(regions, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 78)
                    }
                    TextField("Email Apple Account", text: $email)
                        .koffiInputField()
                    SecureField("Пароль", text: $password)
                        .koffiInputField()
                        .onSubmit { submit() }
                }
            } else {
                TextField("6-значный код", text: $authCode)
                    .koffiInputField()
                    .font(.title3.monospacedDigit())
                    .multilineTextAlignment(.center)
                    .frame(width: 200)
                    .onSubmit { submit() }
            }

            if !errorMsg.isEmpty {
                Text(errorMsg)
                    .font(.caption)
                    .foregroundStyle(KoffiPalette.dangerText)
                    .multilineTextAlignment(.center)
            }

            GlassGroup(spacing: 10) {
                HStack {
                    if needs2FA {
                        Button("Назад") {
                            needs2FA = false
                            authCode = ""
                            errorMsg = ""
                        }
                        .koffiGlassButton()
                    } else {
                        Button("Отмена") { password = ""; dismiss() }
                            .koffiGlassButton()
                    }
                    Spacer()
                    Button(needs2FA ? "Подтвердить" : "Продолжить") {
                        submit()
                    }
                    .keyboardShortcut(.defaultAction)
                    .koffiGlassButton(prominent: true)
                    .disabled(email.isEmpty || password.isEmpty || (needs2FA && authCode.isEmpty) || state.isBusy)
                }
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(width: 410)
        .onAppear {
            if let prefill { label = prefill.label; region = prefill.region; email = prefill.email }
        }
    }
}
