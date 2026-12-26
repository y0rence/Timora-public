const assert = require("node:assert/strict");
const { test } = require("node:test");
const { app, json } = require("./app.fixture.cjs");

const settle = () => new Promise(resolve => setImmediate(resolve));
const ENTRY = { id: 4, name: "Базы данных", type: "Лабораторная работа", teacher: "Иванов И. И.", room: "а.422", start: "09:50",
  end: "11:25", repeat: "weekly", date: "2026-10-13", until: "", skips: [], by: "starosta", next: "2026-10-13" };

function lessonsApp(role = "gold") {
  const requests = [];
  const a = app(async (url, options) => {
    const body = JSON.parse(options.body);
    const path = String(url).replace(/^.*\/api\/mini\//, "");
    requests.push([path, body]);
    if (path === "lessons/list") return json({ items: [ENTRY], canEdit: true });
    if (path === "lessons/save") return json({ item: { ...ENTRY, ...body } });
    if (path === "lessons/delete") return json({ ok: true });
    if (path === "schedule/range") return json({ days: {} });
    if (path === "schedule") return json({ lessons: [] });
    return json({});
  });
  a.run(`state.institution = "sibsutis"; state.group = "ИП-514"; state.roles = { number: 1001, badge: "${role}", role: "starosta", verified: true, group: "ИП-514" }`);
  return { a, requests };
}

test("the pencil appears only for a verified starosta or deputy of a SibSUTIS group", () => {
  const leader = lessonsApp("gold").a;
  leader.run("renderLessonsButton()");
  assert.equal(leader.elements.get("lessons-edit").hidden, false);
  const student = lessonsApp("blue").a;
  student.run("renderLessonsButton()");
  assert.equal(student.elements.get("lessons-edit").hidden, true);
  const other = lessonsApp("gold").a;
  other.run(`state.institution = "tusur"; renderLessonsButton()`);
  assert.equal(other.elements.get("lessons-edit").hidden, true);
});

test("the sheet lists added lessons with when they happen", async () => {
  const { a, requests } = lessonsApp();
  a.run("openLessonsSheet()");
  await settle();
  assert.deepEqual(requests[0], ["lessons/list", { initData: "test-signed-data", institution: "sibsutis", group: "ИП-514" }]);
  const html = a.elements.get("lessons-body").innerHTML;
  assert.match(html, /Базы данных/);
  assert.match(html, /09:50–11:25 · ауд\. а\.422/);
  assert.match(html, /Каждую неделю/);
  assert.match(html, /id="lessons-add"/);
});

test("saving sends every field and then reloads the schedule", async () => {
  const { a, requests } = lessonsApp();
  a.run(`openLessonForm(); lessonsEditor.draft.repeat = "biweekly"; renderLessonsSheet()`);
  const values = { "lf-name": "Физика", "lf-type": "Лекция", "lf-teacher": "Петров П. П.", "lf-room": "б.1", "lf-start": "13:45",
    "lf-end": "15:20", "lf-date": "2026-10-14", "lf-until": "2026-12-01" };
  for (const [id, value] of Object.entries(values)) a.elements.get(id).value = value;
  await a.run("saveLessonDraft()");
  const save = requests.find(([path]) => path === "lessons/save")[1];
  assert.deepEqual({ ...save, initData: undefined }, { initData: undefined, institution: "sibsutis", group: "ИП-514", id: 0,
    name: "Физика", type: "Лекция", teacher: "Петров П. П.", room: "б.1", start: "13:45", end: "15:20", repeat: "biweekly",
    date: "2026-10-14", until: "2026-12-01" });
  assert.ok(requests.some(([path]) => path === "schedule/range" || path === "schedule"));
});

test("a one-off lesson sends no repeat limit, errors from the server stay in the form", async () => {
  const requests = [];
  const a = app(async (url, options) => {
    const path = String(url).replace(/^.*\/api\/mini\//, "");
    requests.push([path, JSON.parse(options.body)]);
    if (path === "lessons/save") return new Response(JSON.stringify({ detail: "Пара должна заканчиваться позже, чем начинается." }), { status: 400 });
    return json({ items: [] });
  });
  a.run(`state.institution = "sibsutis"; state.group = "ИП-514"; state.roles = { number: 1, badge: "gold", verified: true, group: "ИП-514" }; openLessonForm()`);
  for (const [id, value] of Object.entries({ "lf-name": "Физика", "lf-start": "12:00", "lf-end": "11:00", "lf-date": "2026-10-14" })) {
    a.elements.get(id).value = value;
  }
  await a.run("saveLessonDraft()");
  assert.equal(requests.find(([path]) => path === "lessons/save")[1].until, "");
  assert.match(a.elements.get("lessons-body").innerHTML, /Пара должна заканчиваться позже/);
  assert.equal(a.run("lessonsEditor.view"), "form");
});

test("removing a recurring lesson asks whether only the viewed day or all of it", async () => {
  const { a, requests } = lessonsApp();
  a.run("openLessonsSheet()");
  await settle();
  a.run("openLessonForm(lessonsEditor.items[0]); lessonsEditor.focusDay = '2026-10-20'");
  a.elements.get("lessons-sheet").handlers.click({ target: { id: "x", closest: s => s === "#lessons-remove" ? {} : null } });
  assert.match(a.elements.get("lessons-body").innerHTML, /id="lessons-remove-day"/);
  a.elements.get("lessons-sheet").handlers.click({ target: { id: "x", closest: s => s === "#lessons-remove-day" ? {} : null } });
  await settle();
  const removal = requests.find(([path]) => path === "lessons/delete")[1];
  assert.equal(removal.day, "2026-10-20");
  assert.equal(removal.id, 4);
});

test("a lesson added by the starosta is signed in the schedule, with Edit for leaders only", () => {
  const { a } = lessonsApp();
  const lesson = { start: "09:50", end: "11:25", name: "Базы данных", type: "Лабораторная работа", teachers: ["Иванов И. И."], room: "а.422",
    id: "gl4-20261013", custom: { id: 4, by: "starosta", repeat: "weekly" } };
  a.run(`state.lessonsByDay[key(state.selectedDate)] = [${JSON.stringify(lesson)}]; renderSchedule()`);
  const html = a.elements.get("schedule-list").innerHTML;
  assert.match(html, /✏️ Добавил староста/);
  assert.match(html, /data-lesson-edit="4"/);
  const student = lessonsApp("blue").a;
  student.run(`state.lessonsByDay[key(state.selectedDate)] = [${JSON.stringify({ ...lesson, custom: { id: 4, by: "deputy", repeat: "once" } })}]; renderSchedule()`);
  const seen = student.elements.get("schedule-list").innerHTML;
  assert.match(seen, /✏️ Добавил староста/);
  assert.doesNotMatch(seen, /заместитель/);
  assert.doesNotMatch(seen, /data-lesson-edit/);
});

test("certificate notifications are on by default and the switch syncs the setting", async () => {
  const requests = [];
  const a = app(async (url, options) => { requests.push([String(url).replace(/^.*\/api\/mini\//, ""), JSON.parse(options.body)]); return json({}); });
  a.run("renderSettings()");
  assert.equal(a.elements.get("certnotify-switch").classList.contains("on"), true);
  a.elements.get("certnotify-row").handlers.click();
  await settle();
  assert.equal(a.storage.get("timora.certNotify"), "0");
  assert.equal(a.elements.get("certnotify-switch").classList.contains("on"), false);
  assert.deepEqual(requests.find(([path]) => path === "sync/settings")[1].changes, { certNotify: false });
});

test("the teacher window stays hidden until «Я преподаватель» is switched on; a verified teacher always sees it", async () => {
  const requests = [];
  const a = app(async (url, options) => { requests.push([String(url).replace(/^.*\/api\/mini\//, ""), JSON.parse(options.body)]); return json({}); });
  a.run(`state.institution = "sibsutis"; renderSettings(); renderTeacherProfile()`);
  assert.equal(a.elements.get("teachermode-row").hidden, false);
  assert.equal(a.elements.get("teachermode-switch").classList.contains("on"), false);
  assert.equal(a.elements.get("teacher-block").hidden, true);
  a.elements.get("teachermode-row").handlers.click();
  await settle();
  assert.equal(a.storage.get("timora.teacherMode"), "1");
  assert.equal(a.elements.get("teacher-block").hidden, false);
  assert.deepEqual(requests.find(([path]) => path === "sync/settings")[1].changes, { teacherMode: true });
  a.elements.get("teachermode-row").handlers.click();
  await settle();
  assert.equal(a.elements.get("teacher-block").hidden, true);
  a.run(`setTeacherData({ verified: true, invites: [], scopes: [] })`);
  assert.equal(a.elements.get("teacher-block").hidden, false);
  const other = app(async () => json({}));
  other.run(`state.institution = "tusur"; renderSettings()`);
  assert.equal(other.elements.get("teachermode-row").hidden, true);
});

test("a starosta of another university applies from the profile, then gets the pencil once confirmed", async () => {
  const requests = [];
  const a = app(async (url, options) => {
    const path = String(url).replace(/^.*\/api\/mini\//, "");
    const body = JSON.parse(options.body);
    requests.push([path, body]);
    if (path === "roles/apply") return json({ number: 5, request: "starosta", institution: "nstu", group: "АВТ-111", badge: "none", verified: false });
    return json({ number: 5, enabled: true });
  });
  a.run(`state.institution = "nstu"; state.group = "АВТ-111"; renderStarostaApply()`);
  const box = a.elements.get("starosta-apply");
  assert.equal(box.hidden, false);
  assert.match(box.innerHTML, /Вы староста группы АВТ-111\?/);
  a.run("renderLessonsButton()");
  assert.equal(a.elements.get("lessons-edit").hidden, true);
  box.handlers.click({ target: { closest: () => ({ dataset: { sa: "open" } }) } });
  assert.match(box.innerHTML, /id="sa-last"/);
  for (const [id, value] of Object.entries({ "sa-last": "Лидеров", "sa-first": "Лев", "sa-middle": "Львович" })) a.elements.get(id).value = value;
  await box.handlers.click({ target: { closest: () => ({ dataset: { sa: "send" } }) } });
  await settle();
  assert.deepEqual(requests.map(([path]) => path), ["roles/settings", "roles/apply"]);
  assert.deepEqual({ ...requests[1][1], initData: undefined }, { initData: undefined, role: "starosta", lastName: "Лидеров", firstName: "Лев",
    middleName: "Львович", group: "АВТ-111", institution: "nstu" });
  assert.match(box.innerHTML, /Заявка старосты отправлена/);
  // администратор подтвердил: роль gold, вуз совпадает — карандаш появился
  a.run(`state.roles = { number: 5, badge: "gold", role: "starosta", verified: true, institution: "nstu", group: "АВТ-111" }; renderStarostaApply(); renderLessonsButton()`);
  assert.equal(a.elements.get("lessons-edit").hidden, false);
  assert.match(box.innerHTML, /Вы староста группы АВТ-111/);
});

test("the application card is not shown in SibSUTIS (it uses Attendance) and the pencil needs the same university", () => {
  const sib = lessonsApp().a;
  sib.run("renderStarostaApply()");
  assert.equal(sib.elements.get("starosta-apply").hidden, true);
  const wrong = lessonsApp().a;
  wrong.run(`state.institution = "nstu"; state.roles.institution = "sibsutis"; renderLessonsButton()`);
  assert.equal(wrong.elements.get("lessons-edit").hidden, true);
});

test("the pencil is only for the starosta's own group: another selected group hides it", () => {
  const { a } = lessonsApp();
  a.run("renderLessonsButton()");
  assert.equal(a.elements.get("lessons-edit").hidden, false);
  a.run(`state.group = "ип 514"; renderLessonsButton()`);                  // написание не важно
  assert.equal(a.elements.get("lessons-edit").hidden, false);
  a.run(`state.group = "ИП-515"; renderLessonsButton()`);
  assert.equal(a.elements.get("lessons-edit").hidden, true);
});
