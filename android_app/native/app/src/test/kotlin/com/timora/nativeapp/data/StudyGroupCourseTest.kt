package com.timora.nativeapp.data

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.LocalDate

/** Курс группы: с сервера, а без него — по номеру группы и текущему учебному году (ноябрь 2026: ИП-514 — 2-й курс). */
class StudyGroupCourseTest {
    @Test fun `server course wins over the group number`() {
        val group = StudyGroup.from(JSONObject("""{"id":"ББ309","name":"ББ-309","institute":"ИБ","course":4}"""))
        assertEquals(4, group.course)
        assertEquals("ИБ · 4 курс", group.subtitle)
    }

    @Test fun `course from the group number follows the academic year`() {
        val nov2026 = LocalDate.of(2026, 11, 15)
        assertEquals(2, StudyGroup.derivedCourse("ИП-514", nov2026))
        assertEquals(4, StudyGroup.derivedCourse("ББ-309", nov2026))
        assertEquals(1, StudyGroup.derivedCourse("ИП-614", nov2026))
        // до сентября — ещё прошлый учебный год
        assertEquals(1, StudyGroup.derivedCourse("ИП-514", LocalDate.of(2026, 6, 1)))
        assertNull(StudyGroup.derivedCourse("ИВТ", nov2026))
    }
}
