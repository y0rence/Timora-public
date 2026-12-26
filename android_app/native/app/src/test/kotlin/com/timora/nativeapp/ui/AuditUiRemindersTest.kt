package com.timora.nativeapp.ui

import android.os.Bundle
import com.timora.nativeapp.MainActivity
import com.timora.nativeapp.data.Lesson
import com.timora.nativeapp.data.ScheduleKey
import com.timora.nativeapp.data.ScheduleRepository
import com.timora.nativeapp.data.SecretStore
import com.timora.nativeapp.data.TimoraZone
import com.timora.nativeapp.data.UiSettings
import com.timora.nativeapp.i18n.AppLanguage
import com.timora.nativeapp.i18n.Dictionary
import com.timora.nativeapp.i18n.Tr
import com.timora.nativeapp.reminders.CalendarSync
import com.timora.nativeapp.reminders.LessonReminders
import com.timora.nativeapp.reminders.RetakeReminders
import com.timora.nativeapp.reminders.ScheduleWatch
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.json.JSONArray
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.TimeZone

/**
 * Аудит AND-2 (UI, напоминания): ключи списков, пояса времени, приёмник загрузки, кэш переводов, коды будильников,
 * глубокие ссылки. Plain JUnit + фейки, как соседние тесты; рабочая папка — `app/`.
 */
class AuditUiRemindersTest {
    /** Пояс процесса на время теста — его ставит само приложение (TimoraZone.apply); после теста возвращаем прежний. */
    private fun inZone(id: String, block: () -> Unit) {
        val original = TimeZone.getDefault()
        try { TimoraZone.apply(null, id); block() } finally { TimeZone.setDefault(original) }
    }

    // AND-2-01: две пары дня с одинаковой подписью (совпадают начало, конец, предмет, аудитория и преподаватели; тип
    // в подписи не участвует, а полностью одинаковые строки приходят при сбое парсера сайта вуза) получали один ключ
    // LazyColumn — «Главная» и «Расписание» падали с «Key was already used» при каждой отрисовке дня.
    @Test fun duplicateSignaturesGetDistinctRowKeys() {
        val lecture = Lesson("09:50", "11:25", "Математика", "Лекция", room = "а.210")
        val practice = Lesson("09:50", "11:25", "Математика", "Практика", room = "а.210")
        assertEquals("предусловие: подписи пар, различающихся только типом, совпадают", lecture.signature, practice.signature)
        val day = listOf(lecture, practice, lecture.copy(), Lesson("13:40", "15:15", "Физика", "Лекция", room = "а.101"), lecture)
        val keys = day.mapIndexed(::lessonRowKey) + day.mapIndexed(::windowRowKey)
        assertEquals("у каждой строки пары и каждого окна свой ключ", day.size * 2, keys.toSet().size)
        // Ключ одной и той же строки не меняется между перерисовками (иначе Compose теряет состояние строки).
        assertEquals(day.mapIndexed(::lessonRowKey), day.mapIndexed(::lessonRowKey))
        // Оба экрана ключают строки через общую функцию, а не подписью пары.
        for (file in listOf("HomeScreens.kt", "ScheduleScreens.kt")) {
            val source = File("src/main/kotlin/com/timora/nativeapp/ui/$file").readText()
            assertTrue("$file: строки списка ключаются lessonRowKey", source.contains("lessonRowKey(index, lesson)"))
            assertTrue("$file: подпись пары больше не служит ключом строки", !source.contains("\"l\" + lesson.signature"))
        }
    }

    // AND-2-02: напоминания о парах и пересдачах, события календаря и фоновая проверка расписания считали время по
    // жёсткому Новосибирску, хотя процесс работает в поясе выбранного вуза (TimoraZone): у УрФУ уведомление
    // «Через 15 минут · 09:50» приходило в 07:35 по местному времени, а в 22:00–24:00 фоновая проверка начинала
    // диапазон с завтрашнего дня и не освежала кэш текущего.
    @Test fun lessonReminderFiresAtLocalTimeOfTheInstitution() = inZone("Asia/Yekaterinburg") {
        val at = LessonReminders.fireTime(LocalDate.of(2026, 9, 28), Lesson("09:50", "11:25", "Математика"), 15)!!
        assertEquals(Instant.parse("2026-09-28T04:35:00Z"), at.toInstant()) // 09:35 по Екатеринбургу
        assertEquals(ZoneId.of("Asia/Yekaterinburg"), at.zone)
    }

    @Test fun retakeRemindersFireAtLocalTimeOfTheInstitution() = inZone("Asia/Yekaterinburg") {
        val (evening, soon) = RetakeReminders.alarmTimes(LocalDate.of(2026, 12, 18), "10:00")
        assertEquals(Instant.parse("2026-12-17T13:00:00Z"), evening.toInstant()) // накануне в 18:00
        assertEquals(Instant.parse("2026-12-18T03:00:00Z"), soon!!.toInstant()) // за два часа до 10:00
        val (onlyEvening, noSoon) = RetakeReminders.alarmTimes(LocalDate.of(2026, 12, 18), "")
        assertEquals(Instant.parse("2026-12-17T13:00:00Z"), onlyEvening.toInstant()); assertNull(noSoon)
    }

    @Test fun calendarEventsStandAtLocalTimeOfTheInstitution() = inZone("Asia/Yekaterinburg") {
        val window = CalendarSync.eventWindow(LocalDate.of(2026, 9, 28), Lesson("09:50", "11:25", "Математика"))!!
        assertEquals(Instant.parse("2026-09-28T04:50:00Z").toEpochMilli(), window.first)
        assertEquals(Instant.parse("2026-09-28T06:25:00Z").toEpochMilli(), window.second)
        assertNull(CalendarSync.eventWindow(LocalDate.of(2026, 9, 28), Lesson("11:25", "09:50", "Математика")))
    }

    @Test fun backgroundCheckTakesTodayFromTheInstitutionZone() = inZone("Asia/Yekaterinburg") {
        // 17:30 UTC — это 22:30 17.12 по Екатеринбургу, но уже 00:30 18.12 по Новосибирску.
        val at = Instant.parse("2026-12-17T17:30:00Z")
        assertEquals(LocalDate.of(2026, 12, 17), ScheduleWatch.watchDay(at))
        assertEquals(LocalDate.of(2026, 12, 17), ScheduleWatch.watchDay(Instant.parse("2026-12-17T02:30:00Z"))) // 07:30 утра
        assertEquals("2026-12-17T22:30", nskStampNow(at))
    }

    /** Кэш расписания и настройки — как их оставило приложение в защищённом хранилище. */
    private class BootStore : SecretStore {
        val data = mutableMapOf<String, String>()
        override fun get(name: String) = data[name]
        override fun put(name: String, value: String) { data[name] = value }
        override fun remove(name: String) { data.remove(name) }
        override fun clear() { data.clear() }
    }

    private fun cachedDay(vararg lessons: Lesson) = JSONArray(lessons.map(Lesson::toJson)).toString()

    // AND-2-03: после перезагрузки телефона все будильники AlarmManager стираются, а переписывались они только при
    // открытии приложения или очередном прогоне фоновой задачи (до трёх часов). Разрешение RECEIVE_BOOT_COMPLETED
    // заявлено «для переживания перезагрузки», но приёмника BOOT_COMPLETED в манифесте не было.
    @Test fun manifestRegistersBootReceiver() {
        val manifest = File("src/main/AndroidManifest.xml").readText().replace(Regex("<receiver\\b[^>]*/>"), "")
        val boot = Regex("<receiver\\b[\\s\\S]*?</receiver>").findAll(manifest).map { it.value }.filter { "android.intent.action.BOOT_COMPLETED" in it }.toList()
        assertTrue("в манифесте нет приёмника с BOOT_COMPLETED", boot.isNotEmpty())
        assertTrue("BOOT_COMPLETED присылает система — приёмник закрыт для других приложений", boot.all { "android:exported=\"false\"" in it })
        // Приёмник — реальный класс пакета reminders и слушает только загрузку телефона.
        assertTrue(boot.single().contains("android:name=\".reminders.BootReceiver\""))
        val receiver = File("src/main/kotlin/com/timora/nativeapp/reminders/ScheduleWatch.kt").readText()
        assertTrue("приёмник возвращает напоминания и тикер виджета", receiver.contains("ScheduleWatch.restoreAfterBoot(") && receiver.contains("WidgetTicker.schedule(context)"))
    }

    @Test fun bootRestoresLessonRemindersFromCacheWithoutNetwork() = runBlocking {
        val today = LocalDate.of(2026, 12, 20)
        val store = BootStore()
        store.put("group", "ИП-514"); store.put("institution", "sibsutis")
        store.put("settings", UiSettings(reminders = true, reminderMinutes = 10).toJson().toString())
        val maths = Lesson("09:50", "11:25", "Математика", "Лекция", room = "а.210")
        store.put(ScheduleKey("sibsutis", "ИП-514", today).storageKey, cachedDay(maths, Lesson("13:40", "15:15", "Физика")))
        store.put(ScheduleKey("sibsutis", "ИП-514", today.plusDays(1)).storageKey, cachedDay(Lesson("10:05", "11:40", "Программирование")))
        var fetches = 0
        val scheduled = mutableListOf<Lesson>(); var lead = 0; var enabled: Boolean? = null; var ticks = 0
        val restored = ScheduleWatch.restoreAfterBoot(store, ScheduleRepository(this, store, fetch = { fetches++; emptyList() }), today,
            reschedule = { day, tomorrow, minutes, on -> scheduled += day + tomorrow; lead = minutes; enabled = on; day.size + tomorrow.size },
            widgets = { ticks++ })
        assertEquals(listOf("Математика", "Физика", "Программирование"), scheduled.map { it.name })
        assertEquals(10, lead); assertEquals(true, enabled); assertEquals(3, restored)
        assertEquals("тикер виджета перепрошит", 1, ticks)
        assertEquals("без сети: берётся только кэш", 0, fetches)
    }

    @Test fun bootWithoutSignedInStudentSchedulesNothing() = runBlocking {
        val today = LocalDate.of(2026, 12, 20)
        val store = BootStore()
        store.put("settings", UiSettings(reminders = true).toJson().toString())
        store.put(ScheduleKey("sibsutis", "ИП-514", today).storageKey, cachedDay(Lesson("09:50", "11:25", "Математика")))
        var scheduled = 0
        val restored = ScheduleWatch.restoreAfterBoot(store, ScheduleRepository(this, store, fetch = { emptyList() }), today,
            reschedule = { day, _, _, _ -> scheduled += day.size; 0 }, widgets = {})
        assertEquals(0, restored); assertEquals(0, scheduled)
    }

    private fun dictionary(code: String) = Dictionary.parse(code, File("src/main/assets/i18n/$code.json").readText(Charsets.UTF_8))

    /** После теста переводов — исходное состояние Tr, как в TrTest. */
    @After fun resetTranslations() { Tr.remote = null; Tr.use(AppLanguage.RU, Dictionary.RUSSIAN) }

    // AND-2-05: названия предметов, которых нет в словаре, приходят с сервера с задержкой. Если язык сменили, пока
    // ответ шёл, перевод СТАРОГО языка попадал в общую память и показывался в новом интерфейсе (английское название
    // в китайском), а очередь продолжала запросы со старым кодом языка — нового перевода не приходило.
    @Test fun subjectAnswerOfPreviousLanguageIsNotShownAfterLanguageSwitch() = runBlocking {
        val subject = "Пчеловодство заполярья" // придуманный предмет, которого нет в словарях
        val inFlight = CompletableDeferred<Unit>()
        val release = CompletableDeferred<Unit>()
        Tr.remote = { code, _ ->
            // Английский ответ задерживается в сети и приходит уже после смены языка.
            if (code == "en") { inFlight.complete(Unit); release.await() }
            mapOf(subject to if (code == "en") "Polar Beekeeping" else "极地养蜂")
        }
        Tr.use(AppLanguage.of("en")!!, dictionary("en"))
        assertEquals("перевода ещё нет — предмет исходным текстом", subject, Tr.subject(subject))
        withTimeout(5_000) { inFlight.await() } // запрос уже ушёл на сервер
        Tr.use(AppLanguage.of("zh")!!, dictionary("zh")) // человек сменил язык в настройках
        release.complete(Unit) // ...и только потом пришёл английский ответ
        var shown = ""
        val deadline = System.currentTimeMillis() + 5_000
        while (System.currentTimeMillis() < deadline) {
            shown = Tr.subject(subject)
            if (shown == "极地养蜂") break
            delay(50)
        }
        assertEquals("в китайском интерфейсе — китайский перевод, а не ответ прошлого языка", "极地养蜂", shown)
    }

    /** Ключ пересдачи, как его строит сервер (retakes.retake_key): sha256 от «группа|сессия|предмет|…», 16 hex-символов. */
    private fun serverKey(i: Int): String {
        val raw = "ип-514|осенняя сессия 2026/2027|математика ($i)|зачет|доцент петров п. п.|кафедра высшей математики|осень"
        return java.security.MessageDigest.getInstance("SHA-256").digest(raw.toByteArray(Charsets.UTF_8)).take(8).joinToString("") { "%02x".format(it) }
    }

    // AND-2-06: код будильника пересдачи — младшие 14 бит hashCode ключа (16384 варианта), а Intent будильника нёс
    // только компонент. У двух пересдач с совпавшим кодом будильники сливались: вторая затирала первую
    // (FLAG_UPDATE_CURRENT), а cancel() одной снимал чужие — студент молча терял напоминание.
    @Test fun retakesWithTheSameAlarmCodeKeepSeparateAlarms() {
        // Ищем две пересдачи, у которых код будильника совпал (в списке на 30 пересдач это ≈2,7 %).
        val byCode = HashMap<Int, String>()
        var pair: Pair<String, String>? = null
        for (i in 0 until 100_000) {
            val key = serverKey(i)
            val other = byCode.put(RetakeReminders.code(key, false), key)
            if (other != null) { pair = other to key; break }
        }
        val (first, second) = requireNotNull(pair) { "среди 100 000 ключей не нашлось пары с одним кодом" }
        assertEquals("предусловие: коды будильников совпали", RetakeReminders.alarm(first, false).code, RetakeReminders.alarm(second, false).code)
        assertNotEquals("у пересдач с одним кодом — разные будильники", RetakeReminders.alarm(first, false), RetakeReminders.alarm(second, false))
        assertNotEquals("накануне и за два часа — разные будильники", RetakeReminders.alarm(first, false), RetakeReminders.alarm(first, true))
        assertEquals("снятие находит тот же будильник, что поставлен", RetakeReminders.alarm(first, true), RetakeReminders.alarm(first, true))
        val keys = (0 until 2_000).map(::serverKey)
        assertEquals("у двух тысяч пересдач нет общего будильника", keys.size * 2, keys.flatMap { listOf(RetakeReminders.alarm(it, false), RetakeReminders.alarm(it, true)) }.toSet().size)
        // Постановка и снятие берут один и тот же опознанный Intent.
        val source = File("src/main/kotlin/com/timora/nativeapp/reminders/RetakeReminders.kt").readText()
        assertEquals(2, Regex("PendingIntent\\.getBroadcast\\(context, id\\.code, alarmIntent\\(context, id\\)").findAll(source).count())
    }

    // AND-2-07: глубокая ссылка (timora://map или timora://schedule из виджета) срабатывала заново при каждом
    // пересоздании Activity — смена темы или языка телефона, split-screen: onCreate безусловно читал тот же intent
    // и снова уводил человека с текущего экрана, а маршрут ложился в стек второй раз. Колбэки входа в том же onCreate
    // уже ограничены условием savedInstanceState == null.
    @Test fun deepLinkIsHandledOnlyOnFirstLaunch() {
        assertTrue("первый запуск по ссылке ведёт на её маршрут", MainActivity.shouldHandleRoute(null))
        assertFalse("после пересоздания Activity ссылка не срабатывает снова", MainActivity.shouldHandleRoute(Bundle()))
        val source = File("src/main/kotlin/com/timora/nativeapp/MainActivity.kt").readText()
        assertTrue("onCreate обрабатывает маршрут по решению shouldHandleRoute", source.contains("if (shouldHandleRoute(savedInstanceState)) handleRoute(intent)"))
    }
}
