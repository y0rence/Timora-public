// Аудит JS-2 (19.12.2026): пять дефектов мини-аппа — перевод приглашения (JS-2-01), щипок карты (JS-2-02),
// счёт пробного теста (JS-2-03), гонка листов таблицы (JS-2-04), кнопки зума без плана (JS-2-05).
// Загружаются реальные модули: i18n.js + настоящие словари i18n/<lang>.js, map.js, study-tools.mjs,
// sheets.js, floorplan.js + настоящие планы floorplan-data.js. DOM — минимальные заглушки.
// node --test miniapp/audit-tools.test.js
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const MINIAPP = __dirname;
const tick = () => new Promise(resolve => setImmediate(resolve));

/* ── i18n: реальный i18n.js + реальный словарь языка (как в i18n.test.js) ─────────────── */
function loadI18n(lang) {
  const store = {};
  const window = { TIMORA_LANG: lang };
  const fakeNode = { nodeType: 1, nodeName: "DIV", childNodes: [],
    getAttribute: () => null, hasAttribute: () => false, closest: () => null, classList: { remove() {} } };
  const context = {
    window, Intl, Date, Math, JSON, setTimeout() {}, clearTimeout() {},
    location: { search: "" },
    document: { body: { ...fakeNode }, documentElement: { ...fakeNode }, title: "", createTreeWalker: () => ({ nextNode: () => null }) },
    MutationObserver: class { observe() {} },
    localStorage: { getItem: k => store[k] ?? null, setItem(k, v) { store[k] = String(v); } },
    fetch: async () => { throw new Error("no network"); },
    console,
  };
  window.window = window;
  vm.createContext(context);
  vm.runInContext(fs.readFileSync(path.join(MINIAPP, "i18n.js"), "utf8"), context);
  vm.runInContext("I18N = window.I18N", context); // в браузере словарь видит глобальный I18N
  vm.runInContext(fs.readFileSync(path.join(MINIAPP, "i18n", `${lang}.js`), "utf8"), context);
  return { I18N: window.I18N };
}

// JS-2-01: в карточке приглашения вместо номера группы показывался буквальный «{}»
// («Group {} · the group leader invited you as a teacher»). Движок подставляет только
// нумерованные места {1}, {2}… — шаблон перевода обязан содержать {1} во всех пяти языках.
test("JS-2-01: invite shows the group number in every language, never a raw {}", () => {
  const invite = "Группа АВТ-111 · староста пригласил вас преподавателем";
  for (const lang of ["en", "be", "kk", "hi", "zh"]) {
    const out = loadI18n(lang).I18N.t(invite);
    assert.match(out, /АВТ-111/, `${lang}: номер группы потерян: ${out}`);
    assert.doesNotMatch(out, /\{\}/, `${lang}: остался буквальный «{}»: ${out}`);
  }
  assert.strictEqual(loadI18n("en").I18N.t(invite),
    "Group АВТ-111 · the group leader invited you as a teacher");
});

/* ── map.js: реальный модуль в vm с канвой-заглушкой (как в проверке карты) ───────────── */
function loadMap() {
  const ctxMethods = ["save", "restore", "scale", "fillRect", "beginPath", "moveTo", "lineTo", "closePath", "fill",
    "stroke", "arc", "setLineDash", "fillText", "strokeText", "translate", "rotate", "arcTo", "measureText"];
  const ctx = {};
  for (const m of ctxMethods) ctx[m] = () => (m === "measureText" ? { width: 20 } : undefined);
  const canvas = {
    width: 800, height: 600, listeners: {},
    getContext: () => ctx,
    getBoundingClientRect: () => ({ left: 0, top: 0, width: 800, height: 600 }),
    addEventListener(n, f) { (this.listeners[n] ||= []).push(f); },
    removeEventListener() {},
    setPointerCapture() {}, releasePointerCapture() {},
  };
  const context = { window: {}, performance: { now: () => 0 }, requestAnimationFrame: () => 0, cancelAnimationFrame() {} };
  context.window.devicePixelRatio = 1;
  context.window.addEventListener = () => {};
  context.globalThis = context;
  vm.createContext(context);
  vm.runInContext(fs.readFileSync(path.join(MINIAPP, "map.js"), "utf8"), context);
  const map = context.window.TimoraMap;
  map.attach(canvas);
  return { map, canvas };
}

function fireMapEvent(canvas, type, props) {
  for (const handler of canvas.listeners[type] || []) {
    handler({ pointerId: props.pointerId, isPrimary: true, button: 0, clientX: props.x, clientY: props.y,
      touches: props.touches || [], preventDefault() {} });
  }
}

// Сдвиг центра в экранных px при том же зуме (проекция аффинна по долготе).
const pxShift = (lonDelta, zoom) => lonDelta / 360 * 256 * Math.pow(2, zoom);

// JS-2-02: при щипке двумя пальцами карта прыгала на разведение пальцев — один last на все
// указатели: второй палец перезаписывал позицию, и пан первого считался от чужой точки.
test("JS-2-02: pinch zooms without jumping the centre, pan stays per pointer", () => {
  const { map, canvas } = loadMap();
  map.setData({ features: [], places: [], city: { center: [55.0135, 82.95] } });

  // Эталон: одиночный палец на 20 px панорамирует ровно на 20 px.
  fireMapEvent(canvas, "pointerdown", { pointerId: 3, x: 400, y: 400 });
  const singleBefore = map.state.center.lon;
  fireMapEvent(canvas, "pointermove", { pointerId: 3, x: 420, y: 400 });
  const singleShift = pxShift(map.state.center.lon - singleBefore, map.state.zoom);
  assert.ok(Math.abs(singleShift + 20) <= 1, `пан одним пальцем сдвинул на ${singleShift} px вместо 20`);
  fireMapEvent(canvas, "pointerup", { pointerId: 3, x: 420, y: 400 });   // первый палец подняли

  // Щипок: пальцы сходятся на 20 px каждый — центр не должен прыгать на разницу их позиций.
  fireMapEvent(canvas, "pointerdown", { pointerId: 1, x: 100, y: 400 });
  fireMapEvent(canvas, "pointerdown", { pointerId: 2, x: 300, y: 400 });
  const pinchBefore = map.state.center.lon;
  fireMapEvent(canvas, "pointermove", { pointerId: 2, x: 280, y: 400 });
  fireMapEvent(canvas, "pointermove", { pointerId: 1, x: 120, y: 400 });
  const pinchShift = pxShift(map.state.center.lon - pinchBefore, map.state.zoom);
  assert.ok(Math.abs(pinchShift) <= 40, `щипок сдвинул центр на ${Math.abs(pinchShift).toFixed(1)} px`);

  // Зум щипком (touchmove): сближение 200 → 160 px уменьшает зум на 40/220.
  const zoomBefore = map.state.zoom;
  fireMapEvent(canvas, "touchmove", { touches: [{ clientX: 100, clientY: 400 }, { clientX: 300, clientY: 400 }] });
  fireMapEvent(canvas, "touchmove", { touches: [{ clientX: 120, clientY: 400 }, { clientX: 280, clientY: 400 }] });
  assert.ok(Math.abs((zoomBefore - map.state.zoom) - 40 / 220) < 1e-9,
    `зум щипка изменился на ${zoomBefore - map.state.zoom} вместо 40/220`);

  // Пальцы подняли/отменили: состояние указателей чистится, канва не падает.
  assert.doesNotThrow(() => {
    fireMapEvent(canvas, "pointerup", { pointerId: 2, x: 280, y: 400 });
    fireMapEvent(canvas, "pointerdown", { pointerId: 5, x: 0, y: 0 });
    fireMapEvent(canvas, "pointercancel", { pointerId: 5, x: 0, y: 0 });
    fireMapEvent(canvas, "pointerup", { pointerId: 1, x: 120, y: 400 });
  });

  // После щипка пан новым пальцем работает как раньше (per-pointer состояние очищено).
  fireMapEvent(canvas, "pointerdown", { pointerId: 4, x: 400, y: 400 });
  const afterBefore = map.state.center.lon;
  fireMapEvent(canvas, "pointermove", { pointerId: 4, x: 420, y: 400 });
  const afterShift = pxShift(map.state.center.lon - afterBefore, map.state.zoom);
  assert.ok(Math.abs(afterShift + 20) <= 1, `пан после щипка сдвинул на ${afterShift} px вместо 20`);
});

// JS-2-02: двумя пальцами карта идёт за серединой жеста: пальцы сдвинулись на 30 и 10 px — центр на 20 px.
// (Общая last вела карту только за последним пальцем: при несимметричном жесте карта отставала от рук.)
test("JS-2-02: two fingers moving together pan the map exactly with the fingers", () => {
  const { map, canvas } = loadMap();
  map.setData({ features: [], places: [], city: { center: [55.0135, 82.95] } });
  fireMapEvent(canvas, "pointerdown", { pointerId: 1, x: 100, y: 400 });
  fireMapEvent(canvas, "pointerdown", { pointerId: 2, x: 300, y: 400 });
  const before = map.state.center;
  fireMapEvent(canvas, "pointermove", { pointerId: 1, x: 130, y: 410 });
  fireMapEvent(canvas, "pointermove", { pointerId: 2, x: 310, y: 410 });
  const shiftX = pxShift(map.state.center.lon - before.lon, map.state.zoom);
  const latPx = 256 * Math.pow(2, map.state.zoom);
  // Вниз на 10 px: центр уходит севернее; в проекции Меркатора градусы широты короче на cos(широты).
  const shiftY = (map.state.center.lat - before.lat) / 360 * latPx;
  assert.ok(Math.abs(shiftX + 20) <= 1, `двумя пальцами на 20 px вправо карта сдвинулась на ${shiftX} px`);
  const north = 10 * Math.cos(55.0135 * Math.PI / 180);
  assert.ok(Math.abs(shiftY - north) <= 1, `сдвиг по широте при пане двумя пальцами: ${shiftY} px вместо ${north}`);
  // Тапа после жеста двумя пальцами нет.
  fireMapEvent(canvas, "pointerup", { pointerId: 1, x: 320, y: 410 });
  assert.doesNotThrow(() => fireMapEvent(canvas, "pointerup", { pointerId: 2, x: 320, y: 410 }));
  assert.strictEqual(map.state.selected, null);
});

/* ── study-tools.mjs: реальный модуль с фиктивным DOM (как в проверке пробного теста) ─── */
function makeDomNode(tag = "div") {
  const listeners = {};
  const node = {
    tag, children: [], parent: null, textContent: "", value: "", hidden: false, disabled: false,
    type: "", placeholder: "", rows: 0, maxLength: 0, accept: "", tabIndex: 0, className: "",
    dataset: {}, attributes: {}, files: [], listeners, scrollTop: 0, clientWidth: 800, clientHeight: 600,
    style: { setProperty() {}, removeProperty() {}, cssText: "" },
    classList: { add() {}, remove() {}, contains: () => false, toggle() {} },
    setAttribute(k, v) { this.attributes[k] = v; },
    getAttribute(k) { return this.attributes[k] ?? null; },
    removeAttribute(k) { delete this.attributes[k]; },
    hasAttribute(k) { return k in this.attributes; },
    setAttributeNS() {},
    addEventListener(n, f) { (listeners[n] ||= []).push(f); },
    removeEventListener(n, f) { const a = listeners[n] || []; const i = a.indexOf(f); if (i >= 0) a.splice(i, 1); },
    dispatch(n, ev = {}) { return (listeners[n] || []).map(f => f(ev)); },
    focus() {}, blur() { this.dispatch("change"); },
    click() { return this.dispatch("click", { currentTarget: this, target: this, detail: 1, button: 0, isPrimary: true, pointerId: 1, clientX: 0, clientY: 0 }); },
    append(...cs) { for (const c of cs) { this.children.push(c); c.parent = this; } },
    appendChild(c) { this.children.push(c); c.parent = this; return c; },
    replaceChildren(...cs) { this.children = [...cs]; for (const c of cs) c.parent = this; },
    remove() { if (this.parent) { const i = this.parent.children.indexOf(this); if (i >= 0) this.parent.children.splice(i, 1); } },
    closest() { return null; },
  };
  return node;
}

async function loadStudyTools(api) {
  const storage = new Map();
  globalThis.document = {
    createElement: tag => makeDomNode(tag),
    body: makeDomNode("body"),
    activeElement: null,
    addEventListener() {},
    getElementById: () => null,
  };
  globalThis.window = { innerWidth: 800, addEventListener() {} };
  globalThis.localStorage = {
    getItem: k => storage.get(k) ?? null,
    setItem: (k, v) => storage.set(k, String(v)),
    removeItem: k => storage.delete(k),
  };
  const { createStudyTools } = await import("./study-tools.mjs");
  const tools = createStudyTools({
    api, owner: () => "telegram:101", selection: () => ({ institution: "sibsutis", group: "ИП-514" }),
  });
  return { tools, document: globalThis.document };
}

function findButton(root, text) {
  const out = [];
  (function walk(node) {
    for (const child of node.children || []) {
      if (child.tag === "button" && child.textContent === text) out.push(child);
      walk(child);
    }
  })(root);
  return out[0];
}

const QUIZ_QUESTIONS = [
  { prompt: "Вопрос 1", options: ["а", "б"], correct: 1 },
  { prompt: "Вопрос 2", options: ["в", "г"], correct: 1 },
  { prompt: "Вопрос 3", options: ["д", "е"], correct: 0 },
  { prompt: "Вопрос 4", options: ["ж", "з"], correct: 0 },
];

// Проходим пробный тест целиком; pickCorrect(step) отвечает, верный ли выбран ответ.
async function runQuiz(api, pickCorrect) {
  const { tools, document: doc } = await loadStudyTools(api);
  tools.quiz();
  const body = doc.body.children.at(-1).children.at(-1); // dialog → body
  body.children.find(c => c.tag === "textarea").value = "Тема: программирование";
  findButton(body, "Составить тест").click();
  await tick(); await tick();
  for (let step = 0; step < QUIZ_QUESTIONS.length; step++) {
    const question = QUIZ_QUESTIONS[step];
    const chosen = pickCorrect(step) ? question.options[question.correct] : question.options[1 - question.correct];
    findButton(body, chosen).click();
    findButton(body, step === QUIZ_QUESTIONS.length - 1 ? "Результат" : "Следующий вопрос").click();
  }
  return body.children.find(c => c.tag === "p").textContent;
}

// JS-2-03: студент, ошибившийся во всех вопросах, видел «Подготовка: 1 из 5» при подписи
// «Верных ответов: 0» — Math.max(1, …) завышал оценку; iOS показывает честный 0%.
test("JS-2-03: score shows 0 of 5 when every answer is wrong", async () => {
  const score = await runQuiz(async path => (path === "study-practice/quiz" ? { questions: QUIZ_QUESTIONS } : {}),
    () => false);
  assert.strictEqual(score, "Подготовка: 0 из 5. Верных ответов: 0.");
});

test("JS-2-03: normal scoring is not distorted", async () => {
  const score = await runQuiz(async path => (path === "study-practice/quiz" ? { questions: QUIZ_QUESTIONS } : {}),
    step => step === 0 || step === 2);
  assert.strictEqual(score, "Подготовка: 3 из 5. Верных ответов: 2.");
});

/* ── sheets.js: реальный модуль в vm с заглушками узлов и управляемым api ─────────────── */
function loadSheets() {
  function makeNode(tag = "div") {
    const node = {
      tag, children: [], textContent: "", className: "", hidden: false, dataset: {}, handlers: {}, value: "",
      style: { setProperty() {}, removeProperty() {}, cssText: "" },
      classList: { add() {}, remove() {}, contains: () => false, toggle() {} },
      attributes: {},
      setAttribute(k, v) { this.attributes[k] = v; },
      getAttribute(k) { return this.attributes[k] ?? null; },
      addEventListener(n, f) { (this.handlers[n] ||= []).push(f); },
      removeEventListener() {},
      dispatch(n, ev = {}) { return (this.handlers[n] || []).map(f => f(ev)); },
      append(...cs) { this.children.push(...cs); },
      appendChild(c) { this.children.push(c); return c; },
      replaceChildren(...cs) { this.children = [...cs]; },
      remove() {},
    };
    return node;
  }
  const elements = new Map();
  for (const id of ["sheets-list", "sheets-add", "sheets-add-group", "sheets-delete-all", "sheets-save", "sheets-cancel",
    "sheets-delete", "sheets-close", "sheets-refresh", "sheets-edit", "sheets-mode-table", "sheets-mode-mine",
    "sheets-form", "sheets-view", "sheets-view-title", "sheets-view-note", "sheets-body", "sheets-tabs", "sheets-mode",
    "sheets-url", "sheets-url-row", "sheets-title", "sheets-match", "sheets-form-heading", "sheets-title-row",
    "sheets-match-row", "sheets-match-label", "sheets-privacy-hint"]) {
    elements.set(id, makeNode(id));
  }
  const context = {
    window: {},
    document: {
      getElementById: id => elements.get(id) || null,
      createElement: tag => makeNode(tag),
      addEventListener() {},
      body: makeNode("body"),
    },
    requestAnimationFrame: fn => fn(),
    setTimeout: (fn, ms) => { if (fn) fn(); return 1; },
    clearTimeout() {}, Date, Math, console, JSON,
  };
  context.window.addEventListener = () => {};
  context.haptic = () => {};
  context.toast = () => {};
  let api = async () => ({});
  context.api = (...args) => api(...args);
  vm.createContext(context);
  vm.runInContext(fs.readFileSync(path.join(MINIAPP, "sheets.js"), "utf8"), context);
  return { Sheets: context.window.TimoraSheets, elements, setApi: fn => { api = fn; } };
}

const sheetsListApi = async (path) => {
  if (path === "sheets/list") return { sheets: [{ id: "s1", title: "Ведомость", match: "" }] };
  if (path === "sheets/group/list") return { canEdit: false };
  return {};
};

const viewData = (gid, row, tabs) => ({ id: "s1", title: "Ведомость", preamble: [`лист ${gid}`], header: ["№"],
  rows: [row], mine: [], matchedBy: "", fetchedAt: Math.floor(Date.now() / 1000), truncated: false, tabs, gid });

// textContent у заглушек плоский — собираем текст рекурсивно (преамбула + строки таблицы).
const textOf = node => (node.children || []).length ? node.children.map(textOf).join("") : String(node.textContent ?? "");
const bodyText = env => env.elements.get("sheets-body").children.map(textOf).join("|");
const chosenChip = env => env.elements.get("sheets-tabs").children
  .filter(c => String(c.className).includes("on")).map(c => c.textContent).join(",");

// JS-2-04: guard в open() сравнивал только id таблицы, без gid листа — запоздалый ответ
// первого запроса перезаписывал уже показанный второй лист (медленная сеть).
test("JS-2-04: a late response for the first sheet cannot overwrite the selected one", async () => {
  const env = loadSheets();
  const gates = [];
  env.setApi(async (path, body) => {
    if (path === "sheets/view" && body.id === "s1") {
      const gid = body.gid || "1";
      return new Promise(resolve => gates.push({ gid, resolve }));
    }
    return sheetsListApi(path);
  });
  await env.Sheets.load();

  const p1 = env.Sheets.open("s1", false);          // лист из ссылки (осень), запрос «висит»
  await tick();
  const p2 = env.Sheets.open("s1", false, "2");     // студент щёлкает «Весна 2026»
  await tick();

  gates.find(g => g.gid === "2").resolve(viewData("2", ["весна-данные"],
    [{ gid: "1", name: "Осень 2026" }, { gid: "2", name: "Весна 2026", current: true }]));
  await p2;
  assert.match(bodyText(env), /весна-данные/);      // весна уже на экране

  gates.find(g => g.gid === "1").resolve(viewData("1", ["осень-данные"],
    [{ gid: "1", name: "Осень 2026", current: true }, { gid: "2", name: "Весна 2026" }]));
  await p1;

  assert.match(bodyText(env), /весна-данные/, "запоздавший ответ осени перезаписал весну");
  assert.doesNotMatch(bodyText(env), /осень-данные/);
  assert.strictEqual(chosenChip(env), "Весна 2026", `чип выбранного листа: ${chosenChip(env)}`);
});

test("JS-2-04: normal sheet switching still shows the clicked sheet", async () => {
  const env = loadSheets();
  env.setApi(async (path, body) => {
    if (path === "sheets/view" && body.id === "s1") {
      const gid = body.gid || "1";
      return viewData(gid, [gid === "1" ? "осень-данные" : "весна-данные"],
        [{ gid: "1", name: "Осень 2026", current: gid === "1" }, { gid: "2", name: "Весна 2026", current: gid === "2" }]);
    }
    return sheetsListApi(path);
  });
  await env.Sheets.load();
  await env.Sheets.open("s1", false);
  assert.match(bodyText(env), /осень-данные/);
  await env.Sheets.open("s1", false, "2");
  assert.match(bodyText(env), /весна-данные/);
  assert.doesNotMatch(bodyText(env), /осень-данные/);
  assert.strictEqual(chosenChip(env), "Весна 2026");
});

/* ── floorplan.js: реальные данные планов + реальный модуль в vm ──────────────────────── */
function loadFloorplan() {
  function makeNode(tag = "div") {
    const node = {
      tag, children: [], textContent: "", className: "", hidden: false, dataset: {}, handlers: {},
      classList: { add() {}, remove() {}, contains: () => false, toggle() {} },
      attributes: {},
      setAttribute(k, v) { this.attributes[k] = v; },
      getAttribute(k) { return this.attributes[k] ?? null; },
      addEventListener(n, f) { (this.handlers[n] ||= []).push(f); },
      removeEventListener() {},
      dispatch(n, ev = {}) { return (this.handlers[n] || []).map(f => f(ev)); },
      append(...cs) { this.children.push(...cs); },
      appendChild(c) { this.children.push(c); return c; },
      replaceChildren(...cs) { this.children = [...cs]; },
      getBoundingClientRect: () => ({ width: 800, height: 600, left: 0, top: 0 }),
      remove() {},
    };
    return node;
  }
  const ids = {};
  const elements = new Map();
  for (const id of ["plan-sheet", "plan-switch", "plan-body", "plan-floors", "plan-footer", "plan-close",
    "plan-focus", "plan-zoom-in", "plan-zoom-out", "plan-subtitle", "plan-title"]) {
    const node = makeNode(id);
    elements.set(id, node);
    ids[id] = node;
  }
  const context = {
    window: {},
    document: {
      getElementById: id => elements.get(id) || null,
      createElement: tag => makeNode(tag),
      createElementNS: () => makeNode("svg-el"),
      body: makeNode("body"),
    },
    Date, Math, console,
    requestAnimationFrame: fn => fn(),
    setTimeout: (fn, ms) => fn(),
  };
  vm.createContext(context);
  vm.runInContext(fs.readFileSync(path.join(MINIAPP, "floorplan-data.js"), "utf8"), context);
  vm.runInContext(fs.readFileSync(path.join(MINIAPP, "floorplan.js"), "utf8"), context);
  return { Plan: context.window.TimoraPlan, ids };
}

// JS-2-05: у занятия без плана («Спортзал») кнопки «◎ К аудитории», «＋», «－» оставались на
// экране, и клик по ним ронял fit() по ui.plan = null (TypeError в консоли).
test("JS-2-05: zoom controls are hidden and safe when the room has no plan", () => {
  const { Plan, ids } = loadFloorplan();
  assert.strictEqual(Plan.locate("Спортзал"), null);   // у аудитории нет разметки — заглушка
  Plan.open({ name: "Физкультура", room: "Спортзал", teachers: [] });

  assert.doesNotThrow(() => {
    ids["plan-focus"].dispatch("click", { target: { id: "plan-focus" } });
    ids["plan-zoom-in"].dispatch("click", { target: { id: "plan-zoom-in" } });
    ids["plan-zoom-out"].dispatch("click", { target: { id: "plan-zoom-out" } });
  }, "клик по кнопкам зума без плана ронял fit() по ui.plan = null");
  for (const id of ["plan-focus", "plan-zoom-in", "plan-zoom-out"]) {
    assert.ok(ids[id].hidden, `${id} должен быть скрыт, когда плана нет`);
  }

  // Занятие с планом: кнопки возвращаются и зум работает.
  Plan.open({ name: "Физика", room: "а.422 (К.5)", teachers: [] });
  for (const id of ["plan-focus", "plan-zoom-in", "plan-zoom-out"]) {
    assert.ok(!ids[id].hidden, `${id} должен вернуться, когда план есть`);
  }
  assert.doesNotThrow(() => ids["plan-zoom-in"].dispatch("click", { target: { id: "plan-zoom-in" } }));
});
