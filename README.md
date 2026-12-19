<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/icon-dark.png" />
  <source media="(prefers-color-scheme: light)" srcset="docs/icon-light.png" />
  <img alt="KOFFi" src="docs/icon-dark.png" width="96" />
</picture>

# KOFFi

Менеджер iOS-приложений для macOS (Apple Silicon) на SwiftUI.

[![Release](https://img.shields.io/github/v/release/Korenkoff/KOFFi?style=flat-square&label=Release&color=007AFF)](https://github.com/Korenkoff/KOFFi/releases/latest)
[![CI](https://img.shields.io/github/actions/workflow/status/Korenkoff/KOFFi/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/Korenkoff/KOFFi/actions/workflows/ci.yml)
[![Platform](https://img.shields.io/badge/macOS-14.0%2B%20(Apple%20Silicon)-black?style=flat-square&logo=apple)](#требования)
[![Swift](https://img.shields.io/badge/Swift-5.10%2B%20%2F%20SwiftUI-F05138?style=flat-square&logo=swift&logoColor=white)](#сборка-из-исходников)
[![License: MIT](https://img.shields.io/badge/License-MIT-green?style=flat-square)](LICENSE)

[Скачать .dmg](https://github.com/Korenkoff/KOFFi/releases/latest) · [История изменений](CHANGELOG.md) · [Сообщить об ошибке](https://github.com/Korenkoff/KOFFi/issues/new/choose)

<br />

<img src="docs/screenshot-store.png" alt="KOFFi — Магазин" width="820" />

</div>

---

KOFFi позволяет скачивать и восстанавливать купленные приложения из App Store (включая удалённые), устанавливать и подписывать `.ipa` на iPhone и вести локальную библиотеку пакетов. Приложение работает прямо на Mac без собственного бэкенда и телеметрии.

## Возможности

- **Каталог и покупки из App Store** — каталог российских банков и популярных сервисов с группировкой сборок, фильтры по доступности и покупкам, выбор старых версий (`vX.Y.Z`) и синхронизация истории покупок.
- **Несколько Apple Account** — токены сессий хранятся в локальном зашифрованном сейфе, переключение между аккаунтами работает без повторных запросов системного Keychain.
- **Установка и подпись `.ipa`** — прямая установка оригиналов из App Store (не слетают), локальная подпись своим сертификатом (`.p12` + `.mobileprovision`, смена названия, Bundle ID и инжект `.dylib`) или подпись бесплатным Apple Account на 7 дней с напоминаниями и переподписью в один клик. Поддерживается Drag & Drop и открытие `.ipa` из Finder.
- **Очередь задач** — последовательная загрузка, подпись и установка нескольких приложений с просмотром очереди и отменой текущей операции.
- **Мой iPhone и библиотека «Скачанные»** — отображение свободной памяти, установленных приложений, их Apple ID и доступных обновлений; выгрузка и перенос `.ipa` между устройствами, удаление приложений, поиск, сортировка и очистка старых дубликатов.
- **Диагностика и экспорт настроек** — перевод типичных ошибок `pymobiledevice3`, `zsign` и `ipatool` в понятные подсказки на русском; экспорт и импорт настроек с каталогом в JSON без паролей, токенов и сертификатов.

| Установка и подпись `.ipa` | Мой iPhone |
| :---: | :---: |
| ![Установка и подпись .ipa](docs/screenshot-install.png) | ![Мой iPhone](docs/screenshot-device.png) |

## Установка

1. Скачайте **`KOFFi-x.x-arm64.dmg`** со страницы [Releases](https://github.com/Korenkoff/KOFFi/releases/latest).
2. Откройте образ и перетащите **KOFFi** в `/Applications`.
3. При первом запуске мастер проверит окружение и при необходимости поставит `pymobiledevice3` (через `uv` с проверкой SHA-256). Бинарники `ipatool` и `zsign` уже вшиты в приложение.

> [!NOTE]
> Приложение распространяется бесплатно без платной нотаризации Apple Developer, поэтому macOS может показать предупреждение Gatekeeper. Чтобы снять карантин, выполните в Терминале:
> ```bash
> xattr -cr /Applications/KOFFi.app
> ```

## Требования

- Mac на Apple Silicon (M1–M4)
- macOS 14.0 Sonoma или новее (на macOS 26 используется Liquid Glass, на macOS 14–15 — стандартный material-интерфейс)

## Приватность и хранение данных

- Приложение общается только напрямую с серверами Apple и открытым каталогом на GitHub — собственного бэкенда и аналитики нет.
- Сессии Apple Account шифруются локально (`AES-GCM` + `HKDF-SHA256`) в `~/Library/Application Support/KOFFi/Vault` с правами `0700`/`0600`. Сырой пароль Apple ID из файлов сессий `ipatool` не сохраняется.
- Инспекция `.ipa` и извлечение иконок выполняются потоково в памяти (`unzip -p`) без распаковки архивов на диск; при автоустановке `uv` проверяется контрольная сумма SHA-256.
- Пароли, токены и коды 2FA автоматически маскируются в журнале событий и не попадают в файлы экспорта.

## Сборка из исходников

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

## Благодарности и лицензия

Основано на открытых проектах [`ipatool-rs`](https://github.com/kosthi/ipatool-rs), [`zsign`](https://github.com/zhlynn/zsign), [`pymobiledevice3`](https://github.com/doronz88/pymobiledevice3), открытом каталоге приложений и `IPA_Downloader`.

Лицензия — **[MIT](LICENSE)**.
