<div align="center">

# KOFFi

**Нативный менеджер приложений iOS для macOS (Apple Silicon) на SwiftUI**

[![Latest Release](https://img.shields.io/github/v/release/Korenkoff/KOFFi?style=flat-square&label=Release&color=007AFF)](https://github.com/Korenkoff/KOFFi/releases/latest)
[![CI](https://img.shields.io/github/actions/workflow/status/Korenkoff/KOFFi/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/Korenkoff/KOFFi/actions/workflows/ci.yml)
[![Platform](https://img.shields.io/badge/macOS-14.0%2B%20(Apple%20Silicon)-black?style=flat-square&logo=apple)](#требования)
[![Swift](https://img.shields.io/badge/Swift-5.10%2B%20%2F%20SwiftUI-F05138?style=flat-square&logo=swift&logoColor=white)](#сборка-из-исходников)
[![License: MIT](https://img.shields.io/badge/License-MIT-green?style=flat-square)](LICENSE)

Восстанавливайте удалённые из App Store приложения (банки и сервисы РФ), переносите `.ipa` между iPhone, подписывайте сторонние пакеты и управляйте устройством — **полностью локально на вашем Mac**, без сторонних серверов и телеметрии.

**[Скачать последний релиз (.dmg)](https://github.com/Korenkoff/KOFFi/releases/latest)** · **[История изменений](CHANGELOG.md)** · **[Сообщить об ошибке](https://github.com/Korenkoff/KOFFi/issues/new/choose)**

</div>

---

## Возможности

* **Магазин и восстановление покупок из App Store**
  * Открытый каталог российских банков и популярных сервисов с автогруппировкой клонов и сборок.
  * Быстрые фильтры **«В App Store»** и **«В покупках»**, сортировка (по умолчанию, А–Я, сначала доступные в App Store, сначала свежие), отображение размера и минимальной версии iOS из `availability.json`.
  * Выбор любой старой версии с понятными номерами (`v15.4.0`) через `ipatool version meta`.
  * Плавная прокрутка **120 FPS** благодаря `@Observable`, пре-декодированию иконок в BGRA вне главного потока и разделению слоёв Liquid Glass.
* **Очередь задач и отмена**
  * Последовательная очередь скачиваний, подписей и установок (`2 из 5`) с просмотром и редактированием очереди.
  * Кнопка **«Отмена»** в статус-баре с кооперативным прерыванием процесса и очисткой временных `.part`-файлов.
* **Несколько Apple Account без окон пароля Keychain**
  * Токены сессий хранятся локально в зашифрованном AES-GCM сейфе (`~/Library/Application Support/KOFFi/Vault`) и передаются в `ipatool-rs` через изолированные файловые сессии (`IPATOOL_CREDENTIAL_STORE=file`) — **0 системных окон пароля macOS**.
  * Встроенная синхронизация истории покупок прямо из официальной страницы Apple.
* **Все способы установки `.ipa`**
  * **Оригиналы из App Store** — прямая установка без переподписи (не слетают).
  * **Свой сертификат (`.p12` + `.mobileprovision`)** — локальная подпись через вшитый `zsign` со сменой названия, Bundle ID и инжектом `.dylib`.
  * **Подпись через Apple Account (7 дней / 1 год)** — с переподписью в 1 клик, бейджем и локальными уведомлениями macOS за 2 дня до истечения срока.
  * Глобальный **Drag & Drop `.ipa`** в любое место окна, на иконку в Dock и открытие двойным кликом из Finder.
* **Мой iPhone и локальная библиотека «Скачанные»**
  * Событийный USB-монитор через **IOKit** (~0% CPU в простое, мгновенная реакция на кабель).
  * Отображение памяти iPhone, Apple ID покупки для каждого приложения, офлайн-индикатор обновлений (`↑ vX.Y`), выгрузка последней или точно установленной версии, перенос на второй iPhone и удаление приложений с устройства.
  * В «Скачанные»: поиск, сортировка (дата / размер / имя), общий объём и очистка старых дубликатов в 1 клик.
* **Понятная диагностика ошибок и безопасный дамп**
  * Ошибки `pymobiledevice3`, `zsign` и `ipatool` переводятся в конкретные подсказки на русском («Разблокируйте iPhone», «Включите Режим разработчика», «Конфликт Bundle ID», «Неверный пароль .p12» и др.).
  * Экспорт/импорт настроек и каталога в JSON без паролей, токенов и сертификатов.

---

## Установка (готовый DMG)

1. Скачайте **`KOFFi-x.x-arm64.dmg`** со страницы [Releases](https://github.com/Korenkoff/KOFFi/releases/latest).
2. Откройте образ и перетащите **KOFFi** в папку **Программы** (`/Applications`).
3. При первом запуске мастер автоматически проверит совместимость и при необходимости установит модуль подключения iPhone (`pymobiledevice3` через `uv` с проверкой SHA-256). Вшитые `ipatool` и `zsign` уже находятся внутри приложения.

> [!NOTE]
> Приложение распространяется бесплатно без платной нотаризации Apple Developer, поэтому macOS может показать предупреждение Gatekeeper («Приложение повреждено» или «Неизвестный разработчик»). Снимите атрибут карантина одной командой в Терминале:
> ```bash
> xattr -cr /Applications/KOFFi.app
> ```

---

## Требования

* **Mac на Apple Silicon** (M1 / M2 / M3 / M4)
* **macOS 14.0 Sonoma или новее**
  * На **macOS 26 Tahoe+** автоматически используется нативный **Liquid Glass**.
  * На **macOS 14–15** автоматически включается аккуратный `.ultraThinMaterial`-интерфейс.

---

## Безопасность и приватность

* **100% локально:** приложение не имеет собственного бэкенда, не собирает аналитику и общается только напрямую с серверами Apple и открытыми каталогами на GitHub.
* **Локальный AES-GCM сейф:** токены сессий Apple Account шифруются с привязкой к устройству (`HKDF<SHA256>` + `AES.GCM`) и хранятся в `~/Library/Application Support/KOFFi/Vault` с правами `0700` / `0600`.
* **Изолированные сессии `ipatool`:** при каждой операции создаётся временная изолированная папка (`0700`), которая перезаписывается нулями и удаляется сразу после завершения команды.
* **Проверка целостности:** при автоустановке `uv` проверяется контрольная сумма **SHA-256** по официальному файлу релиза; при распаковке `.ipa` действует защита от Zip-Slip.
* **Защита логов и дампов:** пароли, коды 2FA и токены автоматически маскируются в журнале событий и никогда не сохраняются в файлы дампов.

---

## Архитектура проекта

```text
KOFFi/
├── Sources/
│   ├── KOFFiCore/          # Ядро: модели, сервисы, @Observable состояние и SwiftUI-экраны
│   │   ├── Models/         # Модели данных, палитра, быстрые форматтеры
│   │   ├── Services/       # ShellEngine, KeychainVault, IconManager, USBDeviceMonitor, CatalogParser, ErrorDiagnostics
│   │   ├── State/          # AppState (+Catalog, +Accounts, +Devices, +Library, +Operations, +Backup)
│   │   └── UI/             # LiquidGlass, общие компоненты и экраны (Store, Library, Install, Device, Accounts, Settings, Setup)
│   └── KOFFiApp/           # Точка входа, AppDelegate (Finder/Dock .ipa, команды меню)
├── Tests/KOFFiTests/       # Модульные тесты XCTest (swift test)
├── Resources/              # Иконки (AppIcon.icon) и офлайн-кэш каталога
├── VERSION                 # Единый источник номера версии
├── build_app.sh            # Сборка автономного KOFFi.app со вшитыми ARM64-движками
└── build_dmg.sh            # Упаковка релизного DMG в dist/
```

---

## Сборка из исходников

Установите Xcode Command Line Tools (`xcode-select --install`) и ARM64-зависимости (для вшивания в автономный бандл):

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

---

## Благодарности и лицензия

Основано на открытых проектах: [`ipatool-rs`](https://github.com/kosthi/ipatool-rs), [`zsign`](https://github.com/zhlynn/zsign), [`pymobiledevice3`](https://github.com/doronz88/pymobiledevice3), открытом каталоге приложений и `IPA_Downloader`.

Распространяется под лицензией **[MIT](LICENSE)**.
