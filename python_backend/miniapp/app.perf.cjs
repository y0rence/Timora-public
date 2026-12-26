// Deterministic request/render accounting, not a browser paint-time benchmark.
// Optional first argument: the pre-change app.js saved before editing.
const { readFileSync } = require("node:fs");
const { createHash } = require("node:crypto");
const { app, json } = require("./app.fixture.cjs");
const assert = require("node:assert/strict");
const stripBoot = value => value.replace(/boot\(\);\s*$/, "");
const current = readFileSync(`${__dirname}/app.js`, "utf8");
const baseline = process.argv[2] ? readFileSync(process.argv[2], "utf8") : null;
const now = Date.UTC(2026, 8, 10, 5, 0);
const turn = () => new Promise(resolve => setImmediate(resolve));
const lessons = [{ name: "Математика", start: "09:00", end: "10:30", room: "301", teachers: ["Преподаватель"], type: "Лекция" }];
const institutions = [{ id: "sibsutis", short: "СибГУТИ", name: "СибГУТИ", features: ["grades"] }];

async function weekMetrics(source) {
  let calls = 0, active = 0, peak = 0, formatters = 0;
  const a = app(async () => {
    calls++; active++; peak = Math.max(peak, active);
    await turn(); active--;
    return json({ lessons });
  }, { source: stripBoot(source), now, Intl: { ...Intl, DateTimeFormat: class extends Intl.DateTimeFormat {
    constructor(...args) { super(...args); formatters++; }
  } } });
  a.run(`state.group = 'A'; state.institution = 'sibsutis';
    state.weekStart = new Date(2020, 0, 6); state.selectedDate = new Date(2020, 0, 10);
    let homeRenders = 0, scheduleRenders = 0;
    const home = renderHome, schedule = renderSchedule;
    renderHome = () => { homeRenders++; home(); };
    renderSchedule = () => { scheduleRenders++; schedule(); };`);
  await a.run("loadWeek()");
  a.run("if (typeof flushScheduleCache === 'function') flushScheduleCache()");
  return { requests: calls, maxConcurrent: peak, homeRenders: a.run("homeRenders"),
    scheduleRenders: a.run("scheduleRenders"), cacheWrites: a.writes.length, timeZoneFormatters: formatters };
}

async function startupMetrics(source, selected) {
  const paths = [];
  const a = app(async url => {
    paths.push(url);
    if (url.endsWith("session")) return json({ user: {}, link: {}, group: "A" });
    if (url.endsWith("institutions")) return json({ items: institutions });
    if (url.endsWith("schedule")) return json({ lessons });
    return json({ exams: [], items: [], features: [] });
  }, { source: stripBoot(source), now, storage: selected ? { "timora.institution": "sibsutis", "timora.group": "A" } : {} });
  await a.run("boot()");
  for (let i = 0; i < 10; i++) await turn();
  return { requests: paths.length, institutionRequests: paths.filter(x => x.endsWith("institutions")).length,
    mapRequests: paths.filter(x => x.includes("places") || x.includes("geojson")).length };
}

const seed = `state.group = 'A'; state.institution = 'sibsutis';
  state.institutions = [{ id: 'sibsutis', short: 'СибГУТИ', name: 'СибГУТИ', features: ['grades'] }];
  state.user = { firstName: 'Иван' }; state.link = {}; state.selectedDate = startOfToday();
  state.weekStart = mondayOf(state.selectedDate);`;
function markupSnapshot(source, vk = false) {
  const a = app(undefined, { source: stripBoot(source), now, search: vk ? "?vk_user_id=123&sign=fixture" : "" });
  a.run(seed);
  a.context.fixtureLessons = lessons;
  a.run(`state.lessonsByDay[key(startOfToday())] = fixtureLessons;
    renderHome(); renderSchedule(); renderStudy(); renderInstitutions(); renderProfile();`);
  const sharedIds = ["greeting", "today-date", "home-next", "home-today", "stat-retakes", "stat-average",
    "week-title", "weekstrip", "schedule-list", "study-average", "eios-block", "study-exams", "ai-chips", "institution-list"];
  return Object.fromEntries(sharedIds.map(id => {
    const el = a.elements.get(id);
    return [id, [el?.innerHTML.replace(/act-[a-z0-9]+/g, "act-fixture"), el?.textContent]];
  }));
}

(async () => {
  const report = {};
  for (const [name, source] of [["before", baseline], ["after", current]]) {
    if (!source) continue;
    report[name] = { sourceSha256: createHash("sha256").update(source).digest("hex"),
      week: await weekMetrics(source), firstLaunch: await startupMetrics(source, false),
      homeStartup: await startupMetrics(source, true) };
  }
  const afterMarkup = markupSnapshot(current);
  assert.deepEqual(afterMarkup, markupSnapshot(current, true));
  report.sharedTelegramVkMarkupIdentical = true;
  if (baseline) {
    assert.deepEqual(afterMarkup, markupSnapshot(baseline));
    report.beforeAfterMarkupIdentical = true;
  }
  console.log(JSON.stringify(report, null, 2));
})().catch(error => { console.error(error); process.exitCode = 1; });
