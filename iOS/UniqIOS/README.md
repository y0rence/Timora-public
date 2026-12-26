# Timora для iPhone и iPad

Клиент на SwiftUI. [Вход и вкладки](Sources/App/RootView.swift), [состояние приложения](Sources/Core/Store/AppStore.swift), [API](Sources/Core/Networking/NativeAPI.swift), [виджеты](Widget/) и [тесты](Tests/).

Откройте `UniqIOS.xcodeproj` в Xcode, выберите схему `UniqIOS` и симулятор. Проект фиксирует версию SwiftMath. При изменении состава файлов проект можно пересоздать из [project.yml](project.yml) командой `xcodegen generate`.

```sh
xcodebuild -project UniqIOS.xcodeproj -scheme UniqIOS -showdestinations
xcodebuild -project UniqIOS.xcodeproj -scheme UniqIOS \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro' CODE_SIGN_IDENTITY=- test
```

Для собственного сервера задайте `SIBUTKI_NATIVE_API_BASE` в окружении схемы Run. Укажите HTTPS-адрес. Перед сборкой для физического устройства задайте свою команду подписи, идентификаторы приложения и виджета, App Group и разрешённые домены. Подключение Apple, VK ID и APNs зависит от настроек этих учётных записей. Секреты остаются на сервере.
