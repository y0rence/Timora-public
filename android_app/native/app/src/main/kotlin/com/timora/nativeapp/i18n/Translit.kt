package com.timora.nativeapp.i18n

/**
 * ФИО и номера аудиторий буквами языка интерфейса: «доц. Иванов И. И.» → «Assoc. Prof. Ivanov I. I.».
 * Порт translit.py / i18n.js мини-аппа (одни и те же правила и таблицы), русский — исходный язык и не меняется.
 */
class Translit(private val lang: String, private val tables: NameTables) {
    companion object {
        private const val VOWELS = "аеёиоуыэюя"
        private const val IOTATED = "еёюя"
        private const val HARD = "жшчцр"
        private val WORD = Regex("[а-яёәғқңөұүһіїєґў’'ʼ]+", RegexOption.IGNORE_CASE)
        private val CYR = Regex("[А-Яа-яЁё]")
        private val INITIAL = Regex("([А-ЯЁ])\\.")
        private val ZH_GAP = Regex("([一-鿿]) (?=[一-鿿])")
        private val SLOT = Regex("\u0000(\\d+)\u0000")
        private val RU_LETTER = Regex("[а-яё]", RegexOption.IGNORE_CASE)
        private val LATIN_LETTER = Regex("[а-яёa-z]", RegexOption.IGNORE_CASE)

        // Как узнать ФИО без пометки: «Иванов И. И.», «И. И. Иванов», «Иванов Иван Иванович», несколько через запятую.
        private const val TITLE_RU = "(?:(?:доц|проф|ст\\.\\s?преп|преп|асс|зав\\.\\s?каф)\\.?,?\\s+)*"
        private const val SURNAME = "[А-ЯЁ][а-яё]+(?:-[А-ЯЁ][а-яё]+)?"
        private const val INITIALS = "[А-ЯЁ]\\.\\s?(?:[А-ЯЁ]\\.)?"
        private const val STRICT = TITLE_RU + "(?:" + SURNAME + "\\s+" + INITIALS + "|" + INITIALS + "\\s?" + SURNAME + "|" + SURNAME +
            "\\s+[А-ЯЁ][а-яё]+\\s+[А-ЯЁ][а-яё]+(?:вич|вна|чна|оглы|кызы|улы|қызы))"
        private const val LOOSE = TITLE_RU + "(?:" + SURNAME + "(?:\\s+(?:" + INITIALS + "|[А-ЯЁ][а-яё]+)){0,2}|" + INITIALS + "\\s?" + SURNAME + ")"
        private val PERSON_STRICT = Regex("^$STRICT(?:,\\s*$STRICT)*$")
        private val PERSON_LOOSE = Regex("^$LOOSE(?:,\\s*$LOOSE)*$")

        fun hasCyrillic(text: String) = CYR.containsMatchIn(text)
    }

    private val titles: List<Pair<Regex, String>> by lazy {
        tables.titles.map { (pattern, name) -> Regex("(?:$pattern)(?![а-яё])", RegexOption.IGNORE_CASE) to name }
    }

    /** Похоже ли на ФИО (строго: фамилия + инициалы или фамилия-имя-отчество) — такое переводим и без пометки. */
    fun looksLikePerson(text: String) = PERSON_STRICT.matches(text.trim())

    /** Мягче: для полей, про которые известно, что это ФИО (преподаватель, студент). */
    fun looksLikeKnownPerson(text: String) = PERSON_LOOSE.matches(text.trim())

    private fun isIn(ch: Char?, letters: String) = ch != null && letters.indexOf(ch) >= 0
    private fun isUpper(s: String) = s != s.lowercase() && s == s.uppercase()

    private fun latin(word: String): String {
        val whole = word.length > 1 && isUpper(word)
        val out = StringBuilder()
        for (ch in word) {
            val s = ch.toString()
            val m = tables.latin[s.lowercase()] ?: s
            out.append(
                when {
                    !isUpper(s) -> m
                    whole -> m.uppercase()
                    else -> m.take(1).uppercase() + m.drop(1)
                }
            )
        }
        return out.toString()
    }

    private fun plain(word: String): String {
        val low = word.lowercase()
        val out = StringBuilder()
        for (ch in low) out.append(tables.extra[ch.toString()] ?: ch.toString())
        return out.toString().replace('ъ', 'ь')
    }

    private fun be(word: String): String {
        val low = word.lowercase()
        var out = tables.names[low]
        if (out == null) {
            var stem = low
            var tail = ""
            for ((ending, replacement) in tables.endings) {
                if (low.length > ending.length + 1 && low.endsWith(ending)) {
                    stem = low.dropLast(ending.length); tail = replacement; break
                }
            }
            val chars = StringBuilder()
            for (i in stem.indices) {
                val ch = stem[i]
                val prev = if (i > 0) stem[i - 1] else null
                val next = if (i + 1 < stem.length) stem[i + 1] else tail.firstOrNull()
                when {
                    ch == 'щ' -> chars.append("шч")
                    ch == 'ъ' -> chars.append("’")
                    ch == 'ь' && isIn(prev, HARD) -> Unit
                    ch == 'и' -> chars.append(if (isIn(prev, "${HARD}щ")) 'ы' else 'і')
                    ch == 'е' && isIn(prev, HARD) -> chars.append('э')
                    ch == 'ё' && isIn(prev, HARD) -> chars.append('о')
                    ch == 'д' && isIn(next, "еёюяиіь") -> chars.append("дз")
                    ch == 'т' && isIn(next, "еёюяиіь") -> chars.append('ц')
                    ch == 'в' && isIn(prev, VOWELS) && !isIn(next, "${VOWELS}ь") -> chars.append('ў')
                    else -> chars.append(ch)
                }
            }
            out = chars.toString() + tail
        }
        if (word.length > 1 && isUpper(word)) return out.uppercase()
        return if (isUpper(word.take(1))) out.take(1).uppercase() + out.drop(1) else out
    }

    private fun hi(word: String): String {
        val s = plain(word)
        val out = StringBuilder()
        var i = 0
        val n = s.length
        val virama = "्"
        val long = mapOf('и' to "ई", 'у' to "ऊ", 'ы' to "ई")
        while (i < n) {
            val ch = s[i]
            var last = i == n - 1
            val cons = tables.cons[ch.toString()]
            if (cons != null && ch != 'й') {
                var next: Char? = if (i + 1 < n) s[i + 1] else null
                out.append(cons)
                if (next == 'ь') {
                    val after = if (i + 2 < n) s[i + 2] else null
                    if (isIn(after, IOTATED)) {                       // Наталья → नताल्या
                        out.append(virama)
                        out.append(if (after != 'е') tables.vow[after.toString()]?.firstOrNull().orEmpty() else "ये")
                        i += 3; continue
                    }
                    i += 1; next = after; last = i == n - 1
                }
                if (next != null && tables.vow.containsKey(next.toString())) {
                    val fin = i + 1 == n - 1 || (i + 2 < n && s[i + 2] == 'й' && i + 2 == n - 1)
                    val forms = tables.vow.getValue(next.toString())
                    out.append(if (fin) (tables.final[next.toString()] ?: forms.getOrElse(1) { "" }) else forms.getOrElse(1) { "" })
                    i += 2
                    if (fin && i < n && s[i] == 'й' && isIn(next, "иы")) i += 1       // Дмитрий → द्मित्री
                    continue
                }
                if (!last && next != null && next != 'ь') out.append(virama)         // стык согласных
                i += 1; continue
            }
            if (ch == 'й') { out.append(if (out.isNotEmpty()) "ई" else "य"); i += 1; continue }
            val vowel = tables.vow[ch.toString()]
            if (vowel != null) {
                when {
                    ch == 'е' && (i == 0 || isIn(s[i - 1], VOWELS)) -> out.append("ये")
                    last && tables.final.containsKey(ch.toString()) && i > 0 -> out.append(long[ch].orEmpty())
                    else -> out.append(vowel.firstOrNull().orEmpty())
                }
                i += 1; continue
            }
            if (ch != 'ь') out.append(ch)
            i += 1
        }
        return out.toString()
    }

    private fun zh(word: String): String {
        val low = word.lowercase()
        tables.names[low]?.let { return it }
        // Фамилия или отчество от известного имени: Иван-ов → 伊万诺夫, Борис-ов → 鲍里索夫.
        var cut = low.length - 2
        while (cut > 2) {
            val stem = low.substring(0, cut)
            val known = tables.names[stem]
            if (known != null && isIn(low[cut], VOWELS)) {
                var base: String = known
                val last = stem.last().toString()
                val bare = tables.syl[last]?.get("").orEmpty()
                if (last != "н" && bare.isNotEmpty() && base.endsWith(bare)) base = base.dropLast(bare.length)
                return base + zhSyllables(last + low.substring(cut))
            }
            cut--
        }
        return zhSyllables(plain(word))
    }

    private fun zhSyllables(input: String): String {
        var s = input
        if (s.length > 3 && (s.endsWith("ий") || s.endsWith("ый") || s.endsWith("ей"))) s = s.dropLast(1)   // Дмитрий → 德米特里
        val out = ArrayList<String>()
        var i = 0
        val n = s.length
        fun closed(at: Int) = at < n && s[at] == 'н' && (at + 1 >= n || !isIn(s[at + 1], "${VOWELS}ь"))   // «н» закрывает слог
        while (i < n) {
            val ch = s[i]
            val syllables = tables.syl[ch.toString()]
            if (syllables != null && ch != 'й') {
                var next: Char? = if (i + 1 < n) s[i + 1] else null
                if (next == 'ь') {
                    val after = if (i + 2 < n) s[i + 2] else null
                    if (isIn(after, "${IOTATED}и")) { out.add(syllables["и"].orEmpty()); i += 2; continue }
                    i += 1; next = after
                }
                if (isIn(next, VOWELS)) {
                    if (closed(i + 2) && tables.nasal.containsKey("$ch$next")) { out.add(tables.nasal.getValue("$ch$next")); i += 3; continue }
                    out.add(syllables[next.toString()].orEmpty()); i += 2; continue
                }
                out.add(syllables[""].orEmpty()); i += 1; continue
            }
            if (ch == 'й') {
                val nx = if (i + 1 < n) s[i + 1] else null
                if (isIn(nx, VOWELS)) { out.add(tables.syl["й"]?.get(nx.toString()).orEmpty()); i += 2 } else { out.add("伊"); i += 1 }
                continue
            }
            if (isIn(ch, VOWELS)) {
                if (closed(i + 1) && tables.nasal.containsKey(ch.toString())) { out.add(tables.nasal.getValue(ch.toString())); i += 2; continue }
                out.add(if (ch == 'е' && i == 0) "叶" else tables.vow[ch.toString()]?.firstOrNull().orEmpty()); i += 1; continue
            }
            if (ch != 'ь') out.add(ch.toString())
            i += 1
        }
        if (out.size > 1) {
            val lastSyllable = out.last()
            val end = lastSyllable.takeLast(1)
            tables.final[end]?.let { out[out.size - 1] = lastSyllable.dropLast(1) + it }                  // Иванова → 伊瓦诺娃
        }
        return out.joinToString("")
    }

    private fun nameWord(word: String) = when (lang) {
        "en" -> latin(word)
        "be" -> be(word)
        "hi" -> hi(word)
        "zh" -> zh(word)
        else -> word
    }

    private fun initial(letter: String): String = when (lang) {
        "en", "zh" -> latin(letter)
        "hi" -> {
            val p = plain(letter)
            tables.cons[p] ?: tables.vow[p]?.firstOrNull() ?: letter
        }
        "be" -> if (letter == "И") "І" else letter
        else -> letter
    }

    /** Номер аудитории — латиницей там, где кириллицу не читают (en, hi, zh); казахский и белорусский — как есть. */
    fun room(value: String): String {
        if (tables.latin.isEmpty() || !hasCyrillic(value)) return value
        return WORD.replace(value) { latin(it.value) }
    }

    /** ФИО, одно или несколько, с должностями: «доц. Иванов И. И.» → «Assoc. Prof. Ivanov I. I.». */
    fun person(text: String): String {
        if (lang == "ru" || text.isEmpty() || !hasCyrillic(text)) return text
        val kept = ArrayList<String>()
        var value = text
        for ((regex, replacement) in titles) {
            value = regex.replace(value) { match ->
                val before = value.getOrNull(match.range.first - 1)
                if (before != null && RU_LETTER.matches(before.toString())) match.value        // часть слова — не должность
                else { kept.add(replacement); "\u0000${kept.size - 1}\u0000" }
            }
        }
        if (lang != "kk") {
            value = INITIAL.replace(value) { match ->
                val before = value.getOrNull(match.range.first - 1)
                if (before != null && LATIN_LETTER.matches(before.toString())) match.value
                else initial(match.groupValues[1]) + "."
            }
            value = WORD.replace(value) { nameWord(it.value) }
            if (lang == "zh") value = ZH_GAP.replace(value) { "${it.groupValues[1]}·" }
        }
        return SLOT.replace(value) { kept[it.groupValues[1].toInt()] }
    }
}
