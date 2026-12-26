package com.timora.nativeapp.i18n

import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Экраны должны рисовать текст через ui/I18nText.kt (Text и Icon с переводом). Явный импорт material3.Text/Icon
 * сильнее функций своего пакета, и экран молча остаётся русским (так было с таблицами, друзьями и режимом
 * преподавателя до 15.11.2026).
 */
class TranslatedTextImportsTest {
    @Test fun `no screen imports material3 Text or Icon directly`() {
        val offenders = File("src/main/kotlin/com/timora/nativeapp/ui").walkTopDown()
            .filter { it.isFile && it.extension == "kt" && it.name != "I18nText.kt" }
            .filter { file -> file.readLines().any { it.trim() == "import androidx.compose.material3.Text" || it.trim() == "import androidx.compose.material3.Icon" } }
            .map { it.name }.toList()
        assertTrue("material3.Text/Icon imported directly in: $offenders", offenders.isEmpty())
    }
}
