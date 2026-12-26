# Timora для Android

Клиент на Kotlin и Jetpack Compose. [Экраны](app/src/main/kotlin/com/timora/nativeapp/ui/), [сеть и данные](app/src/main/kotlin/com/timora/nativeapp/data/), [юнит-тесты](app/src/test/) и [тесты на устройстве](app/src/androidTest/).

Откройте этот каталог в Android Studio. Установите Android SDK 36. Используйте Gradle Wrapper из репозитория.

```sh
./gradlew :app:assembleDebug :app:testDebugUnitTest
./gradlew :app:connectedDebugAndroidTest
```

Для собственного сервера задайте адреса в [Network.kt](app/src/main/kotlin/com/timora/nativeapp/data/Network.kt). Перед созданием независимого релиза измените `applicationId` и настройте свою подпись. Для обновления уже установленного приложения подпись и `applicationId` должны совпадать, а `versionCode` должен расти. Храните `keystore.properties` и ключ подписи вне Git.

Проверка обновлений читает `downloads/latest.json`. Файл содержит версию, HTTPS-путь к APK, размер и SHA-256. [Код обновления](app/src/main/kotlin/com/timora/nativeapp/data/AppUpdate.kt).
