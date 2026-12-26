package com.timora.nativeapp.data

import android.content.Context

/** Помещение на плане этажа (условные единицы плана). */
data class PlanRoom(val id: Int, val label: String, val x: Float, val y: Float, val w: Float, val h: Float) {
    val isStairs get() = label == "Лестница"
    val isClassroom get() = label.firstOrNull()?.isDigit() == true
    val isHall get() = label in listOf("Фойе", "Холл", "Вестибюль", "Переход", "Балкон", "2-ой свет")
}

/** План одного этажа: комнаты, коридоры и лестницы. */
data class FloorPlan(val building: Int, val floor: Int, val width: Float, val height: Float,
                     val corridors: List<List<Pair<Float, Float>>>, val rooms: List<PlanRoom>, val stairs: List<Pair<Float, Float>>) {
    val id get() = "$building-$floor"
}

/** Где аудитория: этаж плана и сама комната (если подпись нашлась). */
data class RoomLocation(val plan: FloorPlan, val room: PlanRoom?)

/**
 * Планы этажей корпусов СибГУТИ (К.1, К.3, К.5) — те же данные, что в iOS (CampusPlansData.swift) и мини-аппе
 * (floorplan-data.js), лежат в assets/campus_plans.txt. Формат строк: F|корпус|этаж|ширина|высота, C|x,y x,y…
 * (коридор), R|номер|x|y|w|h (комната; пустой номер — безымянное помещение), S|x|y (лестница/выход).
 */
class CampusPlans(val all: List<FloorPlan>) {
    fun floors(building: Int) = all.filter { it.building == building }.sortedBy { it.floor }
    fun plan(building: Int, floor: Int) = all.firstOrNull { it.building == building && it.floor == floor }

    /** Находит аудиторию на планах. Если подпись не размечена, возвращает хотя бы этаж по номеру. */
    fun locate(text: String): RoomLocation? {
        val (room, building) = parseRoom(text) ?: return null
        val pool = all.filter { building == null || it.building == building }
        val hits = pool.flatMap { plan -> plan.rooms.filter { normalize(it.label) == room }.map { plan to it } }
        if (hits.size > 1 && building != null) {
            guessedFloor(room, building)?.let { floor -> hits.firstOrNull { it.first.floor == floor }?.let { return RoomLocation(it.first, it.second) } }
        }
        hits.firstOrNull()?.let { return RoomLocation(it.first, it.second) }
        if (building != null) guessedFloor(room, building)?.let { floor -> plan(building, floor)?.let { return RoomLocation(it, null) } }
        return null
    }

    fun hasPlan(text: String) = locate(text) != null

    companion object {
        @Volatile private var loaded: CampusPlans? = null

        fun get(context: Context): CampusPlans = loaded ?: synchronized(this) {
            loaded ?: parse(context.assets.open("campus_plans.txt").bufferedReader(Charsets.UTF_8).use { it.readText() }).also { loaded = it }
        }

        /** «а.422 (К.5)» → аудитория «422» и корпус 5. Корпус может отсутствовать. */
        fun parseRoom(text: String): Pair<String, Int?>? {
            val lower = text.lowercase()
            val building = Regex("""к\.?\s*(\d+)""").find(lower)?.groupValues?.get(1)?.toIntOrNull()
            val cleaned = lower.replace(Regex("""\(.*?\)"""), "")
            val match = Regex("""\d+[а-яa]?""").find(cleaned) ?: return null
            val room = normalize(match.value)
            return if (room.isEmpty()) null else room to building
        }

        fun normalize(label: String) = label.lowercase().replace('a', 'а').trim()

        /** Этаж по номеру аудитории: в К.1 нумерация со сдвигом (2хх на первом этаже), в К.3 и К.5 первая цифра = этаж. */
        fun guessedFloor(room: String, building: Int): Int? {
            val number = room.takeWhile(Char::isDigit).toIntOrNull() ?: return null
            if (number < 100) return null
            val hundreds = number / 100
            return if (building == 1) hundreds - 1 else hundreds
        }

        fun parse(raw: String): CampusPlans {
            val plans = ArrayList<FloorPlan>()
            var header: List<String>? = null
            var corridors = ArrayList<List<Pair<Float, Float>>>(); var rooms = ArrayList<PlanRoom>(); var stairs = ArrayList<Pair<Float, Float>>()
            fun flush() {
                header?.let { h ->
                    plans.add(FloorPlan(h[1].toIntOrNull() ?: 0, h[2].toIntOrNull() ?: 0, h[3].toFloatOrNull() ?: 1f, h[4].toFloatOrNull() ?: 1f,
                        corridors, rooms, stairs))
                }
                corridors = ArrayList(); rooms = ArrayList(); stairs = ArrayList()
            }
            for (line in raw.lineSequence()) {
                val parts = line.trim().split('|')
                when (parts.firstOrNull()) {
                    "F" -> if (parts.size >= 5) { flush(); header = parts }
                    "C" -> if (parts.size >= 2) {
                        val points = parts[1].split(' ').mapNotNull { pair ->
                            val xy = pair.split(','); val x = xy.getOrNull(0)?.toFloatOrNull(); val y = xy.getOrNull(1)?.toFloatOrNull()
                            if (xy.size == 2 && x != null && y != null) x to y else null
                        }
                        if (points.size >= 3) corridors.add(points)
                    }
                    // Лифтов в корпусах нет: помещения «Лифты» из распознанных планов пропускаем.
                    "R" -> if (parts.size >= 6 && parts[1] != "Лифты") {
                        val x = parts[2].toFloatOrNull(); val y = parts[3].toFloatOrNull(); val w = parts[4].toFloatOrNull(); val h = parts[5].toFloatOrNull()
                        if (x != null && y != null && w != null && h != null) rooms.add(PlanRoom(rooms.size, parts[1], x, y, w, h))
                    }
                    "S" -> if (parts.size >= 3) {
                        val x = parts[1].toFloatOrNull(); val y = parts[2].toFloatOrNull()
                        if (x != null && y != null) stairs.add(x to y)
                    }
                }
            }
            flush()
            return CampusPlans(plans)
        }
    }
}
