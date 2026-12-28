<p align="center"><a href="../../README.md"><img src="../../python_backend/miniapp/timora-install-icon.png" width="60" height="60" alt="Timora"></a></p>
<h1 align="center">Timora для iPhone и iPad</h1>
<p align="center">SwiftUI, расписание, учебные разделы и виджеты.</p>
<p align="center"><a href="../../docs/showcase/images/iphone-study.png"><img src="../../docs/showcase/images/iphone-study.png" width="180" alt="Экран «Учёба» на iPhone"></a> &nbsp; <a href="../../docs/showcase/images/ipad-home.png"><img src="../../docs/showcase/images/ipad-home.png" width="294" alt="Двухколоночная главная Timora на iPad"></a></p>
<p align="center"><a href="../../README.md">Все компоненты</a> · <a href="../../docs/README.md">Документация</a> · <a href="../../docs/SELF_HOSTING.md">Развёртывание</a> · <a href="../../docs/API.md">API</a></p>

## Код и запуск

Клиент на SwiftUI. [Вход и вкладки](Sources/App/RootView.swift), [состояние приложения](Sources/Core/Store/AppStore.swift), [API](Sources/Core/Networking/NativeAPI.swift), [виджеты](Widget/) и [тесты](Tests/).

Откройте `UniqIOS.xcodeproj` в Xcode, выберите схему `UniqIOS` и симулятор. Проект фиксирует версию SwiftMath. При изменении состава файлов проект можно пересоздать из [project.yml](project.yml) командой `xcodegen generate`. Выполняйте команды из `iOS/UniqIOS`. Если указанной модели нет, выберите установленный симулятор из вывода `-showdestinations`.

```sh
xcodebuild -project UniqIOS.xcodeproj -scheme UniqIOS -showdestinations
xcodebuild -project UniqIOS.xcodeproj -scheme UniqIOS \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro' CODE_SIGN_IDENTITY=- test
```

Для собственного сервера задайте `SIBUTKI_NATIVE_API_BASE` в окружении схемы Run. Укажите HTTPS-адрес. Перед сборкой для физического устройства задайте свою команду подписи, идентификаторы приложения и виджета, App Group и разрешённые домены. Подключение Apple, VK ID и APNs зависит от настроек этих учётных записей. Секреты остаются на сервере.
