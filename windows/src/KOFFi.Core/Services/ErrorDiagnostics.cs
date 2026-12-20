namespace KOFFi.Core.Services;

public enum IpatoolErrorKind
{
    NotOwned,
    AuthExpired,
    Transient,
    Other
}

public static class ErrorDiagnostics
{
    private static readonly string[] TwoFactorMarkers =
    [
        "2fa", "auth-code", "auth code", "two-factor", "two factor",
        "verification code", "security code", "enter code",
        "2-step", "two-step", "sms code"
    ];

    private static readonly string[] AuthMarkers =
    [
        "unauthorized", "invalid token", "password token", "not logged in",
        "must login", "login required", "sign in", "authentication",
        "session expired", "token expired", "401", "403", "keychain", "credential"
    ];

    private static readonly string[] TransientMarkers =
    [
        "timed out", "timeout", "dns", "connection", "network",
        "429", "500", "502", "503", "504", "tls", "ssl", "eof",
        "broken pipe", "reset by peer", "could not resolve", "rate limit", "temporarily"
    ];

    private static readonly string[] NotOwnedMarkers =
    [
        "license", "purchase", "not purchased", "does not own", "not found",
        "failed to find", "no versions", "item not found", "redownload", "buy", "customer"
    ];

    public static bool IsTwoFactorPrompt(string combinedLowercased)
    {
        return TwoFactorMarkers.Any(m => combinedLowercased.Contains(m, StringComparison.Ordinal));
    }

    public static IpatoolErrorKind ClassifyIpatoolError(string combinedOutput)
    {
        var low = combinedOutput.ToLowerInvariant();
        if (AuthMarkers.Any(m => low.Contains(m, StringComparison.Ordinal)))
            return IpatoolErrorKind.AuthExpired;
        if (TransientMarkers.Any(m => low.Contains(m, StringComparison.Ordinal)))
            return IpatoolErrorKind.Transient;
        if (NotOwnedMarkers.Any(m => low.Contains(m, StringComparison.Ordinal)))
            return IpatoolErrorKind.NotOwned;
        return IpatoolErrorKind.Other;
    }

    public static string ExplainInstallError(string combinedOutput, string deviceName)
    {
        var low = combinedOutput.ToLowerInvariant();
        if (low.Contains("passwordprotected") || low.Contains("devicelocked") || low.Contains("device is locked"))
            return $"Разблокируйте {deviceName} и повторите установку";
        if (low.Contains("pairingdialogresponsepending") || low.Contains("invalidhostid") || low.Contains("not paired") || low.Contains("untrusted"))
            return $"Нажмите «Доверять этому компьютеру» на экране {deviceName}";
        if (low.Contains("developermode") || low.Contains("developer mode"))
            return $"Включите «Режим разработчика» в Настройках {deviceName} → Конфиденциальность";
        if (low.Contains("notenoughspace") || low.Contains("no space left") || low.Contains("insufficient"))
            return $"На {deviceName} недостаточно свободной памяти";
        if (low.Contains("deviceversion") || low.Contains("minimumosversion") || low.Contains("requires a newer") || low.Contains("incompatible"))
            return $"Приложение требует более новую версию iOS на {deviceName}";
        if (low.Contains("incorrectarchitecture") || low.Contains("unsupported architecture"))
            return $"Несовместимая архитектура приложения для {deviceName}";
        if (low.Contains("mismatchedapplicationidentifierentitlement") || low.Contains("mismatched bundle") || low.Contains("already installed") || low.Contains("duplicateidentifier"))
            return $"Конфликт Bundle ID — удалите старую версию приложения на {deviceName} или смените ID";
        if (low.Contains("maximumnumberofinstalledapps") || (low.Contains("max") && low.Contains("3 app")))
            return "Достигнут лимит 3 бесплатных приложений на 7 дней — удалите одно из подписанных";
        if (low.Contains("expired") || low.Contains("revoked"))
            return "Сертификат или профиль .mobileprovision истёк либо отозван";
        if (low.Contains("applicationverificationfailed") || low.Contains("codesignature") || low.Contains("signer") || low.Contains("provisioning"))
            return "Ошибка проверки подписи — проверьте сертификат/UDID устройства в профиле или войдите в нужный Apple ID";
        if (low.Contains("connectionrefused") || low.Contains("usbmux") || low.Contains("apple mobile device"))
            return "Нет связи со службой Apple Mobile Device (iTunes / Apple Devices) — проверьте драйвер USB";
        if (low.Contains("devicenotfound") || low.Contains("no device") || low.Contains("muxerror") || low.Contains("broken pipe"))
            return $"{deviceName} отключился — переподключите кабель";
        return $"Не удалось установить на {deviceName} — подробности в журнале событий";
    }

    public static string ExplainZsignError(string combinedOutput)
    {
        var low = combinedOutput.ToLowerInvariant();
        if (low.Contains("mac verify failure") || low.Contains("wrong password") || low.Contains("invalid password") || (low.Contains("pkcs12") && low.Contains("parse")))
            return "Неверный пароль от сертификата .p12";
        if (low.Contains("expired") || low.Contains("not after"))
            return "Сертификат .p12 или профиль .mobileprovision просрочен";
        if (low.Contains("provisioning") || low.Contains("mobileprovision") || low.Contains("parse provision"))
            return "Некорректный или повреждённый файл .mobileprovision";
        if (low.Contains("can't find") || low.Contains("no such file") || low.Contains("failed to open"))
            return "Не найден один из указанных файлов (.ipa, .p12, .mobileprovision или .dylib)";
        if (low.Contains("dylib") || low.Contains("inject"))
            return "Не удалось инжектить указанный .dylib — проверьте совместимость с ARM64";
        if (low.Contains("encrypted") || low.Contains("cryptid"))
            return "Файл зашифрован FairPlay (оригинал App Store) — его нельзя переподписать";
        return "Не удалось подписать .ipa — проверьте сертификат, пароль и профиль (см. журнал)";
    }
}
