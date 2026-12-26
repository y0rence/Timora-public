import EventKit
import Foundation
import XCTest
@testable import UniqIOS

/// Регрессии аудита 17.12: окна в расписании, выгрузка в календарь, избранные занятия (IOS-068 … IOS-076).
@MainActor
final class AuditScheduleCalendarTests: XCTestCase {
    // MARK: - Календарь

    /// IOS-072: экспорт дня либо целиком попадает в календарь, либо не попадает вовсе.
    /// События дня ставятся во временную область и фиксируются одним commit(), поэтому сбой
    /// в середине не должен оставить в календаре «хвост» уже сохранённых пар.
    func testPartialExportLeavesNoOrphanEvents() async throws {
        let store = FakeCalendarEventStore()
        store.failSaveOn = 5
        let lessons = (0..<6).map { index in
            Lesson(start: String(format: "%02d:00", 9 + index), end: String(format: "%02d:30", 10 + index),
                   name: "Физика \(index)", type: "лекция", teachers: [], room: "а.422")
        }
        let day = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-17T00:00:00Z"))

        do {
            _ = try await CalendarExporter.addLessons(lessons, on: day, makeStore: { store })
            XCTFail("Экспорт должен упасть на пятом событии и сообщить об ошибке")
        } catch {
            XCTAssertTrue(error is FakeCalendarEventStore.SaveError, "Ожидался сбой сохранения, получено: \(error)")
        }
        XCTAssertTrue(store.committed.isEmpty,
                      "В календаре осталось \(store.committed.count) событий частично выгруженного дня")
        XCTAssertEqual(store.calendarEventCount, 0)
    }

    /// IOS-073: повторная выгрузка заменяет прежние события дня, но write-only доступ не даёт их
    /// прочитать (event(withIdentifier:) возвращает nil) — старые события остались бы в календаре,
    /// и каждая выгрузка плодила бы дубли. Синхронизация обязана запросить полный доступ
    /// и реально удалить прежнее событие.
    func testSyncRequestsFullAccessSoPastEventsAreRemoved() async throws {
        let recordsKey = "calendar.eventIdentifiers"
        let previous = UserDefaults.standard.dictionary(forKey: recordsKey)
        defer {
            previous.map { UserDefaults.standard.set($0, forKey: recordsKey) }
                ?? UserDefaults.standard.removeObject(forKey: recordsKey)
        }

        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Novosibirsk"))
        let day = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-17T02:00:00Z"))
        let dayKey = CalendarSync.key(for: day, institution: "a", group: "101", timeZone: zone)
        UserDefaults.standard.set([dayKey: ["id1"]], forKey: recordsKey)

        let store = FakeCalendarEventStore()
        store.seedEvent(withIdentifier: "id1")
        let lessons = [
            Lesson(start: "09:00", end: "10:30", name: "Физика", type: "лекция", teachers: [], room: "а.422"),
            Lesson(start: "11:00", end: "12:30", name: "Математика", type: "практика", teachers: [], room: "102")
        ]

        _ = try await CalendarSync.sync(lessons, on: day, institution: "a", group: "101",
                                        timeZone: zone, makeStore: { store })

        XCTAssertTrue(store.requestedFullAccess,
                      "Синхронизация обязана запросить полный доступ: с write-only прежние события не прочитать")
        XCTAssertEqual(store.removed, ["id1"], "Прежнее событие дня должно быть удалено из календаря")
        XCTAssertEqual(store.calendarEventCount, lessons.count,
                       "После замены в календаре должны остаться только события этого дня")

        let remembered = (UserDefaults.standard.dictionary(forKey: recordsKey) as? [String: [String]])?[dayKey] ?? []
        XCTAssertEqual(remembered.count, lessons.count)
        XCTAssertFalse(remembered.contains("id1"), "Приложение не должно помнить идентификатор удалённого события")

        // Повторная выгрузка того же дня: события первой выгрузки снимаются, дубли не плодятся.
        _ = try await CalendarSync.sync(lessons, on: day, institution: "a", group: "101",
                                        timeZone: zone, makeStore: { store })
        XCTAssertEqual(store.calendarEventCount, lessons.count, "Повторная выгрузка не должна плодить дубли")
        XCTAssertEqual(store.removed.count, 3, "Вторая выгрузка снимает и события первой")
    }

    /// IOS-074: сбой удаления прежнего события не должен стирать памятку приложения. Пока событие
    /// не удалено фактически, его идентификаторы остаются в syncedDays и попытка удаления повторится.
    func testFailedDeleteKeepsRememberedIdentifiers() async throws {
        let recordsKey = "calendar.eventIdentifiers"
        let previous = UserDefaults.standard.dictionary(forKey: recordsKey)
        defer {
            previous.map { UserDefaults.standard.set($0, forKey: recordsKey) }
                ?? UserDefaults.standard.removeObject(forKey: recordsKey)
        }

        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Novosibirsk"))
        let day = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-17T02:00:00Z"))
        let dayKey = CalendarSync.key(for: day, institution: "a", group: "101", timeZone: zone)
        UserDefaults.standard.set([dayKey: ["id1", "id2"]], forKey: recordsKey)

        let store = FakeCalendarEventStore()
        store.seedEvent(withIdentifier: "id1")
        store.seedEvent(withIdentifier: "id2")
        store.failRemoveIdentifiers = ["id1"]

        do {
            _ = try await CalendarSync.sync([], on: day, institution: "a", group: "101",
                                            timeZone: zone, makeStore: { store })
            XCTFail("Синхронизация должна сообщить об ошибке удаления")
        } catch {
            XCTAssertTrue(error is FakeCalendarEventStore.RemoveError, "Ожидался сбой удаления, получено: \(error)")
        }
        XCTAssertEqual((UserDefaults.standard.dictionary(forKey: recordsKey) as? [String: [String]])?[dayKey],
                       ["id1", "id2"], "Ошибка удаления не должна стирать памятку о недоудалённых событиях")
        XCTAssertTrue(store.removed.isEmpty, "Пока удаление не удалось, события не должны считаться удалёнными")
    }

    // MARK: - Фейковый календарный стор

    /// Фейковый стор: события, сохранения и удаления — в памяти, настоящий Календарь не трогается.
    /// `shell` нужен лишь потому, что EventKit не позволяет создать EKEvent/EKCalendar вне стора:
    /// через него не запрашивается доступ и ничего не сохраняется и не читается.
    @MainActor
    private final class FakeCalendarEventStore: CalendarEventStore {
        struct SaveError: LocalizedError { let errorDescription = "fake: сохранение не удалось" }
        struct RemoveError: LocalizedError { let errorDescription = "fake: удаление не удалось" }

        private enum Access { case none, writeOnly, full }
        private let shell = EKEventStore()
        private var access: Access = .none
        private var staged: [EKEvent] = []
        private var stagedRemovals: [String] = []
        private var identifierByEvent: [ObjectIdentifier: String] = [:]
        private var nextIdentifier = 1
        private var saveCount = 0

        private(set) var requestedWriteOnlyAccess = false
        private(set) var requestedFullAccess = false
        /// Номер сохранения (с единицы), которое бросит ошибку — имитация сбоя на N-м событии.
        var failSaveOn: Int?
        /// Идентификаторы, удаление которых бросает ошибку.
        var failRemoveIdentifiers: Set<String> = []
        /// События, попавшие в «календарь» (сохранены и зафиксированы).
        private(set) var committed: [EKEvent] = []
        /// Идентификаторы, фактически удалённые из «календаря».
        private(set) var removed: [String] = []
        private var events: [String: EKEvent] = [:]

        /// Сколько событий сейчас «живёт» в календаре: зафиксированные минус удалённые.
        var calendarEventCount: Int { events.count }

        /// Подложить в «календарь» событие с готовым идентификатором — как будто его сохранила прошлая выгрузка.
        func seedEvent(withIdentifier identifier: String) {
            let event = EKEvent(eventStore: shell)
            identifierByEvent[ObjectIdentifier(event)] = identifier
            events[identifier] = event
        }

        func requestWriteOnlyAccessToEvents() async throws -> Bool {
            requestedWriteOnlyAccess = true
            access = .writeOnly
            return true
        }

        func requestFullAccessToEvents() async throws -> Bool {
            requestedFullAccess = true
            access = .full
            return true
        }

        func defaultCalendarForNewEvents() -> EKCalendar? {
            EKCalendar(for: .event, eventStore: shell)
        }

        func makeEvent() -> EKEvent { EKEvent(eventStore: shell) }

        func save(_ event: EKEvent, span: EKSpan, commit: Bool) throws {
            saveCount += 1
            if saveCount == failSaveOn { throw SaveError() }
            if commit {
                appendToCalendar(event)
            } else {
                staged.append(event)
            }
        }

        @discardableResult
        func commit() throws -> [String] {
            for identifier in stagedRemovals {
                events[identifier] = nil
                removed.append(identifier)
            }
            stagedRemovals.removeAll()
            var assigned: [String] = []
            for event in staged {
                assigned.append(appendToCalendar(event))
            }
            staged.removeAll()
            return assigned
        }

        func event(withIdentifier identifier: String) -> EKEvent? {
            // Write-only доступ не позволяет читать события — как настоящий EventKit.
            guard access == .full else { return nil }
            return events[identifier]
        }

        func remove(_ event: EKEvent, span: EKSpan, commit: Bool) throws {
            guard let identifier = identifierByEvent[ObjectIdentifier(event)] else { return }
            if failRemoveIdentifiers.contains(identifier) { throw RemoveError() }
            stagedRemovals.append(identifier)
        }

        private func appendToCalendar(_ event: EKEvent) -> String {
            let identifier = "fake-\(nextIdentifier)"
            nextIdentifier += 1
            identifierByEvent[ObjectIdentifier(event)] = identifier
            events[identifier] = event
            committed.append(event)
            return identifier
        }
    }
}
