import Foundation

public enum IpatoolErrorKind: Equatable, Sendable {
    case notOwned
    case authExpired
    case transient
    case other
}

public enum ErrorDiagnostics {
    public static func isTwoFactorPrompt(_ combinedLowercased: String) -> Bool {
        let markers = [
            "2fa", "auth-code", "auth code", "two-factor", "two factor",
            "verification code", "security code", "enter code",
            "2-step", "two-step", "sms code"
        ]
        return markers.contains(where: { combinedLowercased.contains($0) })
    }

    public static func classifyIpatoolError(_ combinedOutput: String) -> IpatoolErrorKind {
        let low = combinedOutput.lowercased()
        let authMarkers = [
            "unauthorized", "invalid token", "password token", "not logged in",
            "must login", "login required", "sign in", "authentication",
            "session expired", "token expired", "401", "403", "keychain", "credential"
        ]
        if authMarkers.contains(where: { low.contains($0) }) {
            return .authExpired
        }
        let transientMarkers = [
            "timed out", "timeout", "dns", "connection", "network",
            "429", "500", "502", "503", "504", "tls", "ssl", "eof",
            "broken pipe", "reset by peer", "could not resolve", "rate limit", "temporarily"
        ]
        if transientMarkers.contains(where: { low.contains($0) }) {
            return .transient
        }
        let notOwnedMarkers = [
            "license", "purchase", "not purchased", "does not own", "not found",
            "failed to find", "no versions", "item not found", "redownload", "buy", "customer"
        ]
        if notOwnedMarkers.contains(where: { low.contains($0) }) {
            return .notOwned
        }
        return .other
    }

    /// Преобразует сырой вывод pymobiledevice3 при установке .ipa в понятную подсказку.
    public static func explainInstallError(_ combinedOutput: String, deviceName: String) -> String {
        let low = combinedOutput.lowercased()
        if low.contains("passwordprotected") || low.contains("devicelocked") || low.contains("device is locked") {
            return "Разблокируйте \(deviceName) и повторите установку"
        }
        if low.contains("pairingdialogresponsepending") || low.contains("invalidhostid") || low.contains("not paired") || low.contains("untrusted") {
            return "Нажмите «Доверять этому компьютеру» на экране \(deviceName)"
        }
        if low.contains("developermode") || low.contains("developer mode") {
            return "Включите «Режим разработчика» в Настройках \(deviceName) → Конфиденциальность"
        }
        if low.contains("notenoughspace") || low.contains("no space left") || low.contains("insufficient") {
            return "На \(deviceName) недостаточно свободной памяти"
        }
        if low.contains("deviceversion") || low.contains("minimumosversion") || low.contains("requires a newer") || low.contains("incompatible") {
            return "Приложение требует более новую версию iOS на \(deviceName)"
        }
        if low.contains("incorrectarchitecture") || low.contains("unsupported architecture") {
            return "Несовместимая архитектура приложения для \(deviceName)"
        }
        if low.contains("mismatchedapplicationidentifierentitlement") || low.contains("mismatched bundle") || low.contains("already installed") || low.contains("duplicateidentifier") {
            return "Конфликт Bundle ID — удалите старую версию приложения на \(deviceName) или смените ID"
        }
        if low.contains("maximumnumberofinstalledapps") || low.contains("max") && low.contains("3 app") {
            return "Достигнут лимит 3 бесплатных приложений на 7 дней — удалите одно из подписанных"
        }
        if low.contains("expired") || low.contains("revoked") {
            return "Сертификат или профиль .mobileprovision истёк либо отозван"
        }
        if low.contains("applicationverificationfailed") || low.contains("codesignature") || low.contains("signer") || low.contains("provisioning") {
            return "Ошибка проверки подписи — проверьте сертификат/UDID устройства в профиле или войдите в нужный Apple ID"
        }
        if low.contains("devicenotfound") || low.contains("no device") || low.contains("muxerror") || low.contains("broken pipe") {
            return "\(deviceName) отключился — переподключите кабель"
        }
        return "Не удалось установить на \(deviceName) — подробности в журнале событий"
    }

    /// Преобразует сырой вывод zsign в понятную подсказку.
    public static func explainZsignError(_ combinedOutput: String) -> String {
        let low = combinedOutput.lowercased()
        if low.contains("mac verify failure") || low.contains("wrong password") || low.contains("invalid password") || low.contains("pkcs12") && low.contains("parse") {
            return "Неверный пароль от сертификата .p12"
        }
        if low.contains("expired") || low.contains("not after") {
            return "Сертификат .p12 или профиль .mobileprovision просрочен"
        }
        if low.contains("provisioning") || low.contains("mobileprovision") || low.contains("parse provision") {
            return "Некорректный или повреждённый файл .mobileprovision"
        }
        if low.contains("can't find") || low.contains("no such file") || low.contains("failed to open") {
            return "Не найден один из указанных файлов (.ipa, .p12, .mobileprovision или .dylib)"
        }
        if low.contains("dylib") || low.contains("inject") {
            return "Не удалось инжектить указанный .dylib — проверьте совместимость с ARM64"
        }
        if low.contains("encrypted") || low.contains("cryptid") {
            return "Файл зашифрован FairPlay (оригинал App Store) — его нельзя переподписать"
        }
        return "Не удалось подписать .ipa — проверьте сертификат, пароль и профиль (см. журнал)"
    }
}
