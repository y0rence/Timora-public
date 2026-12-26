const { test } = require("node:test");
const assert = require("node:assert/strict");

test("lesson practice uses the same key as iOS and keeps the selected group", async () => {
  const { lessonRequest, parseCards } = await import("./study-tools.mjs");
  assert.deepEqual(lessonRequest("2026-11-30", { start: "08:30", name: "Физика" },
    { institution: "sibsutis", group: "ИП-514" }), {
    lesson: "2026-11-30|08:30|Физика", expectedInstitution: "sibsutis", expectedGroup: "ИП-514",
  });
  assert.deepEqual(parseCards("note-book — тетрадь\n\nmap\tкарта"), [
    { word: "note-book", translation: "тетрадь" },
    { word: "map", translation: "карта" },
  ]);
  assert.throws(() => parseCards("слово без перевода"));
});

test("calendar export uses the university zone, escapes fields and omits cancelled classes", async () => {
  const { calendarText } = await import("./study-tools.mjs");
  const result = calendarText("2026-11-30", [
    { start: "08:30", end: "10:05", name: "Физика, практика", room: "а.214" },
    { start: "10:15", end: "11:50", name: "Отмена", status: "canceled" },
  ], "Asia/Novosibirsk");
  assert.match(result, /DTSTART:20261130T013000Z\r\nDTEND:20261130T030500Z/);
  assert.match(result, /SUMMARY:Физика\\, практика/);
  assert.doesNotMatch(result, /Отмена/);
});

test("calendar export preserves the exam's published start without inventing an end", async () => {
  const { calendarText } = await import("./study-tools.mjs");
  const result = calendarText("2026-12-25",
    [{ start: "13:00", name: "Предэкзаменационная консультация" }], "Asia/Novosibirsk");
  assert.match(result, /DTSTART:20261225T060000Z/);
  assert.doesNotMatch(result, /DTEND:/);
});
