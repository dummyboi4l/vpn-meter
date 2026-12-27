# Сборка VPN Meter

Исходники разделены по платформам. Проект Windows использует Rust, tao, tray-icon и wry. HTML, CSS, JavaScript и иконки входят в исполняемый файл. Версия для macOS сохраняет SwiftUI, AppKit и WidgetKit.

## Windows x64

Понадобятся Rust stable с целью x86_64-pc-windows-msvc, Visual Studio Build Tools с компонентами C++ и Windows SDK, а также WebView2 Runtime.

```powershell
Set-Location windows
cargo test --locked
cargo test --locked --features diagnostics
cargo build --release --locked
$process = Start-Process .\target\release\vpn-meter.exe -ArgumentList '--smoke-test' -PassThru -Wait
$process.ExitCode
```

Код возврата 0 означает, что приложение создало значок в трее и WebView2 отрисовал четыре вкладки и два компактных вида. Обычный запуск выполняется без аргументов. В режиме проверки сетевые тесты не запускаются.

### Проверки интерфейса Windows

Из корня репозитория запустите девять локальных сценариев. Для них нужны Node.js и jsdom. Скрипты имитируют обмен событиями между WebView2 и Rust.

```powershell
npm install --prefix .\checks --no-save --no-package-lock jsdom@26.1.0
foreach ($file in Get-ChildItem .\checks\*.cjs) {
    node $file.FullName
    if ($LASTEXITCODE -ne 0) { throw $file.Name }
}
```

### Сборка для распространения

Выпуск 2.2.1 для Windows собран под `x86_64-pc-windows-msvc` с `-C target-feature=+crt-static` и `--release --locked --no-default-features`. Для такой сборки нужен WebView2 Runtime. Диагностический журнал JSONL включается только флагом `--features diagnostics`. Не используйте его для публичной поставки.

## macOS 26 · Apple Silicon

Нужны Xcode с SDK macOS 26 или новее и XcodeGen. Выполните из корня репозитория.

```sh
macos/test.sh
tools/package-mac.sh
```

Публичный вариант в `dist/VPN-Meter-macOS-arm64.zip` подписан ad hoc. Исполняемый файл очищен от локальных отладочных путей. Расширение WidgetKit в этот архив не включается.

Для локальной сборки с виджетом запустите `macos/sign.sh` с доступным сертификатом Apple Development. Приложение и расширение должны иметь одну группу App Group и согласованную подпись. Не публикуйте персональную сборку.

### Установочный образ

Для создания DMG необходим Python с пакетом dmgbuild. Команды выполняются из корня репозитория после создания ZIP.

```sh
python3 -m venv build/dmg-env
build/dmg-env/bin/python -m pip install dmgbuild==1.6.5
ditto -x -k dist/VPN-Meter-macOS-arm64.zip build/installer
build/dmg-env/bin/python -m dmgbuild -s tools/dmg.py -D "app=$PWD/build/installer/VPN Meter.app" "VPN Meter" dist/VPN-Meter-macOS-arm64.dmg
hdiutil verify dist/VPN-Meter-macOS-arm64.dmg
```

## Механизм обновлений

Приложение запрашивает `updates.json` последнего релиза на GitHub. Записи для windows-x64 и macos-arm64 проверяются отдельно. Ed25519 связывает формат записи, платформу, версию, размер и SHA-256. Перед применением обновления клиент сверяет содержимое файла. Для Windows загружается EXE, для macOS — ZIP. Образ DMG предназначен для первой установки.

Ключ проверки хранится в `updates/public.txt` и в `macos/Updates.swift`. В репозитории нет закрытого ключа издателя. Подпись метаданных обновления и подпись издателя операционной системой выполняют разные задачи. Для собственного ответвления используйте свои ключи и собственный адрес релизов на обеих платформах.
