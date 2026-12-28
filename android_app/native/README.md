<p align="center"><a href="../../README.md"><img src="../../python_backend/miniapp/timora-install-icon.png" width="60" height="60" alt="Timora"></a></p>
<h1 align="center">Timora для Android</h1>
<p align="center">Нативный клиент на Kotlin и Jetpack Compose.</p>
<p align="center"><a href="../../docs/showcase/images/android-schedule.png"><img src="../../docs/showcase/images/android-schedule.png" width="225" alt="Расписание занятий Timora для Android"></a></p>
<p align="center"><a href="../../README.md">Все компоненты</a> · <a href="../../docs/README.md">Документация</a> · <a href="../../docs/SELF_HOSTING.md">Развёртывание</a> · <a href="../../docs/API.md">API</a></p>

## Код и запуск

Клиент на Kotlin и Jetpack Compose. [Экраны](app/src/main/kotlin/com/timora/nativeapp/ui/), [сеть и данные](app/src/main/kotlin/com/timora/nativeapp/data/), [юнит-тесты](app/src/test/) и [тесты на устройстве](app/src/androidTest/).

Откройте `android_app/native` в Android Studio. Установите Android SDK 36 и выберите JDK 17 для Gradle. Запустите команды из этого каталога. Для `connectedDebugAndroidTest` подключите телефон или запустите эмулятор.

```sh
./gradlew :app:assembleDebug :app:testDebugUnitTest
./gradlew :app:connectedDebugAndroidTest
```

Для отладочной сборки со своим сервером передайте `-PtimoraApiBase=https://timora.example.org`. Для независимого релиза укажите адреса в [настройках сборки](app/build.gradle.kts), задайте свой `applicationId` и настройте подпись. Для обновления уже установленного приложения подпись и `applicationId` должны совпадать, а `versionCode` должен расти. Храните `keystore.properties` и ключ подписи вне Git.

Проверка обновлений читает `downloads/latest.json`. Файл содержит версию, HTTPS-путь к APK, размер и SHA-256. [Код обновления](app/src/main/kotlin/com/timora/nativeapp/data/AppUpdate.kt).
