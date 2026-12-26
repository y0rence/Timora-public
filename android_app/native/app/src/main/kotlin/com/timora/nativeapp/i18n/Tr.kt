package com.timora.nativeapp.i18n

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.util.Locale

/** Языки интерфейса: русский — исходный, остальные — по словарям из assets/i18n (их собирает tools/android_i18n.py). */
enum class AppLanguage(val code: String, val title: String, val locale: Locale) {
    RU("ru", "Русский", Locale("ru", "RU")),
    EN("en", "English", Locale("en", "GB")),
    KK("kk", "Қазақша", Locale("kk", "KZ")),
    BE("be", "Беларуская", Locale("be", "BY")),
    HI("hi", "हिन्दी", Locale("hi", "IN")),
    ZH("zh", "中文", Locale("zh", "CN"));

    companion object {
        fun of(code: String?) = entries.firstOrNull { it.code == code }

        /** Язык телефона, если он среди наших; иначе русский. */
        fun fromSystem(locale: Locale = Locale.getDefault()) = of(locale.language) ?: RU
    }
}

/** Один шаблон словаря: «через {} мин» → регулярка с группами и перевод со вставками {1}, {2}|p, {3}|r. */
internal class Template(val regex: Regex, val target: String, val weight: Int)

/** Готовый словарь одного языка. Пустой для русского. */
class Dictionary internal constructor(
    val lang: String,
    private val exact: Map<String, String>,
    private val templates: List<Template>,
    private val translit: Translit,
) {
    private val cache = HashMap<String, String?>()

    fun exact(text: String): String? = exact[text]

    fun person(text: String) = translit.person(text)
    fun room(text: String) = translit.room(text)
    fun looksLikePerson(text: String) = translit.looksLikePerson(text)

    /** Точное совпадение или шаблон; null — слов нет в словаре. */
    fun lookup(core: String): String? {
        exact[core]?.let { return it }
        synchronized(cache) { if (cache.containsKey(core)) return cache[core] }
        var result: String? = null
        for (template in templates) {
            val match = template.regex.matchEntire(core) ?: continue
            // Вставка — одно значение (число, имя), а не несколько склеенных фраз: иначе «ИБ · 3 курс» по шаблону
            // «{} курс» становилось «Year ИБ · 3». Такую строку переводим по частям (bySentence).
            if (" · " !in template.target && match.groupValues.drop(1).any { " · " in it }) continue
            result = SLOT.replace(template.target) { slot ->
                val index = slot.groupValues[1].toInt()
                val value = match.groups[index]?.value.orEmpty()
                // Вставку переводим тем же словарём целиком: не только точным совпадением, но и шаблоном («2 ч 20 мин»).
                val inner = exact[value.trim()] ?: value.trim().takeIf { it.isNotEmpty() && it != core }?.let { lookup(it) }
                when {
                    slot.groupValues[2] == "p" && inner == null -> translit.person(value)   // «студент» до загрузки профиля — слово, не имя
                    slot.groupValues[2] == "r" && inner == null -> translit.room(value)
                    inner != null -> value.replace(value.trim(), inner)
                    else -> value
                }
            }
            break
        }
        synchronized(cache) {
            if (cache.size > 6000) cache.clear()
            cache[core] = result
        }
        return result
    }

    companion object {
        private val SLOT = Regex("\\{(\\d)(?:\\|([pr]))?\\}")
        val RUSSIAN = Dictionary("ru", emptyMap(), emptyList(), Translit("ru", NameTables.EMPTY))

        fun parse(lang: String, json: String): Dictionary {
            val root = JSONObject(json)
            val exactJson = root.optJSONObject("exact") ?: JSONObject()
            val exact = HashMap<String, String>(exactJson.length() * 2)
            for (key in exactJson.keys()) exact[key] = exactJson.optString(key)
            val list = ArrayList<Template>()
            val templatesJson = root.optJSONArray("templates")
            if (templatesJson != null) for (i in 0 until templatesJson.length()) {
                val pair = templatesJson.optJSONArray(i) ?: continue
                compile(pair.optString(0), pair.optString(1))?.let(list::add)
            }
            // Самые «буквальные» шаблоны первыми: «через {} мин» раньше, чем «через {} {}».
            list.sortByDescending { it.weight }
            return Dictionary(lang, exact, list, Translit(lang, NameTables.from(root.optJSONObject("names"))))
        }

        internal fun compile(source: String, target: String): Template? = runCatching {
            if (source.startsWith("re:")) return@runCatching Template(Regex(source.substring(3)), target, source.length)
            val parts = source.split("{}")
            val pattern = parts.joinToString("(.+?)", prefix = "^", postfix = "$") { Regex.escape(it) }
            Template(Regex(pattern), target, parts.sumOf { it.length })
        }.getOrNull()
    }
}

/**
 * Перевод интерфейса, как в мини-аппе: ключ — русский текст, перевод — по словарю языка.
 * Текст на экране часто склеен из нескольких фраз («Нет сети · показано сохранённое расписание»),
 * поэтому, если целиком его в словаре нет, переводим по предложениям и склеиваем обратно.
 * ФИО узнаются сами и пишутся буквами языка; названия предметов приходят с сервера (см. [subject]).
 */
object Tr {
    private const val PREFS = "timora_i18n"
    private const val KEY_CHOICE = "lang"
    private const val KEY_SUBJECTS = "subjects."
    private val CYR = Regex("[А-Яа-яЁё]")
    private val COUNTED = Regex("^(-?\\d+)\\s+(\\S[^\\d]*)$")
    private val SPLIT = Regex("(?<=[.!?…])\\s+|\\n+| · ")

    /** Состояние читают при отрисовке, поэтому смена языка перерисовывает экран сама. */
    var language by mutableStateOf(AppLanguage.RU); private set
    private var generation by mutableIntStateOf(0)

    @Volatile private var dictionary: Dictionary = Dictionary.RUSSIAN
    @Volatile private var loaded: String? = null
    private val subjects = HashMap<String, String>()
    private val asked = HashMap<String, Pair<Int, Long>>()
    private val queue = ArrayList<String>()
    private var flushJob: Job? = null
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var appContext: Context? = null

    /** Присылает названия предметов с сервера; задаёт приложение (там сеть и адрес сервера). */
    @Volatile var remote: (suspend (lang: String, texts: List<String>) -> Map<String, String>)? = null

    val locale: Locale get() = language.locale

    /** Выбор в настройках: "" — как на телефоне. */
    fun savedChoice(context: Context): String =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY_CHOICE, "").orEmpty()

    /** Вызвать до показа экрана (MainActivity.onCreate), в виджетах и уведомлениях — перед сборкой текста. */
    fun init(context: Context) {
        val app = context.applicationContext
        if (appContext == null) appContext = app
        val target = AppLanguage.of(savedChoice(app)) ?: AppLanguage.fromSystem()
        if (loaded == target.code && (target == AppLanguage.RU || dictionary !== Dictionary.RUSSIAN)) return   // уже загружен
        apply(target, app)
    }

    /** Выбрать язык; пустая строка — язык телефона. */
    fun choose(context: Context, code: String) {
        val app = context.applicationContext
        appContext = app
        app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY_CHOICE, code).apply()
        apply(AppLanguage.of(code) ?: AppLanguage.fromSystem(), app)
    }

    private fun apply(target: AppLanguage, context: Context) {
        val loaded = if (target == AppLanguage.RU) Dictionary.RUSSIAN else load(context, target.code)
        dictionary = loaded
        this.loaded = target.code
        loadSubjects(context, target.code)
        forgetAsked()
        language = if (loaded === Dictionary.RUSSIAN) AppLanguage.RU else target
        generation++
    }

    private fun load(context: Context, code: String): Dictionary = runCatching {
        val text = context.assets.open("i18n/$code.json").bufferedReader(Charsets.UTF_8).use { it.readText() }
        Dictionary.parse(code, text)
    }.getOrDefault(Dictionary.RUSSIAN)

    /** Для тестов: словарь без Android-ресурсов. */
    fun use(language: AppLanguage, dictionary: Dictionary) {
        this.dictionary = dictionary
        this.language = language
        this.loaded = language.code
        generation++
        subjects.clear()
        forgetAsked()
    }

    val isRussian: Boolean get() = language == AppLanguage.RU

    /** Перевод строки интерфейса. Пустые, без кириллицы и русский язык возвращаются как есть. */
    fun t(text: String): String {
        @Suppress("UNUSED_EXPRESSION") generation   // чтение состояния: Compose перерисует текст при смене языка
        val dict = dictionary
        if (dict === Dictionary.RUSSIAN || text.isEmpty()) return text
        val core = text.trim()
        if (core.isEmpty() || !CYR.containsMatchIn(core)) return text
        val out = dict.lookup(core) ?: shouted(dict, core) ?: personOrNull(dict, core) ?: counted(dict, core) ?: bySentence(dict, core) ?: return text
        return if (core.length == text.length) out else text.replace(core, out)
    }

    /** Бейджи пишутся ЗАГЛАВНЫМИ («ЧЕРЕЗ 3 ДНЯ»): ищем перевод обычного написания и снова делаем его заглавным. */
    private fun shouted(dict: Dictionary, core: String): String? {
        if (core != core.uppercase() || core == core.lowercase()) return null
        val low = core.lowercase()
        val found = dict.lookup(low) ?: dict.lookup(low.replaceFirstChar { it.uppercase() }) ?: return null
        return found.uppercase()
    }

    /** «3 пары», «0 событий»: число и слово в русской форме — слово есть в словаре отдельно (одна/несколько форм). */
    private fun counted(dict: Dictionary, core: String): String? {
        val match = COUNTED.matchEntire(core) ?: return null
        val word = dict.exact(match.groupValues[2]) ?: return null
        // По-китайски число и счётное слово пишутся слитно; в остальных языках — через пробел.
        return if (dict.lang == "zh") match.groupValues[1] + word else match.groupValues[1] + " " + word
    }

    private fun personOrNull(dict: Dictionary, core: String): String? =
        if (dict.looksLikePerson(core)) dict.person(core) else null

    private fun bySentence(dict: Dictionary, core: String): String? {
        val pieces = ArrayList<String>()
        val separators = ArrayList<String>()
        var from = 0
        for (match in SPLIT.findAll(core)) {
            pieces.add(core.substring(from, match.range.first))
            separators.add(match.value)
            from = match.range.last + 1
        }
        pieces.add(core.substring(from))
        if (pieces.size == 1) return null
        var any = false
        val out = StringBuilder()
        for (i in pieces.indices) {
            val piece = pieces[i]
            val trimmed = piece.trim()
            val translated = if (trimmed.isEmpty() || !CYR.containsMatchIn(trimmed)) null
            else dict.lookup(trimmed) ?: personOrNull(dict, trimmed)
            if (translated != null) any = true
            out.append(if (translated != null) piece.replace(trimmed, translated) else piece)
            if (i < separators.size) out.append(separators[i])
        }
        return if (any) out.toString() else null
    }

    /** ФИО буквами языка (известно, что это человек: преподаватель, староста). */
    fun person(text: String): String = if (isRussian || text.isEmpty()) text else dictionary.person(text)

    /** Номер аудитории или корпуса: «а.422 (К.5)» → «a.422 (K.5)» в английском, хинди и китайском. */
    fun room(text: String): String = if (isRussian || text.isEmpty()) text else dictionary.room(text)

    // ── Названия предметов, корпусов и типов занятий ───────────────────────────────────────

    /**
     * Название предмета на языке интерфейса: из словаря (типы занятий), из памяти телефона или с сервера.
     * Пока перевода нет — исходный текст; когда он придёт, экран перерисуется.
     */
    fun subject(text: String): String {
        @Suppress("UNUSED_EXPRESSION") generation
        val dict = dictionary
        if (dict === Dictionary.RUSSIAN || text.isEmpty()) return text
        return text.split(" · ").joinToString(" · ") { part ->
            val core = part.trim()
            when {
                core.isEmpty() || !CYR.containsMatchIn(core) -> part
                else -> {
                    val ui = dict.lookup(core)
                    val known = ui ?: synchronized(subjects) { subjects[core] }
                    when {
                        known != null -> part.replace(core, known)
                        else -> { want(core); part }
                    }
                }
            }
        }
    }

    private fun want(source: String) {
        synchronized(queue) {
            val previous = asked[source]
            val now = System.currentTimeMillis()
            if (previous != null && (previous.first >= 3 || now - previous.second < 120_000)) return
            asked[source] = (previous?.first ?: 0) + 1 to now
            queue.add(source)
            if (flushJob?.isActive == true) return
            flushJob = scope.launch { delay(150); flush() }
        }
    }

    /** Язык берём в момент запроса: очередь общая, и после смены языка её остаток нужно дослать уже с новым кодом. */
    private suspend fun flush() {
        val fetch = remote ?: return
        val code = dictionary.lang
        val batch: List<String>
        synchronized(queue) {
            batch = queue.take(60)
            repeat(batch.size) { queue.removeAt(0) }
        }
        if (batch.isEmpty()) return
        val items = runCatching { fetch(code, batch) }.getOrDefault(emptyMap())
        var any = false
        // Язык могли сменить, пока ответ шёл по сети: перевод прошлого языка не показываем и не запоминаем —
        // иначе английское название предмета оставалось в казахском интерфейсе до следующей смены языка.
        if (dictionary.lang == code) synchronized(subjects) {
            for ((source, translated) in items) if (translated.isNotBlank()) { subjects[source] = translated; any = true }
        }
        if (any) { persistSubjects(code); generation++ }
        val more = synchronized(queue) { queue.isNotEmpty() }
        if (more) { delay(500); flush() }
    }

    /** Смена языка: очередь и троттлинг «уже спрашивали» относятся к прошлому языку — на новом предмет спрашивается заново. */
    private fun forgetAsked() = synchronized(queue) { asked.clear(); queue.clear() }

    private fun loadSubjects(context: Context, code: String) {
        synchronized(subjects) {
            subjects.clear()
            if (code == "ru") return
            val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY_SUBJECTS + code, null) ?: return
            runCatching {
                val json = JSONObject(raw)
                for (key in json.keys()) subjects[key] = json.optString(key)
            }
        }
    }

    private fun persistSubjects(code: String) {
        val context = appContext ?: return
        val json = JSONObject()
        synchronized(subjects) {
            val keys = subjects.keys.toList()
            for (i in maxOf(0, keys.size - 3000) until keys.size) json.put(keys[i], subjects[keys[i]])
        }
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY_SUBJECTS + code, json.toString()).apply()
    }
}
