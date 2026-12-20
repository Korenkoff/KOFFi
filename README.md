<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/icon-dark.png" />
  <source media="(prefers-color-scheme: light)" srcset="docs/icon-light.png" />
  <img alt="KOFFi" src="docs/icon-dark.png" width="96" />
</picture>

# KOFFi

Менеджер iOS-приложений для **macOS (Apple Silicon)** и **Windows (x64 / ARM64)**.

[![Release](https://img.shields.io/github/v/release/Korenkoff/KOFFi?style=flat-square&label=Release&color=007AFF)](https://github.com/Korenkoff/KOFFi/releases/latest)
[![CI](https://img.shields.io/github/actions/workflow/status/Korenkoff/KOFFi/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/Korenkoff/KOFFi/actions/workflows/ci.yml)
[![macOS](https://img.shields.io/badge/macOS-14.0%2B%20(Apple%20Silicon)-black?style=flat-square&logo=apple)](#требования)
[![Windows](https://img.shields.io/badge/Windows-10%20%2F%2011%20(x64%20%7C%20ARM64)-0078D6?style=flat-square&logo=windows)](#версия-для-windows)
[![Stack](https://img.shields.io/badge/SwiftUI%20%7C%20.NET%208%20WPF-F05138?style=flat-square&logo=swift&logoColor=white)](#сборка-из-исходников)
[![License: MIT](https://img.shields.io/badge/License-MIT-green?style=flat-square)](LICENSE)

[Скачать последний релиз](https://github.com/Korenkoff/KOFFi/releases/latest) · [История изменений](CHANGELOG.md) · [Сообщить об ошибке](https://github.com/Korenkoff/KOFFi/issues/new/choose)

<br />

<img src="docs/screenshot-store.png" alt="KOFFi — Магазин" width="820" />

</div>

---

KOFFi позволяет скачивать и восстанавливать купленные приложения из App Store (включая удалённые), устанавливать и подписывать `.ipa` на iPhone и вести локальную библиотеку пакетов. Приложение работает прямо на вашем компьютере без собственного бэкенда и телеметрии.

## Возможности

- **Каталог и покупки из App Store** — каталог российских банков и популярных сервисов с группировкой сборок, фильтры по доступности и покупкам, выбор старых версий (`vX.Y.Z`) и синхронизация истории покупок.
- **Несколько Apple Account** — токены сессий хранятся в локальном зашифрованном сейфе, переключение между аккаунтами работает без повторных запросов системных окон пароля.
- **Установка и подпись `.ipa`** — прямая установка оригиналов из App Store (не слетают), локальная подпись своим сертификатом (`.p12` + `.mobileprovision`, смена названия, Bundle ID и инжект `.dylib`) или подпись бесплатным Apple Account на 7 дней с напоминаниями и переподписью в один клик. Поддерживается Drag & Drop и открытие `.ipa` из Finder / Проводника.
- **Очередь задач** — последовательная загрузка, подпись и установка нескольких приложений с просмотром очереди и отменой текущей операции.
- **Мой iPhone и библиотека «Скачанные»** — отображение свободной памяти, установленных приложений, их Apple ID и доступных обновлений; выгрузка и перенос `.ipa` между устройствами, удаление приложений, поиск, сортировка и очистка старых дубликатов.
- **Диагностика и перенос настроек** — перевод типичных ошибок `pymobiledevice3`, `zsign` и `ipatool` в понятные подсказки на русском; экспорт и импорт настроек с каталогом в JSON (совместим между macOS и Windows, без паролей, токенов и сертификатов).

| Установка и подпись `.ipa` | Мой iPhone |
| :---: | :---: |
| <img src="docs/screenshot-install.png" alt="Установка и подпись .ipa" width="460" /> | <img src="docs/screenshot-device.png" alt="Мой iPhone" width="460" /> |

## Версия для Windows

Исходный код версии для **Windows 10 / 11 (x64 и ARM64)** находится в папке [`windows/`](windows/). Приложение написано на **C# / .NET 8 / WPF (`Wpf.Ui` Fluent / Mica) + WebView2**, повторяет все возможности macOS-версии и полностью совместимо с ней по формату дампов настроек (`v2`).

- Хранение сессий в локальном сейфе `AES-256-GCM + HKDF-SHA256 + Windows DPAPI` (`%LOCALAPPDATA%\KOFFi\Vault`).
- Встроенный разбор `.ipa`, `Info.plist` (`bplist00` / XML) и заголовков Mach-O в памяти без внешних архиваторов.
- Событийный USB-монитор (`WM_DEVICECHANGE`), ассоциация `.ipa` в Проводнике, уведомления Windows Toast и готовые сборки в [Releases](https://github.com/Korenkoff/KOFFi/releases/latest) — установщик Inno Setup (`.exe`) и портативный `.zip`.

<div align="center">
  <img src="docs/screenshot-win-store.png" alt="KOFFi for Windows — Магазин" width="800" />
</div>

<br />

| Установка и подпись `.ipa` | Скачанные |
| :---: | :---: |
| ![KOFFi for Windows — Установка .ipa](docs/screenshot-win-install.png) | ![KOFFi for Windows — Скачанные](docs/screenshot-win-library.png) |

## Установка

### macOS (Apple Silicon)

1. Скачайте **`KOFFi-x.x-arm64.dmg`** со страницы [Releases](https://github.com/Korenkoff/KOFFi/releases/latest).
2. Откройте образ и перетащите **KOFFi** в `/Applications`.
3. При первом запуске мастер проверит окружение и при необходимости поставит `pymobiledevice3` (через `uv` с проверкой SHA-256). Бинарники `ipatool` и `zsign` уже вшиты в приложение.

> [!NOTE]
> Приложение распространяется бесплатно без платной нотаризации Apple Developer, поэтому macOS может показать предупреждение Gatekeeper. Чтобы снять карантин, выполните в Терминале:
> ```bash
> xattr -cr /Applications/KOFFi.app
> ```

### Windows (x64 / ARM64)

1. Скачайте со страницы [Releases](https://github.com/Korenkoff/KOFFi/releases/latest) установщик **`KOFFi-Setup-x.x-<arch>.exe`** (или портативный архив **`KOFFi-x.x-win-<arch>-portable.zip`**).
2. Установите драйвер Apple USB — [«Устройства Apple» (Apple Devices)](https://apps.microsoft.com/detail/9np83lwlpz9k) из Microsoft Store или классический iTunes (нужен для подключения iPhone).
3. Запустите **KOFFi** — `ipatool.exe` уже вшит в сборку, а `pymobiledevice3` мастер первого запуска поставит автоматически через `uv` (с проверкой SHA-256). Для локальной подписи своим `.p12`-сертификатом при необходимости положите `zsign.exe` в папку `Helpers\`.

## Требования

- **macOS:** Mac на Apple Silicon (M1–M4), macOS 14.0 Sonoma или новее (на macOS 26 используется Liquid Glass, на macOS 14–15 — стандартный material-интерфейс).
- **Windows:** Windows 10 (19041+) или Windows 11 (`x64` / `ARM64`), Microsoft Edge WebView2 Runtime (предустановлен в Windows 11) и Apple Devices / iTunes для USB-драйвера.

## Приватность и хранение данных

- Приложение общается только напрямую с серверами Apple и открытым каталогом на GitHub — собственного бэкенда и аналитики нет.
- Сессии Apple Account шифруются локально: на macOS — `AES-GCM` + `HKDF-SHA256` (`~/Library/Application Support/KOFFi/Vault`, права `0700`/`0600`), на Windows — `AES-256-GCM` + `HKDF-SHA256` + `DPAPI CurrentUser` (`%LOCALAPPDATA%\KOFFi\Vault`). Сырой пароль Apple ID не сохраняется.
- Инспекция `.ipa`, чтение `Info.plist` и проверка заголовков Mach-O выполняются в памяти без распаковки архивов на диск; при автоустановке `uv` проверяется контрольная сумма SHA-256.
- Пароли, токены и коды 2FA автоматически маскируются в журнале событий и не попадают в файлы экспорта.

## Сборка из исходников

### macOS

Установите Xcode Command Line Tools (`xcode-select --install`) и ARM64-зависимости:

```bash
brew install zsign
brew trust --formula kosthi/tap/ipatool-rs
brew install kosthi/tap/ipatool-rs
curl -LsSf https://astral.sh/uv/install.sh | sh
~/.local/bin/uv tool install --managed-python pymobiledevice3
```

Сборка, тесты и упаковка:

```bash
swift test --arch arm64
./build_app.sh          # или ./build_app.sh --offline
open KOFFi.app
./build_dmg.sh          # создаст dist/KOFFi-<VERSION>-arm64.dmg
```

### Windows

Требуется [.NET 8 SDK](https://dotnet.microsoft.com/download/dotnet/8.0) (и опционально [Inno Setup 6](https://jrsoftware.org/isinfo.php) для сборки `.exe`-установщика):

```powershell
cd windows
dotnet test

# Портативная сборка (win-x64 или win-arm64)
.\build_windows.ps1 -Runtime win-x64

# Сборка обеих архитектур вместе с установщиками Inno Setup в windows/dist/
.\build_windows.ps1 -AllArchitectures -BuildInstaller
```

## Благодарности и лицензия

Основано на открытых проектах [`ipatool-rs`](https://github.com/kosthi/ipatool-rs), [`zsign`](https://github.com/zhlynn/zsign), [`pymobiledevice3`](https://github.com/doronz88/pymobiledevice3), открытом каталоге приложений и `IPA_Downloader`.

Лицензия — **[MIT](LICENSE)**.
