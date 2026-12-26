import Observation
import SwiftUI
import UIKit
import XCTest
@testable import UniqIOS

/// 14.10: «Контрольный срок N» (КС) — промежуточная отметка, как «контрольная точка»: ноль за неё не долг.
final class GradeCheckpointTests: XCTestCase {
    private func grade(_ discipline: String, _ value: String, _ control: String, period: String = "Семестр 1") -> Grade {
        Grade(discipline: discipline, controlType: control, value: value, points: "", date: "", teacher: "", sourceTitle: period)
    }

    @MainActor func testWarmGradeSummaryStillObservesNewGrades() {
        let store = AppStore(api: StubAPI())
        store.grades = [grade("Физика", "1", "Экзамен")]
        _ = store.timoraSubjects
        let updated = expectation(description: "grade reader invalidated")
        withObservationTracking {
            XCTAssertEqual(store.timoraSubjects.map(\.name), ["Физика"])
        } onChange: {
            updated.fulfill()
        }
        store.grades = [grade("Математика", "2", "Экзамен")]
        wait(for: [updated], timeout: 1)
        XCTAssertEqual(store.timoraSubjects.map(\.name), ["Математика"])
    }

    @MainActor func testStudyReusesRecentlyLoadedPrivateGradeSheet() async {
        let store = AppStore(api: StubAPI())
        let sheet = PrivateGradeSheet(fullName: "Иван Иванов", url: "unavailable",
                                      lastSyncAt: Date(), status: .loaded)
        store.privateGradeSheets = [sheet]
        await store.refreshPrivateGrades(force: false)
        XCTAssertEqual(store.privateGradeSheets, [sheet])
    }

    func testControlDeadlinesAreCheckpoints() {
        for name in ["Контрольная точка 1", "Контрольный срок 2", "КС1", "кт 3", "Рубежный контроль", "Текущий контроль"] {
            XCTAssertTrue(Grade.isCheckpointType(name), name)
        }
        for name in ["Экзамен", "Зачёт", "Дифференцированный зачёт", "Курсовая работа", "Промежуточная аттестация", "Кс-практика"] {
            XCTAssertFalse(Grade.isCheckpointType(name), name)
        }
    }

    @MainActor func testZerosForControlDeadlinesAreNotDebts() {
        let all = [grade("Физика", "0", "Контрольный срок 1"), grade("Физика", "0", "Контрольный срок 2", period: "Семестр 2"),
                   grade("Химия", "0", "КС 1"), grade("Математика", "0", "Экзамен")]
        XCTAssertEqual(AppStore.debts(in: all, scale: .sibsutis).map(\.discipline), ["Математика"])
    }

    // MARK: — GRADES (25.12): зачёт — положительная оценка

    /// Предмет из сводки магазина.
    @MainActor private func subject(_ name: String, in store: AppStore) throws -> SubjectSummary {
        try XCTUnwrap(store.timoraSubjects.first { $0.name == name }, "в сводке нет предмета «\(name)»")
    }

    /// Компоненты цвета в светлой теме: так тест сравнивает видимый цвет, а не обёртку `Color`.
    private func rgba(_ color: Color) -> [CGFloat] {
        let resolved = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return [red, green, blue, alpha]
    }

    private func assertSameColor(_ actual: Color, _ expected: Color, _ message: String,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let left = rgba(actual), right = rgba(expected)
        XCTAssertEqual(left.count, 4, message, file: file, line: line)
        for (component, reference) in zip(left, right) {
            XCTAssertEqual(component, reference, accuracy: 0.002, message, file: file, line: line)
        }
    }

    /// Зачёт входит в средний балл высшим баллом шкалы: «Математика: 4» и «Физкультура: зачёт» на пятибалльной
    /// шкале дают (4 + 5) / 2 = 4.5, а предмет с одним зачётом получает свой средний балл 5.0 вместо «зач.».
    @MainActor func testPassMarkCountsAsTopGradeOnFivePointScale() throws {
        let store = AppStore(api: StubAPI())
        store.selectedInstitution = AcademicInstitution.institution(id: "ngmu")
        defer { store.selectedInstitution = nil }
        store.grades = [
            grade("Математика", "4", "Экзамен"),
            grade("Физкультура", "зачёт", "Зачёт"),
        ]
        XCTAssertEqual(store.timoraGradeScale, .fivePoint)
        XCTAssertEqual(store.timoraAverageGrade, 4.5)
        XCTAssertEqual(store.timoraSubjects.count, 2, "предмет с зачётом входит в число предметов")
        let sport = try subject("Физкультура", in: store)
        XCTAssertEqual(sport.average, 5)
        XCTAssertEqual(sport.averageText, "5.0")
        XCTAssertEqual(try subject("Математика", in: store).average, 4)
    }

    /// В шкале СибГУТИ зачёт — это «2»: «2» + «зачёт» дают 2.0 и уровень «Отличный».
    @MainActor func testPassMarkCountsAsTopGradeOnSibsutisScale() throws {
        let store = AppStore(api: StubAPI())
        store.grades = [
            grade("Сети и телекоммуникации", "2", "Экзамен"),
            grade("Английский язык", "зачтено", "Зачёт"),
        ]
        XCTAssertEqual(store.timoraGradeScale, .sibsutis)
        XCTAssertEqual(store.timoraAverageGrade, 2)
        let english = try subject("Английский язык", in: store)
        XCTAssertEqual(english.average, 2)
        XCTAssertEqual(english.averageText, "2.0")
        XCTAssertEqual(GradeLevel(average: store.timoraAverageGrade ?? 0, maximum: store.timoraGradeScale.maximum), .excellent)
    }

    /// Зачёт поднимает средний балл: «1» + «зачёт» дают (1 + 2) / 2 = 1.5 из 2 — «Средний», а не красный «Низкий».
    @MainActor func testPassMarkRaisesAverageAndLevel() throws {
        let store = AppStore(api: StubAPI())
        store.grades = [
            grade("Математический анализ", "1", "Экзамен"),
            grade("Английский язык", "зачёт", "Зачёт"),
        ]
        let average = try XCTUnwrap(store.timoraAverageGrade)
        XCTAssertEqual(average, 1.5)
        XCTAssertEqual(GradeLevel(average: average, maximum: store.timoraGradeScale.maximum), .middle)
    }

    /// Зачётка из одних зачётов — не «нет данных», а 5.0 из 5; «зачтено (пересдача)» — тоже зачёт.
    @MainActor func testRecordBookOfPassMarksOnlyHasAverage() {
        let store = AppStore(api: StubAPI())
        store.selectedInstitution = AcademicInstitution.institution(id: "ngmu")
        defer { store.selectedInstitution = nil }
        store.grades = ["зачёт", "Зачтено", "зач.", "зачт.", "ЗАЧЕТ", "Зачтено (пересдача)"]
            .enumerated().map { grade("Дисциплина \($0.offset + 1)", $0.element, "Зачёт") }
        XCTAssertEqual(store.timoraAverageGrade, 5)
        XCTAssertEqual(store.timoraSubjects.count, 6)
        XCTAssertTrue(store.timoraDebts.isEmpty)
        XCTAssertTrue(store.timoraSubjects.allSatisfy { $0.average == 5 && $0.averageText == "5.0" })
    }

    /// Незачёт, пересдача и неявка — не зачёт: в среднее не входят, остаются красными долгами без балла.
    @MainActor func testFailMarksStayOutOfAverageAndRemainDebts() throws {
        let store = AppStore(api: StubAPI())
        store.grades = [
            grade("Математика", "2", "Экзамен"),
            grade("Физкультура", "незачёт", "Зачёт"),
            grade("Химия", "пересдача", "Экзамен"),
            grade("История", "неявка", "Зачёт"),
        ]
        XCTAssertEqual(store.timoraAverageGrade, 2, "средний — только по Математике")
        XCTAssertEqual(store.timoraDebts.map(\.discipline), ["История", "Физкультура", "Химия"])
        for name in ["Физкультура", "Химия", "История"] {
            let failed = try subject(name, in: store)
            XCTAssertNil(failed.average, name)
            XCTAssertTrue(failed.hasDebt, name)
            assertSameColor(subjectGradeTint(failed, scale: .sibsutis), Timora.Color.critical, "\(name): долг — красный")
        }
    }

    /// Зачёт с оценкой (дифференцированный зачёт) сохраняет свою оценку — числом или словом.
    @MainActor func testGradedCreditKeepsItsOwnGrade() throws {
        let store = AppStore(api: StubAPI())
        store.selectedInstitution = AcademicInstitution.institution(id: "ngmu")
        defer { store.selectedInstitution = nil }
        store.grades = [
            grade("Математика", "4", "Дифференцированный зачёт"),
            grade("Физика", "хорошо", "Зачёт с оценкой"),
            grade("Химия", "удовлетв.", "Зачёт с оценкой"),
        ]
        // 4, 4 и 3 — среднее 3.67, а не 5.0, если бы считались зачётами.
        XCTAssertEqual(store.timoraAverageGrade ?? 0, 11.0 / 3, accuracy: 0.001)
        for (name, value) in [("Математика", 4.0), ("Физика", 4.0), ("Химия", 3.0)] {
            XCTAssertEqual(try subject(name, in: store).average, value, name)
        }
    }

    @MainActor func testPassedRetakeReplacesFailedAttemptOnlyForTheSameControlAndPeriod() throws {
        let store = AppStore(api: StubAPI())
        store.selectedInstitution = AcademicInstitution.institution(id: "ngmu")
        store.grades = [
            grade("Математика", "2", "Экзамен"),
            grade("Математика", "5", "Экзамен"),
            grade("Физика", "5", "Экзамен"),
        ]
        XCTAssertEqual(store.timoraAverageGrade, 5)
        XCTAssertTrue(store.timoraDebts.isEmpty)
        XCTAssertEqual(try subject("Математика", in: store).grades.count, 2)

        store.grades.append(grade("Математика", "2", "Экзамен", period: "Семестр 2"))
        XCTAssertEqual(store.timoraAverageGrade, 4)
        XCTAssertEqual(store.timoraDebts.map(\.sourceTitle), ["Семестр 2"])
    }

    /// Зачёт — итоговая оценка: контрольные точки предмета с зачётом в среднее не входят, как и при экзамене.
    @MainActor func testCheckpointsStayOutOfSubjectAverageWhenFinalIsPassMark() throws {
        let store = AppStore(api: StubAPI())
        store.grades = [
            grade("Базы данных", "1", "Контрольная точка"),
            grade("Базы данных", "зачёт", "Зачёт"),
            grade("Физика", "1", "Контрольная точка"),
        ]
        // Базы данных: есть итог (зачёт = 2) → точка не учитывается; Физика: итога нет → берётся точка 1.
        XCTAssertEqual(store.timoraAverageGrade, 1.5)
        XCTAssertEqual(try subject("Базы данных", in: store).average, 2)
        XCTAssertEqual(try subject("Физика", in: store).average, 1)
    }

    /// Зачёт в строке предмета — зелёный, как отличная оценка, и никогда не красный: даже если контрольные точки
    /// по предмету ещё не сданы (их нули — не долг, а «пока не сдано»).
    @MainActor func testPassMarkSubjectRowIsGreenNeverRed() throws {
        let store = AppStore(api: StubAPI())
        store.grades = [
            grade("Физкультура", "0", "Контрольная точка"),
            grade("Физкультура", "зачёт", "Зачёт"),
            grade("Физика", "2", "Экзамен"),
        ]
        let sport = try subject("Физкультура", in: store)
        let tint = subjectGradeTint(sport, scale: store.timoraGradeScale)
        assertSameColor(tint, Timora.Color.positive, "зачёт — зелёный, как проходная оценка")
        assertSameColor(tint, subjectGradeTint(try subject("Физика", in: store), scale: .sibsutis), "тот же цвет, что у оценки «2»")
        XCTAssertNotEqual(rgba(tint), rgba(Timora.Color.critical), "зачёт не должен быть красным")
    }

    /// Бейдж зачёта — зелёный (как у проходной оценки); незачёт, пересдача и неявка — красные; «не выставлено» — нейтральный.
    func testPassMarkBadgeIsPositiveAndFailuresAreCritical() {
        for text in ["зачёт", "Зачтено", "зач.", "зачт.", "ЗАЧЕТ", "Зачтено (пересдача)"] {
            XCTAssertEqual(grade("Физкультура", text, "Зачёт").markBadgeStyle, .positive, text)
        }
        for text in ["незачёт", "незач.", "Не зачтено", "пересдача", "неявка", "н/я"] {
            XCTAssertEqual(grade("Физкультура", text, "Зачёт").markBadgeStyle, .critical, text)
        }
        XCTAssertEqual(grade("Физкультура", "", "Зачёт").markBadgeStyle, .neutral)
    }

    /// Одного слова «зачёт» в строке мало: «неявка на зачёт», «пересдача зачёта», «не допущен к зачёту», «зачёт не сдан» —
    /// провалы, а не зачёт: красные и в средний балл не входят.
    @MainActor func testStringsMentioningCreditAreNotPassMarks() {
        XCTAssertEqual(GradeMark.detect("неявка на зачёт"), .absent)
        XCTAssertEqual(GradeMark.detect("пересдача зачёта"), .retake)
        XCTAssertEqual(GradeMark.detect("не допущен к зачёту"), .retake)
        XCTAssertEqual(GradeMark.detect("зачёт не сдан"), .retake)
        let failures = ["неявка на зачёт", "пересдача зачёта", "не допущен к зачёту", "зачёт не сдан"]
        for text in failures {
            XCTAssertEqual(grade("Физкультура", text, "Зачёт").markBadgeStyle, .critical, text)
        }
        let store = AppStore(api: StubAPI())
        store.grades = [grade("Математика", "2", "Экзамен"), grade("Физкультура", "незачёт", "Зачёт")]
            + failures.enumerated().map { grade("Дисциплина \($0.offset + 1)", $0.element, "Зачёт") }
        XCTAssertEqual(store.timoraAverageGrade, 2)
        XCTAssertEqual(store.timoraDebts.count, 5)
    }
}
