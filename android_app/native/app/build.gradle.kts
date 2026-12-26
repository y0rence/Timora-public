import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

// Ключ релиза — тот же, что у прежней сборки com.timora.timora, поэтому новый APK
// ставится поверх старого как обновление. Файл с паролями лежит вне git (.gitignore).
val signingProperties = Properties().apply {
    rootProject.file("keystore.properties").takeIf { it.exists() }?.inputStream()?.use(::load)
}

android {
    namespace = "com.timora.nativeapp"
    compileSdk = 36
    defaultConfig {
        applicationId = "com.timora.timora"
        minSdk = 23
        targetSdk = 36
        versionCode = 22
        versionName = "1.9.2"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        // Как в iOS: основной адрес mytimora.ru, при обрыве — тот же сервер через DuckDNS.
        buildConfigField("String", "API_BASE", "\"https://mytimora.ru\"")
        buildConfigField("String", "API_FALLBACK", "\"https://timoratable.duckdns.org\"")
        // Новосибирск: ближе для студентов из России. Адрес выбирается, только если /health отвечает как Timora
        // (сейчас там проксируется лишь сайт — до включения API приложение его просто не выберет).
        buildConfigField("String", "API_NSK", "\"https://ru.mytimora.ru\"")
        buildConfigField("String", "API_NL_ALIAS", "\"https://ios.timoraspace.dev\"")
        // Обход для VPN, которые режут основные IP Timora (аудит 14.11.2026); берётся, только если ответил на /health.
        buildConfigField("String", "API_EDGE", "\"https://edge.timoraspace.dev\"")
        // Приложение VK ID (то же, что у iOS и мини-аппа) — не секрет; схема возврата vk<ID>:// в манифесте.
        buildConfigField("String", "VK_APP_ID", "\"54758038\"")
        manifestPlaceholders["vkScheme"] = "vk54758038"
    }
    signingConfigs {
        if (signingProperties.getProperty("storeFile") != null) create("release") {
            storeFile = file(signingProperties.getProperty("storeFile"))
            storePassword = signingProperties.getProperty("storePassword")
            keyAlias = signingProperties.getProperty("keyAlias")
            keyPassword = signingProperties.getProperty("keyPassword")
        }
    }
    buildTypes {
        debug {
            applicationIdSuffix = ".native"
            // Проверка в эмуляторе через SSH-туннель к бэкенду: -PtimoraApiBase=http://10.0.2.2:18090
            (project.findProperty("timoraApiBase") as String?)?.takeIf(String::isNotBlank)?.let {
                buildConfigField("String", "API_BASE", "\"$it\"")
                buildConfigField("String", "API_FALLBACK", "\"$it\"")
                buildConfigField("String", "API_NSK", "\"\"")
            }
        }
        release {
            // Без ключа релиз не собираем вовсе: APK, подписанный отладочным ключом, не обновит установленное приложение.
            signingConfig = signingConfigs.findByName("release")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
    buildFeatures { compose = true; buildConfig = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }
    testOptions { unitTests.isReturnDefaultValues = true }
}

dependencies {
    // Compose 1.12 requires API 37; this port intentionally builds with the installed API 36 SDK.
    val composeBom = platform("androidx.compose:compose-bom:2026.06.01")
    implementation(composeBom)
    androidTestImplementation(composeBom)
    implementation("androidx.activity:activity-compose:1.13.0")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.10.0")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.10.0")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended:1.7.8")
    implementation("androidx.compose.ui:ui-tooling-preview")
    debugImplementation("androidx.compose.ui:ui-tooling")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.10.2")
    testImplementation("com.squareup.okhttp3:mockwebserver:4.12.0")
    androidTestImplementation("androidx.test.ext:junit:1.3.0")
    // Android 16 removed the reflective InputManager API used by older Espresso.
    androidTestImplementation("androidx.test.espresso:espresso-core:3.7.0")
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
}
