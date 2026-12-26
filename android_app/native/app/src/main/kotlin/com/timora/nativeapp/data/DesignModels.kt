package com.timora.nativeapp.data

/**
 * Тип занятия по тексту вуза («Лекция», «Практические занятия», «Лабораторная»…): по нему пара получает цветной
 * маркер. Тот же смысл, что у LessonKind в iOS и `kind` на сервере (schedule_normalize.py).
 */
enum class LessonKind(val title: String) {
    LECTURE("Лекция"), PRACTICE("Практика"), LAB("Лабораторная"), EXAM("Контроль"), OTHER("Занятие");

    companion object {
        fun of(type: String): LessonKind {
            val text = type.lowercase().replace('ё', 'е').trim()
            return when {
                listOf("экзам", "зачет", "консультац", "пересдач").any(text::contains) -> EXAM
                "лаб" in text -> LAB
                "лекц" in text || text == "л" || text == "лек" -> LECTURE
                listOf("практ", "семинар", "пр.", "упражн").any(text::contains) || text == "пр" -> PRACTICE
                else -> OTHER
            }
        }
    }
}

val Lesson.kind: LessonKind get() = LessonKind.of(type)

/**
 * Границы уровней среднего балла в долях от максимальной оценки вуза — как GradeThresholds в iOS. У СибГУТИ шкала
 * 0–2: ниже 1,25 — красный, до 1,7 — жёлтый, дальше зелёный, с 1,95 — «отличный». Остальным — 60 % и 80 %.
 */
data class GradeThresholds(val lowBelow: Double, val goodFrom: Double, val excellentFrom: Double) {
    companion object {
        val STANDARD = GradeThresholds(0.6, 0.8, 0.95)
        val SIBSUTIS = GradeThresholds(1.25 / 2, 1.7 / 2, 1.95 / 2)
        fun of(institution: String) = if (institution == AcademicInstitution.SIBSUTIS) SIBSUTIS else STANDARD
    }
}

/** Уровень среднего балла: низкий — красный, средний — жёлтый, хороший и отличный — зелёные. */
enum class GradeLevel(val title: String) {
    LOW("Низкий"), MIDDLE("Средний"), HIGH("Хороший"), EXCELLENT("Отличный");

    companion object {
        fun of(average: Double, maximum: Double, institution: String): GradeLevel {
            val ratio = average / maximum.coerceAtLeast(0.01)
            val limits = GradeThresholds.of(institution)
            return when {
                ratio < limits.lowBelow -> LOW
                ratio < limits.goodFrom -> MIDDLE
                ratio < limits.excellentFrom -> HIGH
                else -> EXCELLENT
            }
        }
    }
}

/**
 * Избранная пара: ключ — предмет и тип, поэтому закладка относится ко всему повторяющемуся занятию, а не к одной дате
 * (сегодняшняя лекция остаётся в избранном и на следующей неделе) — как FavoriteLessons в iOS.
 */
object FavoriteLessons {
    fun key(lesson: Lesson): String = key(lesson.name, lesson.type)
    fun key(name: String, type: String): String =
        name.trim().lowercase().replace('ё', 'е') + "|" + type.trim().lowercase().replace('ё', 'е')
}
