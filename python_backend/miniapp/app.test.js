const assert = require("node:assert/strict");
const { test } = require("node:test");
const { app, json } = require("./app.fixture.cjs");

test("clicking grades sends the credentials typed into the form", async () => {
  const requests = [];
  const a = app(async (url, options) => { requests.push(JSON.parse(options.body)); return json({ grades: [] }); });
  a.run("renderStudy()");
  a.elements.get("eios-login").value = " student ";
  a.elements.get("eios-pass").value = " password with spaces ";
  await a.elements.get("eios-load").handlers.click({ type: "click" });
  assert.equal(requests[0].login, "student");
  assert.equal(requests[0].password, " password with spaces ");
  assert.equal(a.run("state.eios.connected"), true);
  assert.match(a.elements.get("eios-block").innerHTML, /ЭИОС подключён/);
});

test("failed grades retain the draft and display the backend explanation", async () => {
  const a = app(async () => new Response(JSON.stringify({ detail: "Неверный логин или пароль" }), { status: 401 }));
  a.run("renderStudy()");
  a.elements.get("eios-login").value = "student";
  a.elements.get("eios-pass").value = "retry-password";
  await a.elements.get("eios-load").handlers.click({ type: "click" });
  assert.equal(a.elements.get("eios-login").value, "student");
  assert.equal(a.elements.get("eios-pass").value, "retry-password");
  assert.equal(a.elements.get("toast").textContent, "Неверный логин или пароль");
  assert.equal(a.run("state.gradesLoading"), false);
});

test("study updates retain an in-progress EIOS login", () => {
  const a = app();
  a.run("renderStudy()");
  a.elements.get("eios-login").value = "student";
  a.elements.get("eios-pass").value = "draft";
  a.run("renderStudy()");
  assert.equal(a.elements.get("eios-login").value, "student");
  assert.equal(a.elements.get("eios-pass").value, "draft");
});

test("saved grades can refresh and forget removes the server password", async () => {
  const requests = [];
  const a = app(async (url, options) => { requests.push({ url, body: JSON.parse(options.body) }); return json({ grades: [] }); });
  a.run("state.eios = { login: 'student', saved: true }; renderStudy()");
  await a.run("loadGrades(true)");
  assert.equal(a.run("state.eios.saved"), true);
  await a.run("refreshGrades()");
  assert.equal(requests[1].body.password, "");
  await a.run("forgetGrades()");
  assert.equal(requests[2].url, "/api/mini/profile");
  assert.equal(requests[2].body.forgetEiosPassword, true);
  assert.equal(a.run("state.eios"), null);
});

test("opening Study loads saved grades that did not arrive at launch", async () => {
  const requests = [];
  const a = app(async (url, options) => { requests.push(url); return json({ grades: [{ subject: "Math", mark: "5" }] }); });
  a.run("state.eios = { login: 'student', saved: true }; renderStudy()");
  a.run("showTab('study')");
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.ok(requests.includes("/api/mini/grades"));
  assert.equal(a.run("state.grades.length"), 1);
});

test("schedule failures remain retryable instead of being cached as no classes", async () => {
  let count = 0;
  const a = app(async () => { if (++count === 1) throw new Error("offline"); return json({ lessons: [{ name: "Math" }] }); });
  a.run("state.group = 'A'; renderSchedule = renderHome = () => {};");
  await a.run("loadDay(startOfToday())");
  assert.equal(a.run("state.lessonsByDay[key(startOfToday())]"), undefined);
  assert.equal(a.run("state.scheduleErrors[key(startOfToday())]"), "offline");
  await a.run("loadDay(startOfToday())");
  assert.equal(a.run("state.lessonsByDay[key(startOfToday())][0].name"), "Math");
  assert.equal(a.run("state.scheduleErrors[key(startOfToday())]"), undefined);
});

test("SibSUTIS winter session filters and marks day, home and week without changing other dates or universities", async () => {
  const entries = [
    { name: "Обычная лекция", kind: "lecture", start: "09:00", end: "10:30" },
    { name: "Общий зачёт", kind: "credit", start: "10:00", end: "11:00" },
    { name: "Экзамен по физике", kind: "exam", start: "11:00", end: "12:00" },
    { name: "Подготовка по математике", type: "Предэкзаменационная консультация", start: "13:00", end: "14:00" },
  ];
  const a = app(async () => json({ lessons: entries }));
  a.run(`state.group = 'ИП-514'; state.institution = 'sibsutis';
    startOfToday = () => new Date(2026, 11, 23); nowMinutes = () => 10 * 60;
    state.selectedDate = startOfToday(); state.weekStart = mondayOf(state.selectedDate);`);
  await a.run("loadDay(state.selectedDate)");
  for (const box of ["schedule-list", "home-next", "home-today"]) {
    assert.match(a.elements.get(box).innerHTML, /session-entry/);
    assert.doesNotMatch(a.elements.get(box).innerHTML, /Обычная лекция|Общий зачёт/);
  }
  a.run("scheduleWeekBoard = true; renderSchedule()");
  const week = a.elements.get("schedule-list").innerHTML;
  assert.match(week, /Экзамен по физике/);
  assert.match(week, /Подготовка по математике/);
  assert.doesNotMatch(week, /Обычная лекция|Общий зачёт/);
  assert.equal(a.run(`['2026-12-22','2026-12-23','2027-01-29','2027-01-30'].map(d => winterSessionOn(d)).join(',')`), "false,true,true,false");
  assert.equal(a.run("winterSessionOn('2027-01-15', 'nstu')"), false);
});

test("Study shows the selected group's official sessions with their exact published time", async () => {
  const calls = [];
  const a = app((url, options) => {
    calls.push({ url, body: JSON.parse(options.body) });
    return json({ exams: [
      { discipline: "Алгоритмы", date: "25.12.2026", time: "13:00", end: "",
        kind: "preexam", type: "Предэкзаменационная консультация", room: "а.420 (К.5)" },
      { discipline: "Прошедший экзамен", date: "15.06.2026", time: "10:00", kind: "exam", status: "past" },
    ] });
  });
  a.run(`state.group = 'ИП-514'; state.institution = 'sibsutis';
    startOfToday = () => new Date(2026, 11, 22); renderStudy(); showTab('retakes');`);
  await a.run("loadExams()");
  assert.deepEqual(calls, [{ url: "/api/mini/exams", body: {
    group: "ИП-514", institution: "sibsutis", history: true, initData: "test-signed-data",
  } }]);
  const panel = a.elements.get("session-exams-block").innerHTML;
  assert.match(panel, /25.12.2026 · 13:00</);
  assert.match(panel, /Предэкзаменационная консультация/);
  assert.match(panel, /а.420 \(К.5\)/);
  assert.match(panel, /Прошедшие · 1/);
  assert.match(a.elements.get("study-exams").innerHTML, /Алгоритмы/);
});

test("an unavailable exam source does not trigger one request per date or show an empty session", async () => {
  const calls = [];
  const dates = Array.from({length: 7}, (_, i) => `${4 + i}.01.2027`.padStart(10, "0"));
  const a = app(url => {
    calls.push(url);
    return json({ days: {}, sessionUnavailable: dates });
  });
  a.run(`state.group = 'ИП-514'; state.institution = 'sibsutis';
    startOfToday = () => new Date(2027, 0, 4); state.selectedDate = startOfToday(); state.weekStart = startOfToday();`);
  await a.run("loadWeek()");
  assert.deepEqual(calls, ["/api/mini/schedule/range"]);
  assert.match(a.elements.get("schedule-list").innerHTML, /Расписание сессии временно недоступно/);
  assert.doesNotMatch(a.elements.get("schedule-list").innerHTML, /Событий сессии пока нет/);
});

test("the NGMU hospital form uses the selected lesson and belongs to its own head student", async () => {
  const a = app();
  a.run(`state.institution = "ngmu"; state.group = "ЛД-317";
    state.roles = { badge: "gold", institution: "ngmu", group: "ЛД-318" };
    state.selectedDate = new Date(2026, 9, 23); state.weekStart = mondayOf(state.selectedDate);
    state.lessonsByDay[key(state.selectedDate)] = [{ name:"ПВБ", type:"Практическое занятие", start:"13:30", end:"17:00", note:NGMU_MISSING_CLINICAL_LOCATION }];
    renderSchedule();`);
  const schedule = a.elements.get("schedule-list");
  assert.doesNotMatch(schedule.innerHTML, /Указать место/);
  a.run('state.roles.group = "ЛД-317"; renderSchedule()');
  assert.match(schedule.innerHTML, /Указать место/);
  schedule.handlers.click({ target: {
    closest: selector => selector === "[data-ngmu-location]" ? { dataset: { ngmuLocation: "0" } } : null
  }});
  const form = a.elements.get("lessons-body");
  assert.match(form.innerHTML, /Больница, адрес или аудитория/);
  assert.doesNotMatch(form.innerHTML, /lf-name/);
  assert.equal(a.run('lessonsEditor.draft.date + " " + lessonsEditor.draft.start'), "2026-10-23 13:30");
  a.elements.get("lf-room").value = "ГКБ №1";
  a.run("readLessonDraft()");
  assert.equal(a.run("lessonsEditor.draft.name"), "ПВБ");
  assert.equal(a.run("lessonsEditor.draft.room"), "ГКБ №1");
});

test("responses from a previously selected group cannot replace current lessons", async () => {
  let resolveOld;
  const a = app(async (_url, options) => {
    const { group } = JSON.parse(options.body);
    if (group === "A") return new Promise(resolve => { resolveOld = resolve; });
    return json({ lessons: [{ name: "Group B" }] });
  });
  a.run("state.group = 'A'; renderSchedule = renderHome = () => {};");
  const old = a.run("loadDay(startOfToday())");
  a.run("state.group = 'B'; state.scheduleVersion++; state.lessonsByDay = {};");
  await a.run("loadDay(startOfToday())");
  resolveOld(json({ lessons: [{ name: "Group A" }] }));
  await old;
  assert.equal(a.run("state.lessonsByDay[key(startOfToday())][0].name"), "Group B");
});

test("duplicate schedule requests share a single fetch", async () => {
  let resolveFetch, count = 0;
  const a = app(async () => { count++; return new Promise(resolve => { resolveFetch = resolve; }); });
  a.run("state.group = 'A'; renderSchedule = renderHome = () => {};");
  const first = a.run("loadDay(startOfToday())");
  const second = a.run("loadDay(startOfToday())");
  assert.equal(count, 1);
  resolveFetch(json({ lessons: [] }));
  await Promise.all([first, second]);
});

test("a stalled schedule fetch times out, clears pending state and can retry", async () => {
  let count = 0, expire;
  const a = app(async (_url, { signal }) => {
    if (++count > 1) return json({ lessons: [{ name: "Recovered" }] });
    return new Promise((_resolve, reject) => signal.addEventListener("abort", () => reject(new Error("aborted"))));
  });
  a.context.setTimeout = (callback, delay) => { if (delay === 20000) expire = callback; return 1; };
  a.run("state.group = 'A'; renderSchedule = renderHome = () => {};");
  const pending = a.run("loadDay(startOfToday())");
  expire();
  await pending;
  assert.equal(a.run("scheduleRequests.size"), 0);
  assert.equal(a.run("state.lessonsByDay[key(startOfToday())]"), undefined);
  assert.match(a.run("state.scheduleErrors[key(startOfToday())]"), /не ответил вовремя/);
  await a.run("loadDay(startOfToday())");
  assert.equal(a.run("state.lessonsByDay[key(startOfToday())][0].name"), "Recovered");
});

test("the request deadline includes a stalled response body", async () => {
  let expire, bodyStarted;
  const readingBody = new Promise(resolve => { bodyStarted = resolve; });
  const a = app(async (_url, { signal }) => ({ ok: true, json: () => new Promise((_resolve, reject) => {
    signal.addEventListener("abort", () => reject(new Error("body aborted")));
    bodyStarted();
  }) }));
  a.context.setTimeout = callback => { expire = callback; return 1; };
  const pending = a.run("api('schedule', {})");
  await readingBody;
  expire();
  await assert.rejects(pending, /не ответил вовремя/);
});

test("week requests include Sunday and today's home schedule", async () => {
  const dates = [];
  const a = app(async (_url, options) => { dates.push(JSON.parse(options.body).date); return json({ lessons: [] }); });
  a.run("state.group = 'A'; state.weekStart = new Date(2020, 0, 6); renderSchedule = renderHome = () => {};");
  await a.run("loadWeek()");
  assert.ok(dates.includes("12.01.2020"));
  assert.ok(dates.includes(a.run("ddmmyyyy(startOfToday())")));
});

test("map places use signed mini endpoint even if the city file is unavailable", async () => {
  const requests = [];
  const a = app(async (url, options) => {
    requests.push({ url, options });
    if (url.includes("geojson")) throw new Error("city unavailable");
    return json({ items: [{ id: "building" }] });
  });
  a.run("renderPlaceControls = () => {};");
  await a.run("loadMapData()");
  assert.equal(requests[0].url, "/api/mini/places");
  assert.equal(JSON.parse(requests[0].options.body).initData, "test-signed-data");
  assert.equal(a.run("state.places[0].id"), "building");
});

test("chosen university shows initial grades form without a group or saved EIOS login", async () => {
  const a = app(async url => json(url.endsWith("session") ? { user: {}, link: {}, group: "" }
    : url.endsWith("institutions") ? { items: [{ id: "sibsutis", features: ["grades"] }] } : { groups: [] }));
  a.run("state.institution = 'sibsutis'; loadMapData = async () => {};");
  await a.run("boot()");
  assert.ok(a.elements.get("eios-load"));
});

const turn = () => new Promise(resolve => setImmediate(resolve));
const deferred = () => { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; };

test("schedule cache rejects the same group in another university and expired individual days", () => {
  const a = app();
  a.run("state.group = 'A'; state.institution = 'nstu';");
  const today = a.run("key(startOfToday())");
  const makeCache = (institution, updatedAt = Date.now()) => JSON.stringify({
    institution, group: "A", days: { [today]: [{ name: "Cached" }] }, updatedAt: { [today]: updatedAt },
  });
  a.storage.set(a.run("SCHEDULE_CACHE_KEY"), makeCache("sibsutis"));
  a.run("loadScheduleCache()");
  assert.equal(a.run("Object.keys(state.lessonsByDay).length"), 0);
  a.storage.set(a.run("SCHEDULE_CACHE_KEY"), makeCache("nstu", Date.now() - 4 * 24 * 3600000));
  a.run("loadScheduleCache()");
  assert.equal(a.run("Object.keys(state.lessonsByDay).length"), 0);
  a.storage.set(a.run("SCHEDULE_CACHE_KEY"), makeCache("nstu"));
  a.run("loadScheduleCache()");
  assert.equal(a.run("state.lessonsByDay[key(startOfToday())][0].name"), "Cached");
});

test("late schedule replies from another university with the same group are ignored", async () => {
  const old = deferred();
  const a = app(async (_url, options) => JSON.parse(options.body).institution === "sibsutis"
    ? old.promise : json({ lessons: [{ name: "NSTU" }] }));
  a.run("state.group = 'A'; state.institution = 'sibsutis'; renderSchedule = renderHome = () => {};");
  const pending = a.run("loadDay(startOfToday())");
  a.run("state.institution = 'nstu';");
  await a.run("loadDay(startOfToday())");
  old.resolve(json({ lessons: [{ name: "Wrong university" }] }));
  await pending;
  assert.equal(a.run("state.lessonsByDay[key(startOfToday())][0].name"), "NSTU");
});

test("offline revalidation preserves cached lessons and retries when the connection returns", async () => {
  let offline = true, requests = 0;
  const a = app(async () => { requests++; if (offline) throw new Error("offline"); return json({ lessons: [{ name: "Updated" }] }); });
  a.run("state.group = 'A'; state.lessonsByDay[key(startOfToday())] = [{ name: 'Cached', start: '09:00', end: '10:30' }];");
  await a.run("loadDay(startOfToday())");
  assert.match(a.elements.get("schedule-list").innerHTML, /Cached/);
  assert.doesNotMatch(a.elements.get("schedule-list").innerHTML, /Расписание не загрузилось/);
  offline = false;
  await a.run("loadDay(startOfToday())");
  assert.equal(a.run("state.lessonsByDay[key(startOfToday())][0].name"), "Updated");
  await a.run("loadDay(startOfToday())");
  assert.equal(requests, 2, "fresh responses can be reused for one minute");
});

test("cache saves are coalesced and refreshing one day does not renew old dates", () => {
  const a = app();
  a.run(`state.group = 'A'; state.institution = 'nstu';
    state.lessonsByDay.old = []; state.scheduleUpdatedAt.old = Date.now() - 13 * 3600000;
    for (let i = 0; i < 40; i++) {
      const day = key(addDays(startOfToday(), i)); state.lessonsByDay[day] = [];
      state.scheduleUpdatedAt[day] = Date.now(); saveScheduleCache();
    }`);
  assert.equal(a.writes.length, 0);
  a.run("flushScheduleCache()");
  assert.equal(a.writes.length, 1);
  const cache = JSON.parse(a.storage.get(a.run("SCHEDULE_CACHE_KEY")));
  assert.equal(cache.institution, "nstu");
  assert.equal(Object.keys(cache.days).length, 35);
  assert.equal(cache.days.old, undefined);
});

test("a week is loaded by one range request; only days missing from it fall back to two parallel day requests", async () => {
  let active = 0, peak = 0;
  const ranges = [], days = [];
  const a = app((url, options) => {
    const body = JSON.parse(options.body);
    if (url.endsWith("schedule/range")) {
      const pending = deferred();
      ranges.push({ ...body, resolve: value => pending.resolve(json(value)) });
      return pending.promise;
    }
    const pending = deferred();
    active++; peak = Math.max(peak, active);
    days.push({ ...body, resolve: () => { active--; pending.resolve(json({ lessons: [] })); } });
    return pending.promise;
  });
  // «Сегодня» внутри этой недели — иначе главной понадобился бы отдельный запрос за сегодня.
  a.run("state.group = 'A'; state.weekStart = new Date(2020, 0, 6); state.selectedDate = new Date(2020, 0, 10); renderSchedule = renderHome = () => {}; startOfToday = () => new Date(2020, 0, 10);");
  const first = a.run("loadWeek()");
  const second = a.run("loadWeek()");
  assert.equal(first, second);
  assert.equal(ranges.length, 1);
  assert.deepEqual([ranges[0].start, ranges[0].end], ["06.01.2020", "12.01.2020"]);
  // Пока неделя едет, клик по дню не шлёт второй запрос.
  a.run("loadDay(new Date(2020, 0, 8))");
  assert.equal(days.length, 0);
  const got = {};
  for (const d of ["06", "07", "08", "09", "10"]) got[`${d}.01.2020`] = [{ name: d }];
  ranges[0].resolve({ days: got });
  await turn(); await turn();
  assert.equal(days.length, 2);
  assert.equal(active, 2);
  days.forEach(d => d.resolve());
  await first;
  assert.equal(peak, 2);
  assert.deepEqual(days.map(d => d.date).sort(), ["11.01.2020", "12.01.2020"]);
  assert.equal(a.run("Object.keys(state.lessonsByDay).length"), 7);
});

test("changing context aborts old schedule requests and never stores cancellation as an error", async () => {
  let aborted = 0;
  const a = app((_url, { signal }) => new Promise((_resolve, reject) => {
    signal.addEventListener("abort", () => { aborted++; reject(new Error("aborted")); });
  }));
  a.run("state.group = 'A'; renderSchedule = renderHome = () => {};");
  const pending = a.run("loadDay(startOfToday())");
  a.run("state.institution = 'nstu'; resetSchedule()");
  await pending;
  assert.equal(aborted, 1);
  assert.equal(a.run("scheduleRequests.size"), 0);
  assert.equal(a.run("Object.keys(state.scheduleErrors).length"), 0);
});

test("week completions do not redraw unrelated visible days", async () => {
  const a = app(async () => json({ lessons: [] }));
  a.run(`state.group = 'A'; state.selectedDate = new Date(2020, 0, 10); state.weekStart = mondayOf(state.selectedDate);
    let homeRenders = 0, scheduleRenders = 0;
    renderHome = () => homeRenders++; renderSchedule = () => scheduleRenders++;`);
  await a.run("loadWeek()");
  assert.equal(a.run("homeRenders"), 1);
  assert.equal(a.run("scheduleRenders"), 1);
});

test("group fetching does not reuse another university's pending request or accept its late response", async () => {
  const old = deferred(), fresh = deferred(), requests = [];
  const a = app((_url, options) => {
    const institution = JSON.parse(options.body).institution;
    requests.push({ institution, signal: options.signal });
    return institution === "sibsutis" ? old.promise : fresh.promise;
  });
  a.run("state.institution = 'sibsutis';");
  const first = a.run("ensureGroups()");
  a.run("state.institution = 'nstu';");
  const second = a.run("ensureGroups()");
  assert.equal(requests.length, 2);
  assert.equal(requests[0].signal.aborted, true);
  fresh.resolve(json({ groups: [{ name: "NSTU-1" }] }));
  await second;
  old.resolve(json({ groups: [{ name: "SIB-1" }] }));
  await first;
  assert.equal(a.run("state.groups[0].name"), "NSTU-1");
});

test("first launch sends one institutions request and does not wait for it to start the session", async () => {
  const institutions = deferred(), calls = [];
  const a = app(url => {
    calls.push(url);
    return url.endsWith("institutions") ? institutions.promise : Promise.resolve(json({ user: {}, link: {}, group: "" }));
  });
  const boot = a.run("boot()");
  await turn();
  assert.equal(calls.filter(x => x.endsWith("institutions")).length, 1);
  assert.equal(calls.filter(x => x.endsWith("session")).length, 1);
  await boot;
  institutions.resolve(json({ items: [] }));
  await turn();
});

test("home startup fetches no map data and shows the visible day before a slow session", async () => {
  const session = deferred(), calls = [];
  const a = app(url => {
    calls.push(url);
    if (url.endsWith("session")) return session.promise;
    return Promise.resolve(json(url.endsWith("schedule") ? { lessons: [{ name: "Visible now" }] }
      : url.endsWith("institutions") ? { items: [] } : { exams: [] }));
  // Часы зафиксированы: тест про старт главной, а не про сессию. В СибГУТИ с 23 декабря по 29 января
  // домашний список показывает только события сессии, и на настоящих часах «Visible now» отфильтровывался.
  }, { now: new Date(2026, 8, 23, 9, 0).getTime(), storage: { "timora.institution": "sibsutis", "timora.group": "A" } });
  const boot = a.run("boot()");
  await turn();
  assert.match(a.elements.get("schedule-list").innerHTML, /Visible now/);
  assert.ok(calls.filter(x => x.endsWith("schedule")).length > 1, "week prefetch can proceed while session is pending");
  session.resolve(json({ user: {}, link: {}, group: "A" }));
  await boot;
  await turn();
  assert.equal(calls.filter(x => x.includes("places") || x.includes("geojson")).length, 0);
});

test("a stalled VK bridge init does not block the shared app startup", async () => {
  const calls = [];
  const a = app(async url => { calls.push(url); return json(url.endsWith("institutions") ? { items: [] } : { user: {}, link: {} }); },
    { search: "?vk_user_id=123&sign=test", vkBridge: { send: () => new Promise(() => {}) } });
  const boot = a.run("boot()");
  await turn();
  assert.ok(calls.some(x => x.endsWith("session")));
  await boot;
});

test("a late shared-profile group cannot be inserted into another institution", async () => {
  const pending = deferred();
  const a = app(() => pending.promise);
  a.run("state.institution = 'sibsutis';");
  const session = a.run("refreshSession()");
  a.run("state.institution = 'nstu'; resetSchedule();");
  pending.resolve(json({ user: {}, link: {}, group: "SIB-1" }));
  await session;
  assert.equal(a.run("state.group"), "");
});

test("saving a group never delays schedule loading and rapid saves retain the latest choice", async () => {
  const firstSave = deferred(), calls = [];
  const a = app(async (url, options) => {
    const body = JSON.parse(options.body);
    calls.push({ url, ...body });
    if (url.endsWith("group") && body.group === "A") return firstSave.promise;
    return json(url.endsWith("schedule") ? { lessons: [] } : { groups: [], exams: [] });
  });
  a.run("state.institution = 'nstu'; renderProfile = renderHome = renderSchedule = renderStudy = () => {};");
  const first = a.run("chooseGroup('A')");
  await turn();
  assert.ok(calls.some(x => x.url.endsWith("schedule")), "schedule cannot wait for the group save");
  const second = a.run("chooseGroup('B')");
  await turn();
  firstSave.resolve(json({ ok: true }));
  await Promise.all([first, second]);
  await a.run("groupSave");
  assert.deepEqual(calls.filter(x => x.url.endsWith("group")).map(x => x.group), ["A", "B"]);
});

test("choosing the same group again retries a failed profile save", async () => {
  let saves = 0;
  const a = app(async url => {
    if (url.endsWith("/group")) {
      saves++;
      return saves === 1 ? new Response('{"detail":"Временная ошибка"}', { status: 503 }) : json({ ok: true });
    }
    return json(url.endsWith("/schedule") ? { lessons: [] } : { exams: [] });
  });
  a.run("state.institution = 'nstu'; renderProfile = renderHome = renderSchedule = renderStudy = () => {};");
  await a.run("chooseGroup('A')");
  await a.run("groupSave");
  assert.equal(saves, 1);
  await a.run("chooseGroup('A')");
  await a.run("chooseGroup('A')");
  assert.equal(saves, 2);
});

test("rapid tab changes cannot reactivate an earlier tab on a later animation frame", () => {
  const a = app();
  a.run("showTab('schedule'); showTab('home');");
  while (a.frames.length) a.frames.shift()();
  assert.equal(a.elements.get("screen-home").classList.contains("active"), true);
  assert.equal(a.elements.get("screen-schedule").classList.contains("active"), false);
});

test("concurrent map consumers share one places and one geometry request", async () => {
  const calls = [];
  const a = app(async url => { calls.push(url); return json(url.endsWith("geojson") ? { features: [] } : { items: [] }); });
  a.run("renderPlaceControls = () => {};");
  await Promise.all([a.run("loadMapData()"), a.run("loadMapData()")]);
  await a.run("loadMapData()");
  assert.deepEqual(calls, ["/api/mini/places", "/app/data/novosibirsk.geojson"]);
});

test("session and exam retries share pending requests and old exams are discarded on university change", async () => {
  const session = deferred(), exams = deferred(), calls = [];
  const a = app((url, { signal }) => { calls.push({ url, signal }); return url.endsWith("session") ? session.promise : exams.promise; });
  a.run("state.group = 'A'; state.institution = 'sibsutis';");
  const firstSession = a.run("refreshSession()"), secondSession = a.run("refreshSession()");
  const firstExams = a.run("loadExams()"), secondExams = a.run("loadExams()");
  assert.equal(firstSession, secondSession);
  assert.equal(firstExams, secondExams);
  assert.equal(calls.length, 2);
  a.run("state.institution = 'nstu'; resetSchedule();");
  assert.equal(calls.find(x => x.url.endsWith("exams")).signal.aborted, true);
  session.resolve(json({ user: {}, link: {} }));
  exams.resolve(json({ exams: [{ discipline: "Wrong institution" }] }));
  await Promise.all([firstSession, firstExams]);
  assert.equal(a.run("state.exams.length"), 0);
});

test("changing weeks aborts the obsolete range request", async () => {
  const calls = [];
  const a = app((_url, options) => {
    const pending = deferred();
    const call = { ...JSON.parse(options.body), signal: options.signal, resolve: value => pending.resolve(json(value)) };
    calls.push(call);
    options.signal.addEventListener("abort", () => call.resolve({ days: {} }));
    return pending.promise;
  });
  a.run("state.group = 'A'; state.selectedDate = new Date(2020, 0, 10); state.weekStart = mondayOf(state.selectedDate); renderSchedule = renderHome = () => {};");
  const oldWeek = a.run("loadWeek()");
  a.run("state.selectedDate = new Date(2020, 0, 17); state.weekStart = mondayOf(state.selectedDate);");
  const newWeek = a.run("loadWeek()");
  const ranges = () => calls.filter(c => c.start);
  assert.equal(ranges()[0].signal.aborted, true);
  await oldWeek;
  assert.equal(ranges().length, 2);
  assert.equal(ranges()[1].start, "13.01.2020");
  const days = {};
  for (let d = 13; d <= 19; d++) days[`${d}.01.2020`] = [];
  ranges()[1].resolve({ days });
  calls.filter(c => !c.start).forEach(c => c.resolve({ lessons: [] }));   // отдельный запрос за «сегодня»
  await newWeek;
  // Старая неделя не догружается по дням после отмены.
  assert.ok(calls.every(c => !c.date || !c.date.endsWith(".01.2020") || c.date >= "13.01.2020"));
});

test("late grades success or failure cannot change a new request after switching universities twice", async t => {
  for (const failed of [false, true]) await t.test(failed ? "late failure" : "late success", async () => {
    const old = deferred(), fresh = deferred(), requests = [];
    const a = app((url, options) => {
      if (!url.endsWith("grades")) return Promise.resolve(json({ groups: [] }));
      const body = JSON.parse(options.body);
      requests.push({ login: body.login, signal: options.signal });
      // Deliberately let a cancelled transport return: the context guard must hold too.
      return body.login === "old-login" ? old.promise : fresh.promise;
    });
    a.run(`state.institution = 'sibsutis'; state.institutions = [
      { id: 'sibsutis', short: 'СибГУТИ', features: ['grades'] },
      { id: 'nstu', short: 'НГТУ', features: [] }]; renderProfile = () => {}; renderStudy();`);
    a.elements.get("eios-login").value = "old-login";
    a.elements.get("eios-pass").value = "old-draft";
    const first = a.run("loadGrades()");
    await a.run("chooseInstitution('nstu')");
    assert.equal(requests[0].signal.aborted, true);
    assert.equal(a.run("state.gradesLoading"), false);
    await a.run("chooseInstitution('sibsutis')");
    a.elements.get("eios-login").value = "new-login";
    a.elements.get("eios-pass").value = "new-draft";
    const second = a.run("loadGrades()");
    const button = a.elements.get("eios-load"), password = a.elements.get("eios-pass");
    const message = a.elements.get("toast").textContent;
    old.resolve(failed ? new Response(JSON.stringify({ detail: "Old failure" }), { status: 401 })
      : json({ grades: [{ discipline: "Old grades", value: "2" }] }));
    await first;
    assert.equal(a.run("state.grades.length"), 0);
    assert.equal(a.run("state.eios"), null);
    assert.equal(a.run("state.gradesLoading"), true, "old finally must not unlock the new request");
    assert.equal(a.elements.get("eios-load"), button);
    assert.equal(button.disabled, true);
    assert.equal(a.elements.get("eios-pass"), password);
    assert.equal(password.value, "new-draft");
    assert.equal(a.elements.get("toast").textContent, message);
    fresh.resolve(json({ grades: [{ discipline: "Current grades", value: "5" }] }));
    await second;
    assert.equal(a.run("state.grades[0].discipline"), "Current grades");
    assert.equal(a.run("state.eios.login"), "new-login");
    assert.equal(a.run("state.gradesLoading"), false);
  });
});

test("editing the EIOS login cancels pending grades without clearing the new draft", async () => {
  const pending = deferred();
  let signal;
  const a = app((_url, options) => { signal = options.signal; return pending.promise; });
  a.run("state.institution = 'sibsutis'; renderStudy();");
  const login = a.elements.get("eios-login"), password = a.elements.get("eios-pass");
  login.value = "old-login"; password.value = "old-draft";
  const request = a.run("loadGrades()");
  login.value = "new-login"; password.value = "new-draft";
  login.handlers.input({ target: login });
  assert.equal(signal.aborted, true);
  assert.equal(a.run("state.gradesLoading"), false);
  assert.equal(a.elements.get("eios-load").disabled, false);
  pending.resolve(json({ grades: [{ discipline: "Old account" }] }));
  await request;
  assert.equal(a.run("state.grades.length"), 0);
  assert.equal(a.elements.get("eios-login"), login);
  assert.equal(password.value, "new-draft");
});

// ── Ответы сервера ────────────────────────────────────────────────────────────

const plain = value => JSON.parse(JSON.stringify(value));

test("api errors carry the HTTP status and code for screens", async () => {
  const a = app(async () => new Response(JSON.stringify({ detail: "Сервис недоступен", code: "down" }), { status: 503 }));
  const result = await a.run(`api("schedule").then(() => null, e => ({ status: e.status, code: e.code, message: e.message }))`);
  assert.deepEqual(plain(result), { status: 503, code: "down", message: "Сервис недоступен" });
});

// ── Пары по подгруппам ────────────────────────────────────────────────────────

const splitLesson = {
  start: "09:50", end: "11:25", name: "Объектно-ориентированное программирование", type: "Практические занятия",
  room: "а.422 (К.5) / а.419 (К.1)",
  teachers: ["Сороковых Дарья Анатольевна", "Бублей Дмитрий Александрович"],
  subgroups: [
    { subgroup: "Подгруппа 1", teachers: ["Сороковых Дарья Анатольевна"], room: "а.422 (К.5)" },
    { subgroup: "Подгруппа 2", teachers: ["Бублей Дмитрий Александрович"], room: "а.419 (К.1)" },
  ],
};

test("schedule shows each subgroup with its own teacher and room", () => {
  const a = app();
  a.context.splitLesson = splitLesson;
  a.run("state.group = 'ИП-514'; state.lessonsByDay[key(state.selectedDate)] = [splitLesson]; renderSchedule()");
  const html = a.elements.get("schedule-list").innerHTML;
  assert.match(html, /Подгруппа 1<\/span> · ауд\. а\.422 \(К\.5\)/);
  assert.match(html, /Подгруппа 2<\/span> · ауд\. а\.419 \(К\.1\)/);
  assert.match(html, /Сороковых Дарья Анатольевна/);
  assert.match(html, /Бублей Дмитрий Александрович/);
  // Общая строка с обоими кабинетами не дублирует подгруппы.
  assert.doesNotMatch(html, /а\.422 \(К\.5\) \/ а\.419/);
});

test("home shows subgroup rooms for the next lesson and in today's list", () => {
  const a = app(undefined, { now: new Date(2026, 8, 23, 9, 0).getTime() });
  a.context.splitLesson = splitLesson;
  a.run("state.group = 'ИП-514'; state.lessonsByDay[key(startOfToday())] = [splitLesson]; renderHome()");
  const next = a.elements.get("home-next").innerHTML;
  assert.match(next, /Подгруппа 1<\/span> · ауд\. а\.422 \(К\.5\)/);
  assert.match(next, /Бублей Дмитрий Александрович/);
  const today = a.elements.get("home-today").innerHTML;
  assert.match(today, /Подгруппа 2<\/span> · ауд\. а\.419 \(К\.1\)/);
});

test("home keeps a cancelled class in today's schedule without offering attendance", () => {
  const a = app(undefined, { now: Date.UTC(2026, 8, 23, 3, 30) });
  a.run(`state.group = 'ИП-514'; state.lessonsByDay[key(startOfToday())] = [
    {start:"10:15", end:"11:50", name:"Математика", status:"canceled", teachers:[]},
  ]; renderHome();`);
  assert.match(a.elements.get("home-next").innerHTML, /Все пары сегодня отменены/);
  assert.match(a.elements.get("home-today").innerHTML, /Отменена/);
  assert.equal(a.run("state.heroLesson"), null);
});

test("ordinary lessons keep the room next to the type", () => {
  const a = app();
  a.run(`state.group = 'ИП-514'; state.lessonsByDay[key(state.selectedDate)] = [
    { start: "13:45", end: "15:20", name: "Математика", type: "Лекционные занятия", room: "а.218 (К.1)", teachers: ["Трофимов В. К."] },
  ]; renderSchedule()`);
  const html = a.elements.get("schedule-list").innerHTML;
  assert.match(html, /Лекционные занятия<\/span> · ауд\. а\.218 \(К\.1\)/);
  assert.doesNotMatch(html, /subgroup/);
});

test("lesson kind, cancellation and university note are shown", () => {
  const a = app();
  a.run(`state.group = '251д'; state.lessonsByDay[key(state.selectedDate)] = [
    { start: "12:00", end: "13:30", name: "Правоохранительные органы", type: "Семинар", kind: "seminar",
      status: "canceled", note: "25.09 семинара не будет", room: "201/2", teachers: ["Юань В.Л."] },
    { start: "13:40", end: "15:10", name: "История России", type: "Лекция", kind: "lecture",
      note: "онлайн: https://example.ktalk.ru/abc", room: "онлайн", teachers: [] },
    { start: "15:30", end: "17:00", name: "Физкультура", type: "Занятие", kind: "<img src=x>", teachers: [] },
  ]; renderSchedule()`);
  const html = a.elements.get("schedule-list").innerHTML;
  assert.match(html, /class="kind-dot kind-seminar"[^>]*>Семинар/);
  assert.match(html, /lesson canceled/);
  assert.match(html, /<span class="badge crit">Отменена<\/span>/);
  assert.match(html, /25\.09 семинара не будет/);
  assert.match(html, /data-external="https:\/\/example\.ktalk\.ru\/abc"/);
  // Неизвестный смысл типа не попадает в разметку как класс.
  assert.match(html, /class="kind-dot"[^>]*>Занятие/);
  assert.doesNotMatch(html, /<img src=x>/);
});

// ── Настройки и вкладка «Учёба» ───────────────────────────────────────────────

test("windows and lesson countdown are on by default", () => {
  const a = app();
  assert.equal(a.run("settings.windows"), true);
  assert.equal(a.run("settings.lessonCountdown"), true);
});

test("a switch turned off by the student stays off", () => {
  const a = app(undefined, { storage: { "timora.windows": "0", "timora.lessonCountdown": "0" } });
  assert.equal(a.run("settings.windows"), false);
  assert.equal(a.run("settings.lessonCountdown"), false);
});

test("study tab no longer offers EIOS courses", () => {
  const a = app();
  assert.equal(a.elements.get("eios-row"), undefined);
  assert.equal(a.elements.get("screen-eios"), undefined);
  assert.equal(a.run("typeof openEiosScreen"), "undefined");
});

// ── Оценки без повторного ввода пароля ────────────────────────────────────────

test("grades remember the password by default and then refresh without typing", async () => {
  const requests = [];
  const a = app(async (url, options) => { requests.push(JSON.parse(options.body)); return json({ grades: [], saved: true }); });
  a.run("renderStudy()");
  assert.equal(a.elements.get("eios-remember").checked, true);
  a.elements.get("eios-login").value = "student";
  a.elements.get("eios-pass").value = "secret";
  await a.elements.get("eios-load").handlers.click({ type: "click" });
  assert.equal(requests[0].remember, true);
  assert.equal(a.run("state.eios.saved"), true);
  assert.match(a.elements.get("eios-block").innerHTML, /Пароль сохранён — оценки обновляются без ввода/);
  // «Обновить оценки» больше не просит пароль: запрос уходит с сохранённым.
  await a.run("refreshGrades()");
  assert.deepEqual([requests[1].login, requests[1].password, requests[1].remember], ["student", "", false]);
});

test("unticked remember does not ask the server to keep the password", async () => {
  const requests = [];
  const a = app(async (url, options) => { requests.push(JSON.parse(options.body)); return json({ grades: [] }); });
  a.run("renderStudy()");
  a.elements.get("eios-login").value = "student";
  a.elements.get("eios-pass").value = "secret";
  a.elements.get("eios-remember").checked = false;
  await a.elements.get("eios-load").handlers.click({ type: "click" });
  assert.equal(requests[0].remember, false);
  assert.equal(a.run("state.eios.saved"), false);
});

// ── Слоты центрального баннера ───────────────────────────────────────────────

test("slot rotation interval comes from the server and survives reopening", () => {
  const a = app();
  assert.equal(a.run("promoRotate"), 10);
  a.run(`applyBanners([{ id: "a", image: "/a.jpg", link: "https://a.example", place: "main", slot: 1 },
                       { id: "b", image: "/b.jpg", link: "https://b.example", place: "main", slot: 2 }], false, 8)`);
  assert.equal(a.run("promoRotate"), 8);
  assert.equal(a.storage.get("timora.promo.rotate"), "8");
  const reopened = app(undefined, { storage: { "timora.promo.rotate": "8" } });
  assert.equal(reopened.run("promoRotate"), 8);
});

test("central slots loop forward: a copy of the first slot follows the last one", () => {
  const a = app();
  a.run("promoStart = 0");                       // первый слот выбирается случайно — для теста фиксируем
  a.run(`applyBanners([{ id: "a", image: "/a.jpg", link: "https://a.example", place: "main", slot: 1 },
                       { id: "b", image: "/b.jpg", link: "https://b.example", place: "main", slot: 2 }], false, 10)`);
  const html = a.elements.get("home-promo").innerHTML;
  assert.equal((html.match(/class="ad-slide/g) || []).length, 3);        // 1, 2 и копия 1
  assert.match(html, /ad-slide ad-clone" type="button" data-ad="a"/);
  assert.equal((html.match(/<i class/g) || []).length, 2);               // точек — по числу настоящих слотов
});

test("banner picks the dark image in the dark theme and the light one otherwise", () => {
  const a = app();
  const list = `[{ id: "a", image: "/api/mini/media/banners/0123456789abcdef.jpg",
                   imageDark: "/api/mini/media/banners/0123456789abcdefd.jpg", link: "https://a.example", place: "top", slot: 0 },
                 { id: "b", image: "/api/mini/media/banners/fedcba9876543210.jpg", link: "https://b.example", place: "main", slot: 1 }]`;
  a.run(`document.documentElement.setAttribute("data-theme", "light"); applyBanners(${list}, false, 5)`);
  assert.match(a.elements.get("home-promo-top").innerHTML, /0123456789abcdef\.jpg/);
  a.run(`document.documentElement.setAttribute("data-theme", "dark"); renderPromo()`);
  assert.match(a.elements.get("home-promo-top").innerHTML, /0123456789abcdefd\.jpg/);
  // У старого баннера тёмной версии нет — в тёмной теме остаётся светлая картинка.
  assert.match(a.elements.get("home-promo").innerHTML, /fedcba9876543210\.jpg/);
});

test("ads are shown only for their institutions, untargeted ones for everybody", () => {
  const a = app();
  const list = `[{ id: "all", image: "/all.jpg", link: "https://all.example", place: "main", slot: 1, institutions: [] },
                 { id: "nstu", image: "/nstu.jpg", link: "https://nstu.example", place: "main", slot: 2, institutions: ["nstu"] },
                 { id: "top", image: "/top.jpg", link: "https://top.example", place: "top", slot: 0, institutions: ["sibsutis", "kemsu"] },
                 { id: "old", image: "/old.jpg", link: "https://old.example", place: "main", slot: 3 }]`;
  a.run(`state.institution = "sibsutis"; applyBanners(${list}, false, 10)`);
  let main = a.elements.get("home-promo").innerHTML;
  assert.match(main, /data-ad="all"/);
  assert.match(main, /data-ad="old"/);                                    // старый баннер без поля — для всех
  assert.doesNotMatch(main, /data-ad="nstu"/);
  assert.match(a.elements.get("home-promo-top").innerHTML, /data-ad="top"/);
  a.run(`chooseInstitution("nstu")`);                                    // смена вуза — без нового запроса
  main = a.elements.get("home-promo").innerHTML;
  assert.match(main, /data-ad="nstu"/);
  assert.equal(a.elements.get("home-promo-top").innerHTML, "");
  assert.equal(a.run(`promoShown({ institutions: ["kemsu"] }, "kemsu")`), true);
  assert.equal(a.run(`promoShown({ institutions: ["kemsu"] }, "")`), false);
});

// ── Посещаемость: роль и подтверждение ────────────────────────────────────────

const rolesState = extra => ({ available: true, number: 1042, enabled: false, consent: false, badge: "none",
  verified: false, role: "student", request: "", note: "", lastName: "", firstName: "", middleName: "", group: "",
  blocked: false, approvers: 0, supportUrl: "https://t.me/support", ...extra });

test("attendance switch is offered only for SibGUTI", () => {
  const a = app();
  a.context.fresh = rolesState();
  a.run("state.institution = 'nstu'; state.roles = fresh; renderAttendance()");
  assert.equal(a.elements.get("attendance-row").hidden, true);
  a.run("state.institution = 'sibsutis'; renderAttendance()");
  assert.equal(a.elements.get("attendance-row").hidden, false);
  assert.equal(a.elements.get("attendance-block").hidden, true);        // выключено — блока нет
  assert.match(a.elements.get("profile-username").textContent, /ID 1042/);
});

test("first enabling asks for consent and sends it", async () => {
  const requests = [];
  const a = app(async (url, options) => {
    requests.push([String(url), JSON.parse(options.body)]);
    return json(rolesState({ enabled: true, consent: true }));
  });
  a.context.fresh = rolesState();
  a.run("state.institution = 'sibsutis'; state.roles = fresh; renderAttendance()");
  a.elements.get("attendance-row").handlers.click();
  assert.equal(requests.length, 0);                                      // сначала — лист согласия
  await a.elements.get("attendance-agree").handlers.click();
  await new Promise(resolve => setImmediate(resolve));
  assert.ok(requests[0][0].endsWith("/api/mini/roles/settings"));
  assert.deepEqual([requests[0][1].enabled, requests[0][1].consent], [true, true]);
  assert.equal(a.elements.get("attendance-block").hidden, false);
  assert.match(a.elements.get("attendance-block").innerHTML, /Кто вы в группе/);
});

test("application sends role, full name and group", async () => {
  const requests = [];
  const a = app(async (url, options) => {
    const body = JSON.parse(options.body);
    requests.push(body);
    return json(rolesState({ enabled: true, consent: true, request: body.role, lastName: body.lastName,
      firstName: body.firstName, middleName: body.middleName, group: "ИП-514" }));
  });
  a.context.fresh = rolesState({ enabled: true, consent: true });
  a.run("state.institution = 'sibsutis'; state.roles = fresh; attendance.role = 'starosta'; renderAttendance()");
  a.elements.get("att-last").value = "Иванов";
  a.elements.get("att-first").value = "Иван";
  a.elements.get("att-middle").value = "Иванович";
  a.elements.get("att-group").value = "ип-514";
  await a.run("sendAttendance()");
  assert.deepEqual([requests[0].role, requests[0].lastName, requests[0].firstName, requests[0].middleName, requests[0].group],
                   ["starosta", "Иванов", "Иван", "Иванович", "ип-514"]);
  const html = a.elements.get("attendance-block").innerHTML;
  assert.match(html, /Заявка на роль старосты/);
  assert.match(html, /Я староста группы ИП-514, мой ID в Timora 1042/);
});

test("verified starosta gets a gold badge and the cabinet", async () => {
  const a = app(async () => json({ group: "ИП-514", role: "starosta",
    requests: [{ userId: "u-2", number: 1043, fullName: "Петров Пётр", role: "student", badge: "none", request: "student", duplicate: true, self: false }],
    members: [] }));
  a.context.fresh = rolesState({ enabled: true, consent: true, verified: true, badge: "gold", role: "starosta",
    lastName: "Иванов", firstName: "Иван", group: "ИП-514" });
  a.run("state.institution = 'sibsutis'; state.roles = fresh; renderAttendance()");
  assert.equal(a.elements.get("profile-badge").hidden, false);
  assert.equal(a.elements.get("profile-badge").className, "verify-badge gold");
  assert.match(a.elements.get("attendance-block").innerHTML, /Староста группы ИП-514/);
  assert.match(a.elements.get("attendance-block").innerHTML, /Кабинет старосты/);
  await a.run("loadStarosta()");
  const requests = a.elements.get("starosta-requests").innerHTML;
  assert.match(requests, /Петров Пётр/);
  assert.match(requests, /уже подтверждено у другого аккаунта/);
  assert.match(requests, /data-decide="u-2"/);
});

// ── Кабинет старосты: журнал и список группы ─────────────────────────────────

const overview = extra => ({ group: "ИП-514", role: "starosta", isStarosta: true, scheme: "plus_minus",
  schemes: { plus_minus: "+ был", n: "н", check: "✓" }, subgroups: ["Подгруппа 1"], members: [],
  subjects: [{ id: 11, discipline: "ООП", type: "Практические занятия", subgroup: "Подгруппа 1", tracked: true, held: 2, total: 16 }],
  roster: [{ id: 1, fullName: "Иванов Иван", subgroup: "Подгруппа 1", linked: true, badge: "blue" }], ...extra });

test("cabinet asks for the group list before journals", async () => {
  const a = app(async () => json(overview({ roster: [] })));
  await a.run("loadCabinet()");
  assert.match(a.elements.get("cab-journal").innerHTML, /Сначала загрузите список группы/);
});

test("cabinet lists tracked subjects with held classes", async () => {
  const a = app(async () => json(overview()));
  await a.run("loadCabinet()");
  const html = a.elements.get("cab-journal").innerHTML;
  assert.match(html, /ООП/);
  assert.match(html, /Практика · Подгруппа 1/);
  assert.match(html, /2 из 16/);
  assert.match(html, /data-cab-export="0"/);
});

test("journal cell cycles the mark and saves it", async () => {
  const requests = [];
  const a = app(async (url, options) => {
    const body = JSON.parse(options.body);
    requests.push([String(url), body]);
    if (String(url).endsWith("/att/journal")) {
      return json({ subject: { id: 11, discipline: "ООП", type: "Практические занятия", subgroup: "Подгруппа 1", tracked: true },
        scheme: "plus_minus", columns: [{ date: "2026-09-16", start: "09:50" }], upcoming: 0,
        students: [{ id: 1, fullName: "Иванов Иван", subgroup: "Подгруппа 1", marks: [""], percent: null }] });
    }
    return json({ status: body.status, percent: 100 });
  });
  a.run("cab.overview = " + JSON.stringify(overview()));
  await a.run("openSubject(11)");
  assert.match(a.elements.get("cab-journal").innerHTML, /16\.09<br>09:50/);
  a.run("fakeCell = { dataset: { row: '0', col: '0' }, className: '', textContent: '', parentElement: { lastElementChild: { textContent: '' } } }");
  await a.run("cycleCell(fakeCell)");
  assert.equal(a.run("fakeCell.textContent"), "+");
  assert.equal(a.run("fakeCell.parentElement.lastElementChild.textContent"), 100);
  const mark = requests.find(([url]) => url.endsWith("/att/mark"))[1];
  assert.deepEqual([mark.subjectId, mark.date, mark.start, mark.studentId, mark.status], [11, "2026-09-16", "09:50", 1, "present"]);
  await a.run("cycleCell(fakeCell)");
  assert.equal(a.run("fakeCell.textContent"), "−");
});

test("pasted list is previewed first and saved on confirmation", async () => {
  const requests = [];
  const a = app(async (url, options) => {
    const body = JSON.parse(options.body);
    requests.push([String(url), body]);
    if (String(url).endsWith("/att/roster/preview")) {
      return json({ rows: [{ fullName: "Петров Пётр", subgroup: "Подгруппа 2" }], skipped: ["Список группы"], subgroups: { "Подгруппа 2": 1 } });
    }
    return json({ ...overview(), counts: { added: 1, updated: 0, removed: 1, total: 1 } });
  });
  a.run("cab.overview = " + JSON.stringify(overview()) + "; cab.tab = 'roster'");
  await a.run("previewRoster('text', { text: 'Петров Пётр 2' })");
  const preview = a.elements.get("cab-roster").innerHTML;
  assert.match(preview, /Нашли 1 человека/);
  assert.match(preview, /пропущено: Список группы/);
  assert.match(preview, /их отметки сохранятся/);
  await a.run("saveRoster()");
  const save = requests.find(([url]) => url.endsWith("/att/roster/save"))[1];
  assert.deepEqual(save.rows, [{ fullName: "Петров Пётр", subgroup: "Подгруппа 2" }]);
  assert.equal(a.run("cab.preview"), null);
  assert.match(a.elements.get("toast").textContent, /новых 1, обновлено 0, убрано 1/);
});

test("scheme change is sent to the server", async () => {
  const requests = [];
  const a = app(async (url, options) => { requests.push(JSON.parse(options.body)); return json(overview({ scheme: "n" })); });
  a.run("cab.overview = " + JSON.stringify(overview()) + "; cab.tab = 'settings'; renderCabinet()");
  assert.match(a.elements.get("cab-settings").innerHTML, /Выбрано/);
  await a.run("saveCabinetSettings({ scheme: 'n' })");
  assert.equal(requests[0].scheme, "n");
  assert.equal(a.run("cab.overview.scheme"), "n");
});

// ── Отметка на паре и «Моя посещаемость» ─────────────────────────────────────

const NSK = (hour, minute) => Date.UTC(2026, 8, 23, hour - 7, minute);          // Новосибирск = UTC+7
const pythonLesson = { start: "10:15", end: "11:50", name: "Программирование на Python", type: "Лабораторные работы",
  room: "а.422 (К.5)", teachers: ["Петров С. В."] };
const myClass = extra => ({ subjectId: 11, name: pythonLesson.name, type: pythonLesson.type, subgroup: "Подгруппа 1",
  date: "2026-09-23", start: "10:15", end: "11:50", mode: "tap", opens: "2026-09-23T10:05", closes: "2026-09-23T10:35",
  open: true, status: "", markedBy: "", markedAt: null, ...extra });

function homeWithClass(a, entry) {
  a.context.fresh = rolesState({ enabled: true, consent: true, verified: true, badge: "blue", group: "ИП-514" });
  a.context.lesson = pythonLesson;
  a.context.att = { state: "ok", group: "ИП-514", classes: [entry] };
  a.run(`state.institution = 'sibsutis'; state.roles = fresh; state.group = 'ИП-514';
    state.lessonsByDay[key(startOfToday())] = [lesson]; state.att = att; checkin.loadedAt = Date.now(); renderHome()`);
  return a.elements.get("home-next");
}

const checkinButton = key => ({ dataset: { checkin: key }, disabled: false, textContent: "" });
const clickOn = target => ({ target: { closest: selector => selector === "[data-checkin]" ? target : null } });

test("home card offers check-in during the window and marks the student", async () => {
  const requests = [];
  const a = app(async (url, options) => { requests.push([String(url), JSON.parse(options.body)]); return json({ status: "present" }); },
    { now: NSK(10, 20) });
  const card = homeWithClass(a, myClass());
  assert.match(card.innerHTML, /data-checkin="11\|2026-09-23\|10:15"/);
  assert.match(card.innerHTML, /✋ Отметиться/);
  const button = checkinButton("11|2026-09-23|10:15");
  card.handlers.click(clickOn(button));
  assert.equal(button.disabled, true);                                   // пока ждём сервер, второй раз не нажать
  assert.equal(button.textContent, "Отмечаем…");
  await new Promise(resolve => setImmediate(resolve));
  await new Promise(resolve => setImmediate(resolve));
  const [url, { initData, ...body }] = requests[0];
  assert.ok(url.endsWith("/api/mini/att/checkin"));
  assert.deepEqual(body, { subjectId: 11, date: "2026-09-23", start: "10:15", code: "" });
  assert.match(card.innerHTML, /Вы отмечены на этой паре/);
  assert.doesNotMatch(card.innerHTML, /data-checkin/);
});

test("check-in button appears only inside the window and never in starosta mode", () => {
  const early = homeWithClass(app(undefined, { now: NSK(9, 50) }), myClass());
  assert.match(early.innerHTML, /Отметиться можно с 10:05/);
  assert.doesNotMatch(early.innerHTML, /data-checkin/);
  const late = homeWithClass(app(undefined, { now: NSK(10, 40) }), myClass());
  assert.match(late.innerHTML, /Отметка закрыта — если вы были, скажите старосте/);
  const starosta = homeWithClass(app(undefined, { now: NSK(10, 20) }), myClass({ mode: "starosta" }));
  assert.match(starosta.innerHTML, /посещаемость отмечает староста/);
  const marked = homeWithClass(app(undefined, { now: NSK(10, 20) }), myClass({ status: "absent" }));
  assert.match(marked.innerHTML, /Староста отметил: не был/);
  const other = homeWithClass(app(undefined, { now: NSK(10, 20) }), myClass({ name: "Английский язык" }));
  assert.doesNotMatch(other.innerHTML, /att-inline|data-checkin/);        // чужая пара — без кнопки
});

test("code mode opens the sheet, sends four digits and shows the server's answer", async () => {
  const requests = [];
  let answer = new Response(JSON.stringify({ detail: "Код не подошёл. Осталось попыток: 4." }), { status: 400 });
  const a = app(async (url, options) => { requests.push(JSON.parse(options.body)); return answer; }, { now: NSK(10, 20) });
  const card = homeWithClass(a, myClass({ mode: "code" }));
  assert.match(card.innerHTML, /Ввести код старосты/);
  card.handlers.click(clickOn(checkinButton("11|2026-09-23|10:15")));
  assert.equal(requests.length, 0);                                      // сначала — лист с кодом
  const sheet = a.elements.get("att-code-sheet");
  assert.equal(sheet.classList.contains("hidden"), false);
  const input = a.elements.get("att-code-input");
  input.value = "48 2";
  input.handlers.input({ target: input });
  assert.equal(input.value, "482");
  assert.equal(requests.length, 0);
  input.value = "48219";
  input.handlers.input({ target: input });
  assert.equal(input.value, "4821");
  await new Promise(resolve => setImmediate(resolve));
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(requests[0].code, "4821");
  assert.equal(a.elements.get("att-code-note").textContent, "Код не подошёл. Осталось попыток: 4.");
  assert.equal(sheet.classList.contains("hidden"), false);
  answer = json({ status: "present" });
  input.value = "4822";
  a.elements.get("att-code-ok").handlers.click();
  await new Promise(resolve => setImmediate(resolve));
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(requests[1].code, "4822");
  assert.equal(sheet.classList.contains("hidden"), true);
  assert.match(card.innerHTML, /Вы отмечены/);
});

test("my attendance explains why the journal is unavailable", async () => {
  const a = app(async () => json({ state: "not_in_roster" }));
  await a.run("loadMyStats()");
  assert.match(a.elements.get("myatt-list").innerHTML, /Вас нет в списке группы/);
});

test("my attendance shows percent and marks per subject", async () => {
  const a = app(async () => json({ state: "ok", group: "ИП-514", scheme: "plus_minus", subjects: [
    { subjectId: 11, discipline: "Программирование на Python", type: "Лабораторные работы", subgroup: "Подгруппа 1",
      held: 4, total: 16, present: 3, absent: 1, excused: 0, percent: 75,
      classes: [{ date: "2026-09-09", start: "10:15", status: "absent" }] },
    { subjectId: 13, discipline: "Математический анализ", type: "Лекционные занятия", subgroup: "",
      held: 7, total: 17, present: 4, absent: 3, excused: 0, percent: 57, classes: [] }] }));
  await a.run("loadMyStats()");
  const list = a.elements.get("myatt-list");
  assert.equal(a.elements.get("myatt-subtitle").textContent, "Группа ИП-514");
  assert.match(list.innerHTML, /75%/);
  assert.match(list.innerHTML, /myatt-pct low">57%/);                    // меньше 70% — красным
  assert.match(list.innerHTML, /был 3 · не был 1 · прошло 4 из 16/);
  assert.doesNotMatch(list.innerHTML, /09\.09/);                          // даты — по нажатию
  list.handlers.click({ target: { closest: () => ({ dataset: { myatt: "11" } }) } });
  assert.match(list.innerHTML, /class="absent">09\.09 −/);
});

test("starosta sees today's classes and a rotating code", async () => {
  const requests = [];
  const a = app(async (url, options) => {
    requests.push([String(url), JSON.parse(options.body)]);
    return json({ code: "0427", secondsLeft: 12, period: 30, present: 5, total: 12, open: true, closes: "2026-09-23T10:35" });
  }, { now: NSK(10, 20) });
  a.run("cab.overview = " + JSON.stringify(overview({ mode: "code", today: [
    { subjectId: 11, discipline: "ООП", type: "Практические занятия", subgroup: "Подгруппа 1", date: "2026-09-23",
      start: "10:15", end: "11:50", mode: "code", open: true, opens: "2026-09-23T10:05", closes: "2026-09-23T10:35", present: 5, total: 12 },
    { subjectId: 12, discipline: "Физика", type: "Лекционные занятия", subgroup: "", date: "2026-09-23",
      start: "12:20", end: "13:55", mode: "tap", open: false, opens: "2026-09-23T12:10", closes: "2026-09-23T12:40", present: 0, total: 20 },
  ] })) + "; cab.tab = 'journal'; renderCabinet()");
  const journal = a.elements.get("cab-journal").innerHTML;
  assert.match(journal, /data-code="11\|2026-09-23\|10:15"/);
  assert.match(journal, /Физика[\s\S]*отметились 0 из 20 · с 12:10/);
  await a.run("openCode(11, '2026-09-23', '10:15')");
  const [url, { initData, ...body }] = requests[0];
  assert.ok(url.endsWith("/api/mini/att/code"));
  assert.deepEqual(body, { subjectId: 11, date: "2026-09-23", start: "10:15" });
  const view = a.elements.get("cab-journal").innerHTML;
  assert.match(view, /code-digits" id="code-digits">0427/);
  assert.match(view, /Отметились 5 из 12/);
  assert.match(view, /Отметка открыта до 10:35/);
});

test("check-in mode is saved for the group and for one subject", async () => {
  const requests = [];
  const a = app(async (url, options) => { requests.push(JSON.parse(options.body)); return json(overview({ mode: "code" })); });
  a.run("cab.overview = " + JSON.stringify(overview({ mode: "tap", modes: { tap: "Просто отметиться", code: "Код в аудитории",
    starosta: "Отмечает только староста" } })) + "; cab.tab = 'settings'; renderCabinet()");
  const html = a.elements.get("cab-settings").innerHTML;
  assert.match(html, /data-mode="tap" role="radio" aria-checked="true"/);
  assert.match(html, /Студент вводит 4 цифры с вашего экрана/);
  await a.run("saveCabinetSettings({ mode: 'code' })");
  assert.equal(requests[0].mode, "code");
  assert.equal(a.run("cab.overview.mode"), "code");
});

// ── Отметка по геолокации ────────────────────────────────────────────────────

const K5 = { latitude: 55.017071, longitude: 82.949843, horizontal_accuracy: 14 };
const geoClass = extra => myClass({ mode: "geo", room: "а.422 (К.5)", place: "корпуса №5 (Б. Богаткова, 51)", radius: 75, ...extra });

function telegramLocation(a, { granted = true, data = K5 } = {}) {
  const calls = { settings: 0, init: 0 };
  a.context.Telegram.WebApp = {
    initData: "test-signed-data", isVersionAtLeast: v => Number(v) <= 8,
    LocationManager: {
      isInited: false, isLocationAvailable: true, isAccessRequested: true, isAccessGranted: granted,
      init(callback) { calls.init += 1; this.isInited = true; callback(); },
      getLocation(callback) { callback(granted ? data : null); },
      openSettings() { calls.settings += 1; },
    },
  };
  return calls;
}

const settle = async () => { for (let i = 0; i < 4; i += 1) await new Promise(resolve => setImmediate(resolve)); };

test("geo check-in asks Telegram for the location and sends it once", async () => {
  const requests = [];
  const a = app(async (url, options) => { requests.push(JSON.parse(options.body)); return json({ status: "present" }); },
    { now: NSK(10, 20) });
  const calls = telegramLocation(a);
  const card = homeWithClass(a, geoClass());
  assert.match(card.innerHTML, /📍 Отметиться/);
  assert.match(card.innerHTML, /Нужно быть у корпуса №5 \(Б\. Богаткова, 51\), не дальше 75 м/);
  const button = checkinButton("11|2026-09-23|10:15");
  card.handlers.click(clickOn(button));
  assert.equal(button.textContent, "Определяем, где вы…");
  await settle();
  assert.equal(calls.init, 1);
  const { initData, ...body } = requests[0];
  assert.deepEqual(body, { subjectId: 11, date: "2026-09-23", start: "10:15", code: "",
    lat: 55.017071, lon: 82.949843, accuracy: 14 });
  assert.match(card.innerHTML, /Вы отмечены на этой паре/);
});

test("denied location explains itself and opens Telegram settings", async () => {
  const requests = [];
  const a = app(async (url, options) => { requests.push(options); return json({}); }, { now: NSK(10, 20) });
  const calls = telegramLocation(a, { granted: false });
  const card = homeWithClass(a, geoClass());
  card.handlers.click(clickOn(checkinButton("11|2026-09-23|10:15")));
  await settle();
  assert.equal(requests.length, 0);                                      // без координат на сервер не идём
  assert.match(card.innerHTML, /att-inline warn">Нет доступа к геолокации/);
  assert.match(card.innerHTML, /data-att-geo-settings/);
  card.handlers.click({ target: { closest: selector => selector === "[data-att-geo-settings]" ? {} : null } });
  assert.equal(calls.settings, 1);
});

test("server refusal by distance stays on the card", async () => {
  const a = app(async () => new Response(JSON.stringify({ detail: "Вы примерно в 413 м от корпуса №5 (Б. Богаткова, 51)" }),
    { status: 400 }), { now: NSK(10, 20) });
  telegramLocation(a);
  const card = homeWithClass(a, geoClass());
  card.handlers.click(clickOn(checkinButton("11|2026-09-23|10:15")));
  await settle();
  assert.match(card.innerHTML, /Вы примерно в 413 м от корпуса №5/);
  assert.match(card.innerHTML, /data-checkin=/);                         // можно попробовать ещё раз
  assert.doesNotMatch(card.innerHTML, /data-att-geo-settings/);
});

test("VK location comes from the bridge", async () => {
  const requests = [];
  const bridge = { send: method => method === "VKWebAppGetGeodata"
    ? Promise.resolve({ available: 1, lat: 55.0171, long: 82.9498, accuracy: 20 }) : new Promise(() => {}) };
  const a = app(async (url, options) => { requests.push(JSON.parse(options.body)); return json({ status: "present" }); },
    { now: NSK(10, 20), search: "?vk_user_id=123&sign=test", vkBridge: bridge });
  const card = homeWithClass(a, geoClass());
  card.handlers.click(clickOn(checkinButton("11|2026-09-23|10:15")));
  await settle();
  const checkinRequest = requests.find(body => body.subjectId === 11);
  assert.deepEqual([checkinRequest.lat, checkinRequest.lon, checkinRequest.accuracy], [55.0171, 82.9498, 20]);
});

test("location and code together: location first, then the code sheet", async () => {
  const requests = [];
  const a = app(async (url, options) => { requests.push(JSON.parse(options.body)); return json({ status: "present" }); },
    { now: NSK(10, 20) });
  telegramLocation(a);
  const card = homeWithClass(a, geoClass({ mode: "geo_code" }));
  assert.match(card.innerHTML, /Отметиться с кодом/);
  card.handlers.click(clickOn(checkinButton("11|2026-09-23|10:15")));
  await settle();
  assert.equal(requests.length, 0);
  assert.equal(a.elements.get("att-code-sheet").classList.contains("hidden"), false);
  const input = a.elements.get("att-code-input");
  input.value = "5173";
  input.handlers.input({ target: input });
  await settle();
  assert.deepEqual([requests[0].code, requests[0].lat, requests[0].lon], ["5173", 55.017071, 82.949843]);
  assert.equal(a.elements.get("att-code-sheet").classList.contains("hidden"), true);
});

test("starosta picks the geolocation radius and sees who marked themselves", async () => {
  const requests = [];
  const a = app(async (url, options) => {
    const body = JSON.parse(options.body);
    requests.push([String(url), body]);
    if (String(url).endsWith("/att/journal")) {
      return json({ subject: { id: 11, discipline: "ООП", type: "Практические занятия", subgroup: "Подгруппа 1", tracked: true, mode: "" },
        scheme: "plus_minus", columns: [{ date: "2026-09-16", start: "09:50" }, { date: "2026-09-23", start: "09:50" }], upcoming: 0,
        students: [{ id: 1, fullName: "Иванов Иван", subgroup: "Подгруппа 1", marks: ["absent", "present"], via: ["", "geo:42"], percent: 50 }] });
    }
    return json(overview({ mode: "geo", radius: body.radius || 75, radii: [50, 75, 100] }));
  });
  a.run("cab.overview = " + JSON.stringify(overview({ mode: "geo", radius: 75, radii: [50, 75, 100],
    modes: { tap: "Просто отметиться", code: "Код в аудитории", geo: "По геолокации", geo_code: "Геолокация и код",
      starosta: "Отмечает только староста" } })) + "; cab.tab = 'settings'; renderCabinet()");
  const settings = a.elements.get("cab-settings").innerHTML;
  assert.match(settings, /Радиус геолокации/);
  assert.match(settings, /data-radius="75" class="on"/);
  assert.match(settings, /координаты — нет/);
  await a.run("saveCabinetSettings({ radius: 100 })");
  assert.equal(requests[0][1].radius, 100);
  assert.equal(a.run("cab.overview.radius"), 100);
  a.run("cab.tab = 'journal'");
  await a.run("openSubject(11)");
  const journal = a.elements.get("cab-journal").innerHTML;
  assert.match(journal, /class="cell m-present via"[^>]*title="По геолокации · 42 м от корпуса"/);
  assert.match(journal, /class="cell m-absent" data-row/);
  assert.match(journal, /отметился сам/);
  assert.match(journal, /data-subject-mode="geo_code"/);
});

// ── Личные заметки к парам ───────────────────────────────────────────────────

const labLesson = { start: "10:15", end: "11:50", name: "Программирование на Python", type: "Лабораторные работы", room: "а.422 (К.5)" };
const lectureLesson = { start: "12:20", end: "13:55", name: "Программирование на Python", type: "Лекционные занятия", room: "а.218 (К.1)" };
const savedNote = extra => ({ id: 5, date: "2026-09-23", start: "10:15", name: labLesson.name, type: labLesson.type,
  text: "Принести отчёт по лабе №3", updatedAt: 1, ...extra });

// Расписание на 8 недель вперёд: лаба по средам, в среду 30.09 — две лабы подряд, 07.10 лабы нет, 14.10 — снова.
const rangeDays = {
  "30.09.2026": [labLesson, { ...labLesson, start: "12:20", end: "13:55" }, lectureLesson],
  "07.10.2026": [lectureLesson],
  "14.10.2026": [{ ...labLesson, start: "08:30" }],
};

function notesApp(notes = [], extra = {}) {
  const requests = [];
  const a = app(async (url, options) => {
    const body = JSON.parse(options.body);
    const path = String(url).replace(/^.*\/api\/mini\//, "");
    requests.push([path, body]);
    if (path === "notes/list") return json({ notes });
    if (path === "schedule/range") return json({ days: rangeDays });
    if (path === "notes/save") return json({ note: { id: body.id || 9, date: body.date, start: body.start, name: body.name,
      type: body.type, text: body.text, updatedAt: 2 } });
    if (path === "notes/delete") return json({ ok: true });
    return json({});
  }, { now: NSK(9, 0), storage: { "timora.notes": "1" }, ...extra });
  a.context.lessons = [labLesson, lectureLesson];
  a.run("state.institution = 'sibsutis'; state.group = 'ИП-514'; state.lessonsByDay[key(startOfToday())] = lessons");
  return { a, requests };
}

test("notes are off by default and the switch turns them on", async () => {
  const { a, requests } = notesApp([], { storage: {} });
  a.run("renderSchedule(); renderSettings()");
  assert.doesNotMatch(a.elements.get("schedule-list").innerHTML, /data-note-add/);
  assert.equal(a.elements.get("notes-switch").classList.contains("on"), false);
  a.elements.get("notes-row").handlers.click();
  await settle();
  assert.equal(a.storage.get("timora.notes"), "1");
  assert.equal(a.elements.get("notes-switch").classList.contains("on"), true);
  assert.deepEqual(requests.find(([path]) => path === "notes/list")[1].group, "ИП-514");
  assert.match(a.elements.get("schedule-list").innerHTML, /data-note-add="0">📝 Заметка/);
});

test("notes show on their lesson, follow a moved lesson and keep orphans visible", async () => {
  const { a } = notesApp([
    savedNote(),
    savedNote({ id: 6, start: "12:00", name: lectureLesson.name, type: lectureLesson.type, text: "Лекцию перенесли" }),
    savedNote({ id: 7, start: "15:00", name: "Физкультура", type: "Практика", text: "Форма" }),
  ]);
  await a.run("loadNotes(true)");
  const html = a.elements.get("schedule-list").innerHTML;
  assert.match(html, /data-note-id="5">📝 Принести отчёт по лабе №3/);
  assert.match(html, /data-note-add="0">📝 Ещё заметка/);
  // Заметка к паре в 12:00 нашла пару с тем же названием и подсказывает, что время другое.
  assert.match(html, /data-note-id="6">📝 Лекцию перенесли<span class="note-moved">Писали к паре в 12:00/);
  assert.match(html, /которых в этот день уже нет[\s\S]*15:00 · Физкультура: Форма/);
  assert.match(a.elements.get("weekstrip").innerHTML, /has-note" data-date="2026-09-23"/);
  // Текст экранируется: заметка — это данные, а не разметка.
  a.run("notesState.list = [{ id: 8, date: '2026-09-23', start: '10:15', name: lessons[0].name, type: '', text: '<img src=x onerror=alert(1)>' }]; renderSchedule()");
  assert.match(a.elements.get("schedule-list").innerHTML, /&lt;img src=x onerror=alert\(1\)&gt;/);
});

test("new note offers this, the next and the one after, skipping a second lab the same day", async () => {
  const { a, requests } = notesApp();
  await a.run("loadNotes(true)");
  await a.run("openNoteSheet(key(startOfToday()), lessons[0])");
  const range = requests.find(([path]) => path === "schedule/range")[1];
  assert.deepEqual([range.start, range.end], ["24.09.2026", "18.11.2026"]);
  assert.equal(a.run("noteSheet.targets.map(t => t && t.date + ' ' + t.start).join(', ')"),
    "2026-09-23 10:15, 2026-09-30 10:15, 2026-10-14 08:30");
  const targets = a.elements.get("note-targets").innerHTML;
  assert.match(targets, /Эта пара<small>ср, 23\.09 · 10:15/);
  assert.match(targets, /Через одну<small>ср, 14\.10 · 08:30/);
  a.elements.get("note-targets").handlers.click({ target: { closest: () => ({ dataset: { noteTarget: "1" }, disabled: false }) } });
  a.elements.get("note-text").value = "  Сдать отчёт  ";
  await a.run("saveNote()");
  const [, body] = requests.find(([path]) => path === "notes/save");
  assert.deepEqual([body.id, body.date, body.start, body.name, body.type, body.text, body.group],
    [0, "2026-09-30", "10:15", labLesson.name, labLesson.type, "Сдать отчёт", "ИП-514"]);
  assert.equal(a.elements.get("note-sheet").classList.contains("hidden"), true);
  assert.match(a.elements.get("toast").textContent, /Заметка сохранена · ср, 30\.09 · 10:15/);
  assert.equal(a.run("notesState.list.length"), 1);
});

test("the lecture looks for the next lecture, not the next lab", async () => {
  const { a } = notesApp();
  await a.run("openNoteSheet(key(startOfToday()), lessons[1])");
  assert.equal(a.run("noteSheet.targets.slice(1).map(t => t && t.date).join(', ')"), "2026-09-30, 2026-10-07");
});

test("no next class in eight weeks disables the option", async () => {
  const { a } = notesApp();
  a.context.rare = { start: "08:30", end: "10:05", name: "Философия", type: "Лекционные занятия" };
  await a.run("openNoteSheet(key(startOfToday()), rare)");
  const targets = a.elements.get("note-targets").innerHTML;
  assert.match(targets, /Следующая<small>нет в расписании<\/small><\/button>/);
  assert.match(targets, /data-note-target="1" role="radio" aria-checked="false" class="" disabled/);
});

test("editing keeps the note id and delete asks once more", async () => {
  const { a, requests } = notesApp([savedNote()]);
  await a.run("loadNotes(true)");
  a.elements.get("schedule-list").handlers.click({ target: { closest: s => s === "[data-note-id]" ? { dataset: { noteId: "5" } } : null } });
  await settle();
  assert.equal(a.elements.get("note-text").value, "Принести отчёт по лабе №3");
  assert.equal(a.elements.get("note-delete").hidden, false);
  await a.run("deleteNote()");
  assert.equal(a.elements.get("note-delete").textContent, "Точно удалить?");
  assert.equal(requests.some(([path]) => path === "notes/delete"), false);
  await a.run("deleteNote()");
  assert.deepEqual(requests.find(([path]) => path === "notes/delete")[1].id, 5);
  assert.equal(a.run("notesState.list.length"), 0);
  assert.match(a.elements.get("toast").textContent, /Заметка удалена/);
});

test("home shows the note on the next lesson", async () => {
  const { a } = notesApp([savedNote()]);
  await a.run("loadNotes(true)");
  a.run("renderHome()");
  assert.match(a.elements.get("home-next").innerHTML, /data-note-id="5">📝 Принести отчёт по лабе №3/);
});

test("notes from another device switch the feature on unless it was turned off", async () => {
  const fresh = notesApp([savedNote()], { storage: {} }).a;
  await fresh.run("applyNotesCount(3)");
  assert.equal(fresh.run("settings.notes"), true);
  const declined = notesApp([savedNote()], { storage: { "timora.notes": "0" } }).a;
  await declined.run("applyNotesCount(3)");
  assert.equal(declined.run("settings.notes"), false);
});

// ── Синхронизация с приложением Timora ───────────────────────────────────────

function syncApp(storage = {}) {
  const requests = [];
  const a = app(async (url, options) => {
    const path = String(url).replace(/^.*\/api\/mini\//, "");
    const body = JSON.parse(options.body);
    requests.push([path, body]);
    if (path === "sync/avatar") return json({ avatar: { mime: "image/jpeg", data: "AAAA", version: 42 } });
    if (path === "sync/settings") return json({ settings: {} });
    return json({});
  }, { storage });
  return { a, requests };
}

test("newer settings from the account are applied without echoing back", async () => {
  const { a, requests } = syncApp({ "timora.sync.at.windows": "100", "timora.windows": "1" });
  a.run(`applySync({ settings: { windows: { value: false, at: 200 }, lessonCountdown: { value: false, at: 50 } },
    avatar: { version: 0 } })`);
  await settle();
  assert.equal(a.run("settings.windows"), false);
  assert.equal(a.storage.get("timora.windows"), "0");
  assert.equal(a.run("settings.lessonCountdown"), false);      // местной отметки не было — берём из аккаунта
  assert.equal(requests.filter(([path]) => path === "sync/settings").length, 0);
});

test("older account value loses to a newer local choice, and local choices seed the account", async () => {
  const { a, requests } = syncApp({ "timora.sync.at.windows": "500", "timora.windows": "0", "timora.lessonCountdown": "0" });
  a.run(`applySync({ settings: { windows: { value: true, at: 400 } }, avatar: { version: 0 } })`);
  await settle();
  assert.equal(a.run("settings.windows"), false);
  const pushed = requests.filter(([path]) => path === "sync/settings").map(([, body]) => body.changes);
  // Своя настройка без значения в аккаунте и более свежая своя — обе уходят в аккаунт.
  assert.deepEqual(pushed, [{ windows: false }, { lessonCountdown: false }]);
});

test("changing a setting sends it with the time of the change", async () => {
  const { a, requests } = syncApp();
  a.run("setWindows(false)");
  await settle();
  const [, body] = requests.find(([path]) => path === "sync/settings");
  assert.deepEqual(body.changes, { windows: false });
  assert.ok(body.at > 1_700_000_000);
});

// GRADE-PUSH-02: «Уведомлять о новых оценках» — это сообщение бота в Telegram/VK, а не пуш:
// формулировка и подсказка это называют прямо, тумблер шлёт gradeNotify в аккаунт.

test("the grade toggle speaks about the bot message and sends gradeNotify to the account", async () => {
  const markup = require("node:fs").readFileSync(require("node:path").join(__dirname, "index.html"), "utf8");
  const row = markup.match(/<div class="card compact[^"]*" id="gradenotify-row"[\s\S]*?<\/div>\s*<\/div>/)[0];
  assert.match(row, /Уведомлять о новых оценках/);
  assert.match(row, /Бот напишет в Telegram и ВК, когда в ЭИОС появится новая оценка/);
  const { a, requests } = syncApp();
  a.run("state.institution = 'sibsutis'; renderSettings()");
  const toggle = a.elements.get("gradenotify-row");
  assert.equal(a.run("settings.gradeNotify"), true);
  assert.equal(a.elements.get("gradenotify-switch").classList.contains("on"), true);
  await toggle.handlers.click();
  await settle();
  assert.equal(a.run("settings.gradeNotify"), false);
  assert.equal(a.elements.get("gradenotify-switch").classList.contains("on"), false);
  assert.equal(toggle.attributes["aria-checked"], "false");
  assert.equal(a.storage.get("timora.gradeNotify"), "0");
  const [, body] = requests.find(([path]) => path === "sync/settings");
  assert.deepEqual(body.changes, { gradeNotify: false });
  assert.ok(body.at > 1_700_000_000);
});

test("gradeNotify from the account switches the grade toggle off", async () => {
  const { a, requests } = syncApp({ "timora.gradeNotify": "1" });
  a.run("state.institution = 'sibsutis'");
  a.run(`applySync({ settings: { gradeNotify: { value: false, at: 500 } }, avatar: { version: 0 } })`);
  await settle();
  assert.equal(a.run("settings.gradeNotify"), false);
  assert.equal(a.elements.get("gradenotify-switch").classList.contains("on"), false);
  assert.equal(requests.filter(([path]) => path === "sync/settings").length, 0);   // свежее местное — не эхо
});

test("profile photo: account photo first, deleted photo is not replaced by the messenger one", async () => {
  const { a, requests } = syncApp();
  a.run("state.user = { firstName: 'Иван', photoUrl: 'https://t.me/i/userpic/320/a.jpg' }");
  a.run("applySync({ settings: {}, avatar: { version: 42, source: 'upload' } })");
  await settle();
  assert.ok(requests.some(([path]) => path === "sync/avatar"));
  assert.equal(a.run("state.avatarUrl"), "data:image/jpeg;base64,AAAA");
  assert.equal(a.elements.get("avatar").classList.contains("has-photo"), true);
  assert.match(a.storage.get("timora.avatar.v1"), /"version":42/);
  a.run("applySync({ settings: {}, avatar: { version: 43, source: 'removed' } })");
  await settle();
  assert.equal(a.run("state.avatarUrl"), "");
  assert.equal(a.elements.get("avatar").textContent, "И");
  a.run("state.sync.avatar = { version: 0, source: '' }; renderAvatar()");
  assert.equal(a.elements.get("avatar").classList.contains("has-photo"), true);   // фото из Telegram
});

test("app connection shows in accounts and the account institution skips the picker", () => {
  const { a } = syncApp();
  a.run("state.institution = 'sibsutis'; state.connected = { app: true }; renderAuthBlock()");
  assert.match(a.elements.get("auth-block").innerHTML, /Приложение Timora[\s\S]*Подключено/);
  a.run("state.institution = ''; adoptInstitution('nstu')");
  assert.equal(a.run("state.institution"), "nstu");
  assert.equal(a.storage.get("timora.institution"), "nstu");
});

test("VK profile photo comes from the bridge, skips the no-photo stub and is sent to the account", async () => {
  const requests = [];
  let photo = "https://vk.com/images/camera_200.png";
  const bridge = { send: method => method === "VKWebAppGetUserInfo"
    ? Promise.resolve({ photo_200: photo }) : new Promise(() => {}) };
  const a = app(async (url, options) => {
    requests.push([String(url).replace(/^.*\/api\/mini\//, ""), JSON.parse(options.body)]);
    return json({ ok: true, updated: true, version: 7 });
  }, { search: "?vk_user_id=123&sign=test", vkBridge: bridge });
  a.run("state.user = { firstName: 'Анна' }; state.sync = { avatar: { version: 0, source: '' }, settings: {} }; syncVKPhoto()");
  await settle();
  assert.equal(a.run("state.vkPhoto || ''"), "");                     // заглушку-фотоаппарат не берём
  assert.equal(requests.length, 0);
  photo = "https://sun9-1.userapi.com/s/v1/ig2/photo.jpg?size=200x200";
  a.run("vkPhotoAsked = false; syncVKPhoto()");
  await settle();
  assert.equal(a.run("state.vkPhoto"), photo);
  const [path, body] = requests.find(([p]) => p === "sync/avatar/source");
  assert.equal(body.url, photo);
  assert.equal(a.run("state.sync.avatar.source"), "vk");
});

test("Timora AI is removed from the mini app", () => {
  const fs = require("node:fs");
  const html = fs.readFileSync(`${__dirname}/index.html`, "utf8");
  const js = fs.readFileSync(`${__dirname}/app.js`, "utf8");
  assert.doesNotMatch(html, /data-tab="ai"|screen-ai|Timora AI/);
  assert.doesNotMatch(js, /api\("ai|\/api\/mini\/ai/);
  assert.match(fs.readFileSync(`${__dirname}/styles.css`, "utf8"), /grid-template-columns: repeat\(4, 1fr\)/);
});

test("optional modules load after the first paint and point at existing files", () => {
  const fs = require("node:fs");
  const html = fs.readFileSync(`${__dirname}/index.html`, "utf8");
  const js = fs.readFileSync(`${__dirname}/app.js`, "utf8");
  assert.doesNotMatch(html, /<script[^>]+(holidays|sheets|retakes)\.js/);
  const list = js.match(/const LATE_MODULES = \[([^\]]+)\]/)[1].match(/"([^"]+)"/g).map(s => s.slice(1, -1));
  assert.deepEqual(list.map(src => src.split("?")[0]), ["holidays.js", "sheets.js", "retakes.js", "floorplan-data.js", "floorplan.js"]);
  for (const src of list) assert.ok(fs.existsSync(`${__dirname}/${src.split("?")[0]}`), src);
});

test("theme choice: light and dark stick, system follows the messenger", () => {
  const a = app();
  a.run("renderThemeChoice()");          // в приложении это делает boot() → watchTheme()
  assert.equal(a.elements.get("theme-system").classList.contains("on"), true);
  a.run("setThemeChoice('dark')");
  assert.equal(a.run("document.documentElement.getAttribute('data-theme')"), "dark");
  assert.equal(a.run("localStorage.getItem('timora.theme')"), "dark");
  assert.equal(a.elements.get("theme-dark").classList.contains("on"), true);
  assert.equal(a.elements.get("theme-system").classList.contains("on"), false);
  assert.equal(a.elements.get("theme-note").textContent, "Всегда тёмная");
  a.run("setThemeChoice('light')");
  assert.equal(a.run("document.documentElement.getAttribute('data-theme')"), "light");
  a.run("setThemeChoice('system')");
  assert.equal(a.run("localStorage.getItem('timora.theme')"), null);
  assert.equal(a.run("document.documentElement.hasAttribute('data-theme')"), false);
  assert.match(a.elements.get("theme-note").textContent, /Telegram/);
  a.run("setThemeChoice('neon')");
  assert.equal(a.run("themeChoice()"), "system");
});

test("grade average uses the 0-2 scale and ignores checkpoints when a final grade exists", () => {
  const a = app();
  a.run(`state.grades = [
    { discipline: "Матанализ", controlType: "Контрольная точка", value: "0" },
    { discipline: "Матанализ", controlType: "Контрольная точка", value: "1" },
    { discipline: "Матанализ", controlType: "Экзамен", value: "2" },
    { discipline: "Физика", controlType: "Контрольная точка", value: "1" },
  ]; renderStudy();`);
  // Матанализ: экзамен есть → точки (0 и 1) в средний не входят, средний = 2.
  // Физика: экзамена нет → берётся точка, средний = 1. Общий средний = (2+1)/2 = 1.5.
  assert.equal(a.elements.get("study-average").textContent, "1.50");
  assert.match(a.elements.get("study-subjects").innerHTML, /Матанализ[\s\S]*?2\.0/);
  assert.match(a.elements.get("study-subjects").innerHTML, /Физика[\s\S]*?1\.0/);
});

test("grades can be filtered by semester and by academic year", () => {
  const a = app();
  a.run(`state.grades = [
    { discipline: "Матанализ", controlType: "Экзамен", value: "2", sourceTitle: "1 семестр 2025/2026" },
    { discipline: "Физика", controlType: "Экзамен", value: "1", sourceTitle: "1 семестр 2025/2026" },
    { discipline: "История", controlType: "Экзамен", value: "0", sourceTitle: "2 семестр 2025/2026" },
  ]; renderStudy();`);
  const filterHtml = a.elements.get("study-period-filter").innerHTML;
  assert.match(filterHtml, /Всё время/);
  assert.match(filterHtml, /1 семестр 2025\/2026/);
  assert.match(filterHtml, /2 семестр 2025\/2026/);
  // Карточка на «Учёбе» — за всё время; период выбирают на экране «Оценки», там же средний балл периода.
  assert.equal(a.elements.get("study-average").textContent, "1.00");
  a.run(`studyFilter = { kind: "period", value: "1 семестр 2025/2026" }; renderStudy();`);
  assert.equal(a.elements.get("study-average").textContent, "1.00");
  assert.match(a.elements.get("grades-subtitle").textContent, /1\.50/);
  a.run(`studyFilter = { kind: "year", value: "2025/2026" }; renderStudy();`);
  assert.match(a.elements.get("grades-subtitle").textContent, /1\.00/);
});

test("join link fills the group code and the form sends it", async () => {
  const requests = [];
  const a = app(async (url, options) => {
    requests.push([url.split("/").pop(), JSON.parse(options.body)]);
    return json({ number: 1001, enabled: true, verified: true, badge: "blue", group: "ИП-514", joined: true });
  }, { search: "?join=482915" });
  a.run("state.institution = 'sibsutis'; state.roles = { number: 1001, enabled: true, consent: true, verified: false, request: '' }");
  const form = a.run("attendanceForm(state.roles)");
  assert.match(form, /id="att-code"[^>]*value="482915"/);
  assert.match(form, />Вступить в группу</);
  a.run("renderAttendance()");
  a.elements.get("att-last").value = "Петров";
  a.elements.get("att-first").value = "Иван";
  a.elements.get("att-code").value = "482915";
  await a.run("sendAttendance()");
  const [, body] = requests.find(([path]) => path === "apply");
  assert.equal(body.code, "482915");
  assert.equal(body.group, "");
  assert.match(a.elements.get("toast").textContent, /подтверждены в группе ИП-514/);
});

test("starosta notes: read-only for classmates, editable for the starosta", () => {
  const a = app();
  a.run(`state.group = "ИП-514"; settings.groupNotes = true; settings.notes = false;
    notesState.shared = [{ id: 3, date: "2026-09-30", start: "10:15", name: "Физика", type: "", text: "Контрольная", shared: true, author: "Староста · Иванов И." }];
    notesState.canShare = false;`);
  const lesson = { start: "10:15", name: "Физика", type: "" };
  const html = a.run(`lessonNotesHtml(${JSON.stringify(lesson)}, notesState.shared, 0)`);
  assert.match(html, /<div class="note-block shared" data-group-note-id="3">/);
  assert.match(html, /Староста · Иванов И\./);
  assert.doesNotMatch(html, /data-note-add/, "classmate without private notes cannot add notes");
  a.run("notesState.canShare = true");
  const own = a.run(`lessonNotesHtml(${JSON.stringify(lesson)}, notesState.shared, 0)`);
  assert.match(own, /<button type="button" class="note-block shared" data-group-note-id="3">/);
  assert.match(own, /data-note-add="0"/);
  a.run("settings.groupNotes = false");
  assert.equal(a.run("visibleNotes().length"), 0);
});

test("invite card shows the code and escapes it", () => {
  const a = app();
  const html = a.run(`inviteCard({ code: "123456", group: "ИП-514" })`);
  assert.match(html, /123 456/);
  assert.equal(a.run(`inviteCard(null)`), "");
  assert.match(a.run(`inviteText({ code: "123456", group: "ИП-514" })`), /код группы: 123456/);
});

test("certificates: history shows stages, ordering sends the exact type and amount", async () => {
  const requests = [];
  const a = app(async (url, options) => {
    const body = JSON.parse(options.body);
    requests.push([url.split("/api/mini/").pop(), body]);
    if (url.endsWith("certificates/order")) {
      return json({ ok: true, items: [{ id: "9", text: body.type, amount: String(body.amount), created: "25.09.2026", status: "Новая", stage: "submitted" }] });
    }
    return json({ items: [{ id: "5", text: "По месту требования", amount: "2", created: "20.09.2026", status: "Готова к выдаче", stage: "ready" }],
      types: ["По месту требования", "Результаты сессии"], maxAmount: 4 });
  });
  await a.run("loadCertificates(false)");
  const history = a.elements.get("certs-history").innerHTML;
  assert.match(history, /cert-badge ready">Готова</);
  assert.match(history, /от 20\.09\.2026 · 2 экз\./);
  assert.match(history, /<i class="on" style="--i:2"><\/i><i class="" style="--i:3">/);
  a.run(`certs.selected = "Результаты сессии"; certs.amount = 3;`);
  await a.run("orderCertificate()");
  const [, body] = requests.find(([path]) => path === "certificates/order");
  assert.deepEqual([body.type, body.amount], ["Результаты сессии", 3]);
  assert.equal(a.run("certs.open"), "9");
  assert.equal(a.run("certs.selected"), "");
  assert.match(a.elements.get("certs-history").innerHTML, /Заявка принята/);
});

test("bot keyboard switch sends the institution and follows the server state", async () => {
  const requests = [];
  const a = app(async (url, options) => {
    requests.push({ url, body: JSON.parse(options.body) });
    return json({ enabled: requests.length === 1 });
  });
  a.run("state.institution = 'sibsutis'; renderBotKeys()");
  assert.equal(a.elements.get("botkeys-row").hidden, false);
  await a.elements.get("botkeys-row").handlers.click({ type: "click" });
  assert.match(requests[0].url, /\/botkeys$/);
  assert.equal(requests[0].body.enabled, true);
  assert.equal(requests[0].body.institution, "sibsutis");
  assert.equal(a.run("botKeys.enabled"), true);
  assert.equal(a.elements.get("botkeys-row").attributes["aria-checked"], "true");
  await a.elements.get("botkeys-row").handlers.click({ type: "click" });
  assert.equal(requests[1].body.enabled, false);
  assert.equal(a.run("botKeys.enabled"), false);
});

test("session state turns the bot keyboard switch on", () => {
  const a = app();
  a.run("applyBotKeys({ enabled: true }); renderBotKeys()");
  assert.equal(a.elements.get("botkeys-switch").classList.contains("on"), true);
  a.run("applyBotKeys(undefined); renderBotKeys()");
  assert.equal(a.run("botKeys.enabled"), true);
});

// ── «Войти через Timora» ─────────────────────────────────────────────────────

test("connect link opens the consent sheet and sends the decision", async () => {
  const calls = [];
  const a = app(async (url, options) => {
    const body = JSON.parse(options.body);
    calls.push([url, body]);
    if (url.endsWith("/connect/info")) {
      return json({ code: "ABCD-EF23", app: "Бот расписания", scopeTitles: ["имя, группа и вуз", "оценки из ЭИОС"] });
    }
    if (url.endsWith("/connect/decide")) return json({ code: "ABCD-EF23", app: "Бот расписания", allowed: body.allow });
    return json({});
  }, { search: "?connect=abcd-ef23" });
  assert.equal(a.run("CONNECT_CODE"), "ABCD-EF23");
  await a.run("openConnectFromLink()");
  assert.equal(a.elements.get("connect-sheet").classList.contains("hidden"), false);
  assert.match(a.elements.get("connect-heading").textContent, /«Бот расписания» просит доступ/);
  assert.match(a.elements.get("connect-scopes").innerHTML, /оценки из ЭИОС/);
  await a.run("decideConnect(true)");
  const decide = calls.find(([url]) => url.endsWith("/connect/decide"));
  assert.deepEqual([decide[1].code, decide[1].allow], ["ABCD-EF23", true]);
  assert.equal(a.elements.get("connect-sheet").classList.contains("hidden"), true);
  assert.match(a.elements.get("toast").textContent, /вернитесь в «Бот расписания»/);
  assert.equal(a.run(`cleanConnectCode("bad")`), "");
});

test("connected apps list can revoke access", async () => {
  let items = [{ id: "g1", app: "Сайт группы", scopeTitles: ["расписание вашей группы"] }];
  const a = app(async (url, options) => {
    if (url.endsWith("/connections/revoke")) { items = []; return json({ ok: true, items }); }
    if (url.endsWith("/connections")) return json({ items });
    return json({});
  });
  await a.run("openConnections()");
  assert.match(a.elements.get("connections-list").innerHTML, /Сайт группы/);
  await a.run("renderConnections([])");
  assert.match(a.elements.get("connections-list").innerHTML, /не давали доступ/);
});

// ── Свайпы по расписанию ─────────────────────────────────────────────────────

function swipeOn(a, { from = [200, 300], to = [100, 305], target = null } = {}) {
  const screen = a.elements.get("screen-schedule");
  const t = target || { closest: () => null };
  screen.handlers.touchstart({ touches: [{ clientX: from[0], clientY: from[1] }], target: t });
  screen.handlers.touchmove({ touches: [{ clientX: to[0], clientY: to[1] }], target: t });
  screen.handlers.touchend({ changedTouches: [{ clientX: to[0], clientY: to[1] }], target: t });
}

test("swiping the lessons switches days and the week at its edges", () => {
  const a = app(async () => json({ lessons: [] }), { now: new Date(2026, 9, 7, 12, 0).getTime() });   // среда, 7 октября
  a.run("state.group = ''; state.selectedDate = new Date(2026, 9, 7); state.weekStart = mondayOf(state.selectedDate)");
  swipeOn(a);                                                          // влево — следующий день
  assert.equal(a.run("key(state.selectedDate)"), "2026-10-08");
  swipeOn(a, { from: [100, 300], to: [220, 290] });                    // вправо — предыдущий
  assert.equal(a.run("key(state.selectedDate)"), "2026-10-07");
  a.run("state.selectedDate = new Date(2026, 9, 11)");                 // воскресенье
  swipeOn(a);
  assert.equal(a.run("key(state.selectedDate)"), "2026-10-12");        // понедельник следующей недели
  assert.equal(a.run("key(state.weekStart)"), "2026-10-12");
  swipeOn(a, { from: [100, 300], to: [220, 300] });                    // назад через край — прошлая неделя
  assert.equal(a.run("key(state.selectedDate)"), "2026-10-11");
  assert.equal(a.run("key(state.weekStart)"), "2026-10-05");
});

test("vertical scrolling, short moves and screen edges do not switch the day", () => {
  const a = app(async () => json({ lessons: [] }));
  a.run("state.group = ''; state.selectedDate = new Date(2026, 9, 7); state.weekStart = mondayOf(state.selectedDate)");
  swipeOn(a, { from: [200, 300], to: [150, 450] });                    // в основном вниз — это прокрутка
  swipeOn(a, { from: [200, 300], to: [170, 300] });                    // слишком коротко
  swipeOn(a, { from: [10, 300], to: [200, 300] });                     // от края экрана — системный жест
  assert.equal(a.run("key(state.selectedDate)"), "2026-10-07");
});

test("swiping the week strip switches whole weeks", () => {
  const a = app(async () => json({ lessons: [] }));
  a.run("state.group = ''; state.selectedDate = new Date(2026, 9, 7); state.weekStart = mondayOf(state.selectedDate)");
  swipeOn(a, { target: { closest: selector => (selector.includes("#weekstrip") ? {} : null) } });
  assert.equal(a.run("key(state.selectedDate)"), "2026-10-14");
  assert.equal(a.run("key(state.weekStart)"), "2026-10-12");
});

test("trackpad swipe switches one day per gesture and ignores vertical scrolling", t => {
  let now = 1_000_000;
  const a = app(async () => json({ lessons: [] }));
  const realNow = Date.now;
  a.context.Date.now = () => now;
  t.after(() => { Date.now = realNow; });
  a.run("state.group = ''; state.selectedDate = new Date(2026, 9, 7); state.weekStart = mondayOf(state.selectedDate)");
  const screen = a.elements.get("screen-schedule");
  const wheelEvent = (dx, dy = 0) => ({ deltaX: dx, deltaY: dy, ctrlKey: false, preventDefault() {}, target: { closest: () => null } });
  screen.handlers.wheel(wheelEvent(2, 40));                          // вертикальная прокрутка — мимо
  for (let i = 0; i < 6; i++) { now += 16; screen.handlers.wheel(wheelEvent(20)); }
  assert.equal(a.run("key(state.selectedDate)"), "2026-10-08");      // один жест — один день
  for (let i = 0; i < 20; i++) { now += 16; screen.handlers.wheel(wheelEvent(15)); }   // инерция того же жеста
  assert.equal(a.run("key(state.selectedDate)"), "2026-10-08");
  now += 600;                                                        // новый жест — вправо
  for (let i = 0; i < 6; i++) { now += 16; screen.handlers.wheel(wheelEvent(-20)); }
  assert.equal(a.run("key(state.selectedDate)"), "2026-10-07");
});

test("swipe hint is shown once on the schedule tab", () => {
  const a = app();
  a.run(`showTab("schedule")`);
  assert.match(a.elements.get("toast").textContent, /листать свайпом/);
  a.elements.get("toast").textContent = "";
  a.run(`showTab("home"); showTab("schedule")`);
  assert.equal(a.elements.get("toast").textContent, "");
});

test("control deadlines and checkpoints stay out of final averages", () => {
  // 14.10: «Контрольный срок 1/2» не считался промежуточным и тянул вниз средний балл предмета.
  const a = app(async () => json({}));
  const checkpoint = name => a.run(`isCheckpointGrade(${JSON.stringify({ controlType: name })})`);
  ["Контрольная точка 1", "Контрольный срок 2", "КС1", "кт 3", "Рубежный контроль", "Текущий контроль"]
    .forEach(name => assert.equal(checkpoint(name), true, name));
  ["Экзамен", "Зачёт", "Дифференцированный зачёт", "Курсовая работа", "Промежуточная аттестация", "Кс-практика"]
    .forEach(name => assert.equal(checkpoint(name), false, name));
  const grades = [
    { discipline: "Физика", controlType: "Контрольный срок 1", value: "0" },
    { discipline: "Физика", controlType: "Экзамен", value: "2" },
  ];
  const finals = a.run(`effectiveGrades(${JSON.stringify(grades)}).map(g => g.controlType).join("|")`);
  assert.equal(finals, "Экзамен");
});

test("study tables survive refresh errors and the list follows the current group", async () => {
  const { readFileSync } = require("node:fs");
  let fail = false;
  const a = app(async (url, options) => {
    if (!String(url).endsWith("/sheets/list")) return json({ canEdit: false });
    if (fail) return new Response("{}", { status: 503 });
    const { group } = JSON.parse(options.body);
    return json({ sheets: [{ id: group, title: `Ведомость ${group}`, match: "" }] });
  });
  const attach = node => Object.assign(node, {
    appendChild(item) { this.children.push(item); },
    append(...items) { this.children.push(...items); },
    replaceChildren(...items) { this.children = items; },
  });
  const document = a.context.document;
  const create = document.createElement;
  document.createElement = tag => attach(create(tag));
  const list = attach(a.elements.get("sheets-list"));
  const text = node => [node.textContent, ...node.children.map(text)].join(" ");
  a.run(readFileSync(`${__dirname}/sheets.js`, "utf8"));

  await a.run('state.group = "Г-1"; TimoraSheets.load()');
  assert.match(text(list), /Ведомость Г-1/);
  fail = true;
  await a.run("TimoraSheets.load(true)");
  assert.match(text(list), /Ведомость Г-1/);
  assert.match(text(list), /Повторить/);
  fail = false;
  await a.run('state.group = "Г-2"; TimoraSheets.load()');
  assert.match(text(list), /Ведомость Г-2/);
  assert.doesNotMatch(text(list), /Ведомость Г-1/);
});

test("New Year gives the current lesson a Santa timer at its real progress", () => {
  const { readFileSync } = require("node:fs");
  const at = Date.parse("2026-12-24T02:30:00Z");
  const a = app(undefined, {
    now: at,
    storage: { "timora.holiday": '{"on":true,"mode":"manual","pick":"newyear"}' },
  });
  const document = a.context.document;
  const marker = { dataset: {} };
  const values = new Map();
  const track = {
    dataset: { start: "540", end: "600" },
    querySelector: () => marker,
    classList: { contains: () => false },
    style: { setProperty: (key, value) => values.set(key, value) },
    setAttribute: (key, value) => values.set(key, value),
  };
  const originalGet = document.getElementById;
  document.getElementById = id => id.startsWith("holiday-header-") ? null : originalGet(id);
  document.querySelector = selector => selector === "#screen-home.active .seasonal-timer" ? track : null;
  document.documentElement.style.setProperty = (key, value) => values.set(key, value);
  document.documentElement.toggleAttribute = () => {};
  const create = document.createElement;
  const schedule = a.elements.get("screen-schedule");
  schedule.prepend = child => { child.isConnected = true; schedule.children.unshift(child); };
  document.createElement = tag => {
    const node = create(tag);
    node.style.setProperty = (key, value) => { node.style[key] = value; };
    node.appendChild = child => node.children.push(child);
    node.remove = () => { schedule.children = schedule.children.filter(child => child !== node); };
    return node;
  };
  a.run(readFileSync(`${__dirname}/holidays.js`, "utf8"));
  a.run("TimoraHolidays.render()");

  assert.match(marker.src, /holiday\/santa_sleigh\.png/);
  assert.equal(values.get("--lesson-percent"), "50.000%");
  assert.equal(values.get("aria-valuenow"), "50");
  assert.equal(schedule.children.length, 1);
  assert.equal(schedule.children[0].children.length, 9);
  a.run("TimoraHolidays.render()");
  assert.equal(schedule.children.length, 1);
  a.run("TimoraHolidays.update({ on: false })");
  assert.equal(schedule.children.length, 0);
  const holidays = a.context.TimoraHolidays;
  assert.equal(holidays.list.length, 3);
  const active = (year, month, day) => holidays.automatic(new Date(year, month - 1, day, 12))?.holiday.id;
  assert.equal(active(2026, 11, 24), undefined);
  assert.equal(active(2026, 11, 25), "newyear");
  assert.equal(active(2026, 12, 1), "newyear");
  assert.equal(active(2027, 1, 12), "newyear");
  assert.equal(active(2027, 1, 13), undefined);
  assert.equal(active(2026, 10, 24), "halloween");
  assert.equal(active(2026, 11, 5), "halloween");
  assert.equal(active(2026, 11, 6), undefined);
  assert.equal(active(2027, 4, 25), "easter");
  assert.equal(active(2027, 5, 7), "easter");
  assert.equal(active(2027, 5, 8), undefined);
});

test("rolling schedule day advances Today without losing a manually selected date", () => {
  const a = app(undefined, { now: Date.parse("2026-11-24T10:00:00Z") });
  assert.equal(a.run("rollScheduleDay(new Date(2026, 10, 25))"), true);
  assert.equal(a.run("key(state.selectedDate)"), "2026-11-25");
  a.run("state.selectedDate = new Date(2026, 10, 20)");
  assert.equal(a.run("rollScheduleDay(new Date(2026, 10, 26))"), true);
  assert.equal(a.run("key(state.selectedDate)"), "2026-11-20");
  assert.equal(a.run("rollScheduleDay(new Date(2026, 10, 26))"), false);
});

test("invalid schedule times do not count as midnight or the current class", () => {
  const a = app();
  for (const time of [":00", "24:00", "09:60", "-1:15", "9:5x"]) {
    assert.equal(a.run(`minutesOf(${JSON.stringify(time)})`), null);
  }
  assert.equal(a.run("minutesOf('00:00')"), 0);
  assert.equal(a.run("minutesOf('9:05')"), 545);
});

test("the download offer persists across launches until explicitly dismissed", () => {
  const anonymous = app();
  const offer = anonymous.elements.get("app-download-offer");
  offer.hidden = true;
  anonymous.run("showDownloadOffer()");
  assert.equal(offer.hidden, true);
  anonymous.run("state.user = { id: 17 }; showDownloadOffer()");
  assert.equal(offer.hidden, false);
  const key = "timora.download-offer.dismissed.v2.telegram.17";
  assert.equal(anonymous.storage.get(key), undefined);
  const nextLaunch = app(undefined, { storage: { "timora.download-offer.v1.telegram.17": "1" } });
  nextLaunch.run("state.user = { id: 17 }; showDownloadOffer()");
  assert.equal(nextLaunch.elements.get("app-download-offer").hidden, false);

  anonymous.elements.get("app-download-close").handlers.click();
  anonymous.run("showDownloadOffer()");
  assert.equal(offer.hidden, true);
  assert.equal(anonymous.storage.get(key), "1");

  const reopened = app(undefined, { storage: Object.fromEntries(anonymous.storage) });
  const reopenedOffer = reopened.elements.get("app-download-offer");
  reopenedOffer.hidden = true;
  reopened.run("state.user = { id: 17 }; showDownloadOffer()");
  assert.equal(reopenedOffer.hidden, true);
});


test("download offer prefers the current mobile platform without hiding the other option", () => {
  const a = app();
  assert.equal(a.run("downloadPlatform({ userAgent: 'iPhone' }, { platform: 'unknown' })"), "ios");
  assert.equal(a.run("downloadPlatform({ userAgent: 'Macintosh', maxTouchPoints: 5 }, {})"), "ios");
  assert.equal(a.run("downloadPlatform({ userAgent: 'Android' }, {})"), "android");
  assert.equal(a.run("downloadPlatform({ userAgent: 'Windows' }, { platform: 'tdesktop' })"), "");
  a.run("Telegram.WebApp.platform = 'android'; state.user = { id: 21 }; showDownloadOffer()");
  assert.equal(a.elements.get("app-download-offer").getAttribute("data-device"), "android");
});

test("install clicks count once and still open the selected store", () => {
  const a = app();
  a.run(`var installerEvents = [], openedInstall;
    downloadEvent = code => installerEvents.push(code);
    Telegram.WebApp.openLink = href => { openedInstall = href; };
    state.user = { id: 18 }; showDownloadOffer(); showDownloadOffer();`);
  let prevented = false;
  const href = "https://apps.apple.com/us/app/timora-table/id6809709036";
  const click = a.elements.get("app-download-offer").handlers.click;
  click({ target: { closest() { return { href, dataset: { downloadPlatform: "ios" } }; } },
          preventDefault() { prevented = true; } });
  assert.equal(a.run("openedInstall"), href);
  assert.equal(a.run("installerEvents.join(',')"), "download_offer,download_ios");
  assert.equal(a.elements.get("app-download-offer").hidden, false);
  assert.equal(a.storage.get("timora.download-offer.dismissed.v2.telegram.18"), undefined);
  assert.equal(prevented, true);
});

// RISK-1: пуш «📘 Новая оценка» (gradePush) нельзя выключить ни в одном выпущенном клиенте —
// в настройках мини-аппа появляется вторая строка рядом с «Уведомлять о новых оценках».

test("the app-push toggle exists in the settings sheet and is on by default", () => {
  const markup = require("node:fs").readFileSync(require("node:path").join(__dirname, "index.html"), "utf8");
  const row = markup.match(/<div class="card compact[^"]*" id="gradepush-row"[\s\S]*?<\/div>\s*<\/div>/);
  assert.ok(row, "строки gradepush-row нет в настройках index.html");
  assert.match(row[0], /Пуш в приложении о новой оценке/);
  assert.match(row[0], /Приложение сообщит, когда в ЭИОС появится новая оценка/);
  const { a } = syncApp();
  a.run("state.institution = 'sibsutis'; renderSettings()");
  assert.equal(a.run("settings.gradePush"), true);
  assert.equal(a.elements.get("gradepush-switch").classList.contains("on"), true);
  assert.equal(a.elements.get("gradepush-row").attributes["aria-checked"], "true");
  assert.equal(a.elements.get("gradepush-row").hidden, false);   // видна там же, где оценки из ЭИОС
});

test("tapping the app-push toggle sends gradePush:false and leaves gradeNotify untouched", async () => {
  const { a, requests } = syncApp();
  a.run("state.institution = 'sibsutis'; renderSettings()");
  const toggle = a.elements.get("gradepush-row");
  assert.ok(toggle, "строки gradepush-row нет в настройках");
  await toggle.handlers.click();
  await settle();
  assert.equal(a.run("settings.gradePush"), false);
  assert.equal(a.elements.get("gradepush-switch").classList.contains("on"), false);
  assert.equal(toggle.attributes["aria-checked"], "false");
  assert.equal(a.storage.get("timora.gradePush"), "0");
  const [, body] = requests.find(([path]) => path === "sync/settings");
  assert.deepEqual(body.changes, { gradePush: false });
  assert.ok(body.at > 1_700_000_000);
  assert.equal(a.run("settings.gradeNotify"), true);             // сообщение бота не тронуто
  assert.equal(a.storage.get("timora.gradeNotify"), undefined);   // и в хранилище не писалось
});

test("gradePush from the account switches the push toggle off and survives a reload", async () => {
  const first = syncApp();
  first.a.run("state.institution = 'sibsutis'");
  first.a.run(`applySync({ settings: { gradePush: { value: false, at: 500 } }, avatar: { version: 0 } })`);
  await settle();
  assert.equal(first.a.run("settings.gradePush"), false);
  assert.equal(first.a.elements.get("gradepush-switch").classList.contains("on"), false);
  assert.equal(first.requests.filter(([path]) => path === "sync/settings").length, 0);   // свежее местное — не эхо
  // Перезагрузка с тем же хранилищем: выключение восстановилось, у сообщения бота своё значение.
  const second = syncApp(Object.fromEntries(first.a.storage)).a;
  assert.equal(second.run("settings.gradePush"), false);
  assert.equal(second.run("settings.gradeNotify"), true);
});

test("the two grade toggles are independent", async () => {
  const { a, requests } = syncApp();
  a.run("state.institution = 'sibsutis'; renderSettings()");
  await a.elements.get("gradepush-row").handlers.click();        // пуш выключили
  await settle();
  assert.equal(a.run("settings.gradeNotify"), true);             // бот остался включённым
  await a.elements.get("gradenotify-row").handlers.click();      // выключили и бота
  await settle();
  assert.equal(a.run("settings.gradePush"), false);
  assert.equal(a.run("settings.gradeNotify"), false);
  const pushed = requests.filter(([path]) => path === "sync/settings").map(([, body]) => body.changes);
  assert.deepEqual(pushed, [{ gradePush: false }, { gradeNotify: false }]);   // два разных ключа, по одному на тап
  await a.elements.get("gradepush-row").handlers.click();        // пуш включили обратно
  await settle();
  assert.equal(a.run("settings.gradePush"), true);
  assert.equal(a.run("settings.gradeNotify"), false);            // сообщение бота не поехало за пушем
});

test("certificates: old, rejected or missing rows never confirm a new order", async () => {
  for (const items of [[], [{ id:"old" }], [{ id:"new", stage:"rejected" }], [{ id:"new", amount:"2" }]]) {
    const a = app(async () => json({ ok:true, items:items.map(i => ({ text:"История приказов", amount:"1", ...i })) }));
    a.run('certs.selected = "История приказов"; certs.items = [{id:"old",text:certs.selected}]; certs.loaded=true;');
    await a.run("orderCertificate()");
    assert.match(a.run("certs.error"), /не подтверждена/);
    assert.equal(a.run("certs.open"), "");
    assert.equal(a.run("certs.busy"), false);
    assert.equal(a.run("certs.items[0].id"), "old");
  }
});

test("certificates: uncertain response refreshes history without resubmitting", async () => {
  const calls = [];
  const a = app(async (url, options) => {
    calls.push([url.split("/").pop(), JSON.parse(options.body).force]);
    if (url.endsWith("/order")) return new Response(JSON.stringify({
      code:"eios_certificate_unconfirmed", detail:"Обновите историю"
    }), { status:409 });
    return json({items:[{id:"9",text:"История приказов",amount:"1",stage:"submitted"}]});
  });
  a.run('certs.selected = "История приказов"');
  await a.run("Promise.all([orderCertificate(),orderCertificate()])");
  await a.run("certs.loading");
  assert.equal(a.run("certs.items[0].id"), "9");
  assert.deepEqual(calls, [["order", undefined], ["certificates", true]]);
});
