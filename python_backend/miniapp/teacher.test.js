const assert = require("node:assert/strict");
const { test } = require("node:test");
const { app, json } = require("./app.fixture.cjs");

const INVITE = { id: 3, discipline: "Математика", study_group: "ИП-514", fio: "Карев Евгений Иванович", email: "karev@sibsutis.ru", status: "pending" };

test("profile asks a teacher to log in until verified, then shows the red badge and invitations", () => {
  const a = app();
  // Окно скрыто, пока в настройках не включено «Я преподаватель».
  a.run(`state.institution = "sibsutis"; setTeacherData({ verified: false, invites: [], scopes: [] })`);
  assert.equal(a.elements.get("teacher-block").hidden, true);
  a.run(`setTeacherMode(true)`);
  assert.equal(a.elements.get("teacher-block").hidden, false);
  assert.match(a.elements.get("teacher-block").innerHTML, /id="teacher-login"/);
  assert.match(a.elements.get("teacher-block").innerHTML, /data-tp="verify"/);
  assert.equal(a.elements.get("teacher-badge").hidden, true);

  a.run(`setTeacherData({ verified: true, invites: [${JSON.stringify(INVITE)}], scopes: [] })`);
  const block = a.elements.get("teacher-block").innerHTML;
  assert.doesNotMatch(block, /id="teacher-login"/);
  assert.match(block, /data-tp-answer="3" data-tp-accept="1"/);
  assert.match(block, /data-tp-answer="3" data-tp-accept="0"/);
  assert.match(block, /data-tp="journals"/);
  assert.equal(a.elements.get("teacher-badge").hidden, false);
  assert.match(a.elements.get("teacher-badge").innerHTML, /Преподаватель, подтверждён/);
});

test("the teacher block stays hidden outside SibSUTI", () => {
  const a = app();
  a.run(`state.institution = "urfu"; setTeacherData({ verified: true, invites: [], scopes: [] })`);
  assert.equal(a.elements.get("teacher-block").hidden, true);
  assert.equal(a.elements.get("teacher-badge").hidden, true);
});

test("starosta sees the invitation form, invitations and open access with revoke buttons", () => {
  const a = app(async () => json({}));
  a.run(`cab.overview = { role: "starosta", group: "ИП-514", subjects: [{ id: 1, discipline: "Математика", type: "Лекционные занятия", subgroup: "" }] };
    cab.teacherData = { invites: [${JSON.stringify(INVITE)}], access: [{ user_id: "u9", fio: "Карев Евгений Иванович", email: "karev@sibsutis.ru", discipline: "Математика" }] };
    cab.tab = "teachers"; renderCabinet()`);
  const pane = a.elements.get("cab-teachers").innerHTML;
  assert.match(pane, /id="tg-discipline"/);
  assert.match(pane, /data-tg="invite"/);
  assert.match(pane, /ждёт входа в ЭИОС/);
  assert.match(pane, /data-tg-revoke="u9" data-discipline="Математика"/);
  assert.equal(a.elements.get("cab-teachers").hidden, false);
  assert.equal(a.elements.get("cab-journal").hidden, true);
});

test("deputy sees the teacher list but cannot invite or revoke", () => {
  const a = app(async () => json({}));
  a.run(`cab.overview = { role: "deputy", group: "ИП-514", subjects: [] };
    cab.teacherData = { invites: [], access: [{ user_id: "u9", fio: "Карев", email: "k@sibsutis.ru", discipline: "Математика" }] };
    cab.tab = "teachers"; renderCabinet()`);
  const pane = a.elements.get("cab-teachers").innerHTML;
  assert.doesNotMatch(pane, /data-tg="invite"/);
  assert.doesNotMatch(pane, /data-tg-revoke/);
  assert.match(pane, /Приглашать преподавателей может староста группы/);
});

test("teacher mode lists only the opened subjects, hides starosta tabs and settings", async () => {
  const requests = [];
  const a = app(async (url, options) => {
    requests.push({ url, body: options?.body ? JSON.parse(options.body) : {} });
    return json({ subject: { id: 7, discipline: "Математика", type: "Лекционные занятия", subgroup: "", mode: "" },
      scheme: "plus_minus", students: [], columns: [], upcoming: 0 });
  });
  a.run(`cab.overview = { role: "starosta", group: "ИП-514", mode: "tap", subjects: [] };
    cab.role = "teacher"; cab.teacherGroup = ""; cab.teacherGroups = [{ group: "ИП-514", unavailable: false,
      subjects: [{ id: 7, discipline: "Математика", type: "Лекционные занятия", subgroup: "", held: 2, total: 3 }] }];
    renderCabinet()`);
  assert.equal(a.elements.get("cab-tabs").hidden, true);
  assert.equal(a.elements.get("starosta-title").textContent, "Журналы преподавателя");
  assert.match(a.elements.get("cab-journal").innerHTML, /data-tsubject="ИП-514\|7"/);

  await a.run(`openTeacherSubject("ИП-514", 7)`);
  assert.equal(requests.length, 1);
  assert.match(requests[0].url, /att\/journal/);
  assert.equal(requests[0].body.group, "ИП-514");
  assert.equal(requests[0].body.subjectId, 7);

  const journal = a.elements.get("cab-journal").innerHTML;
  assert.doesNotMatch(journal, /data-add-teacher/);
  assert.doesNotMatch(journal, /data-subject-mode/);
  assert.match(journal, /Староста ещё не загрузил список группы\./);
});

test("starosta requests carry no group, so the server uses their own", () => {
  const a = app();
  assert.equal(a.run(`cab.role = "starosta"; attGroup()`), "");
  assert.equal(a.run(`cab.role = "teacher"; cab.teacherGroup = "ИП-514"; attGroup()`), "ИП-514");
});

test("opening a subject from the starosta journal offers adding a teacher", () => {
  const a = app();
  a.run(`cab.overview = { role: "starosta", group: "ИП-514", mode: "tap", subjects: [] }; cab.role = "starosta";
    cab.subjectId = 1; cab.journal = { subject: { id: 1, discipline: "Математика", type: "", subgroup: "", mode: "" },
      scheme: "plus_minus", students: [{ id: 5, fullName: "Иванов Иван", marks: [""], percent: null, via: [""] }],
      columns: [{ date: "2026-09-16", start: "13:45" }], upcoming: 0 }; renderJournalTable(document.getElementById("cab-journal"))`);
  const html = a.elements.get("cab-journal").innerHTML;
  assert.match(html, /data-add-teacher="Математика"/);
  assert.match(html, /data-subject-mode=/);
});
