// EIOS-CLIENT: как мини-апп объясняет студенту неудачи ЭИОС. Сервер отвечает кодом рядом
// с detail (EIOS-BE): 401 eios_auth — неверный пароль; 502 eios_unavailable — ЭИОС не отвечает;
// 429 eios_throttled — слишком много попыток; 403 eios_mobile_api_closed — вуз закрыл мобильный API.
// Проверяем то, что видит студент: текст тоста и карточки, подпись строки «ЭИОС», состояние state.eios.
const assert = require("node:assert/strict");
const { test } = require("node:test");
const { app, json } = require("./app.fixture.cjs");

// Подключённый ЭИОС с сохранённым паролем — типичное состояние после первого входа.
function connected(app) {
  app.run("state.eios = { login: 'student', saved: true, connected: true }; renderStudy()");
}

test("EIOS down: calm message instead of the raw server text, connection kept", async () => {
  const a = app(async () => new Response(
    JSON.stringify({ detail: "ЭИОС не ответил", code: "eios_unavailable" }), { status: 502 }));
  connected(a);
  await a.run("loadGrades(true)");
  assert.equal(a.elements.get("toast").textContent, "ЭИОС сейчас не отвечает. Попробуйте позже");
  // Подключение не сломано: логин и «пароль сохранён» остаются на месте.
  assert.equal(a.run("state.eios.connected"), true);
  assert.equal(a.run("state.eios.login"), "student");
  assert.equal(a.run("state.eios.saved"), true);
  // Карточка ЭИОС объясняет, что случилось, и предлагает повтор («Обновить оценки»).
  assert.match(a.elements.get("eios-block").innerHTML, /ЭИОС сейчас не отвечает/);
  assert.match(a.elements.get("eios-block").innerHTML, /Обновить оценки/);
  // Строка «ЭИОС» на «Учёбе» вместо «подключён» пишет, что сервер вуза не отвечает.
  assert.equal(a.elements.get("gradesauth-note").textContent, "не отвечает");
});

test("EIOS down at launch: no scary toast, saved grades note stays, retry offered", async () => {
  const a = app(async () => new Response(
    JSON.stringify({ detail: "ЭИОС не ответил", code: "eios_unavailable" }), { status: 502 }));
  a.run("state.eios = { login: 'student', saved: true, connected: true };" +
    "state.grades = [{ name: 'Математика', value: '5', status: 'cached' }]; renderStudy()");
  await a.run("loadGrades(true, true)");               // тихая загрузка при старте
  assert.equal(a.elements.get("toast").textContent, "");
  assert.equal(a.run("state.eios.connected"), true);
  assert.match(a.elements.get("eios-block").innerHTML, /ЭИОС сейчас не отвечает/);
  assert.match(a.elements.get("eios-block").innerHTML, /сохранённые оценки/);
});

test("wrong EIOS password: form returns with the login kept, not a fake «connected»", async () => {
  const a = app(async () => new Response(
    JSON.stringify({ detail: "Неверный логин или пароль ЭИОС", code: "eios_auth" }), { status: 401 }));
  a.run("renderStudy()");
  a.elements.get("eios-login").value = "student";
  a.elements.get("eios-pass").value = "wrong-password";
  await a.elements.get("eios-load").handlers.click({ type: "click" });
  assert.equal(a.elements.get("toast").textContent, "Неверный логин или пароль ЭИОС");
  assert.equal(a.run("state.eios?.connected"), false);
  // Введённый логин остался, форма ждёт новый пароль.
  assert.equal(a.elements.get("eios-login").value, "student");
  assert.match(a.elements.get("eios-block").innerHTML, /Оценки из ЭИОС/);
  // Строка «ЭИОС» не обещает подключение, которого нет.
  assert.equal(a.elements.get("gradesauth-note").textContent, "нужен пароль");
});

test("saved password rejected at launch: toast explains, form returns, login kept", async () => {
  const a = app(async () => new Response(
    JSON.stringify({ detail: "Неверный логин или пароль ЭИОС", code: "eios_auth" }), { status: 401 }));
  a.run("state.eios = { login: 'student', saved: true, connected: true }; renderStudy()");
  await a.run("loadGrades(true, true)");
  assert.equal(a.elements.get("toast").textContent, "Неверный логин или пароль ЭИОС");
  assert.equal(a.run("state.eios.connected"), false);
  assert.equal(a.run("state.eios.login"), "student");
  assert.equal(a.elements.get("eios-login").value, "student");
});

test("throttled: server's own explanation, no claim about a wrong password", async () => {
  const detail = "Слишком много неверных попыток входа в ЭИОС. Подождите 15 минут и проверьте пароль.";
  const a = app(async () => new Response(JSON.stringify({ detail, code: "eios_throttled" }), { status: 429 }));
  connected(a);
  await a.run("loadGrades(true)");
  assert.equal(a.elements.get("toast").textContent, detail);
  assert.equal(a.run("state.eios.connected"), true);
  assert.equal(a.run("state.eios.login"), "student");
});

test("mobile API closed: grades keep working quietly, no toast and no re-login ask", async () => {
  const a = app(async () => new Response(
    JSON.stringify({ detail: "ЭИОС не разрешает этой учётной записи вход из приложений…",
      code: "eios_mobile_api_closed" }), { status: 403 }));
  connected(a);
  await a.run("loadGrades(true)");
  assert.equal(a.elements.get("toast").textContent, "");
  assert.equal(a.run("state.eios.connected"), true);
  assert.equal(a.run("state.eios.saved"), true);
  assert.equal(a.elements.get("gradesauth-note").textContent, "подключён");
  assert.equal(a.elements.get("eios-block").innerHTML.match(/Неверный|не отвечает|Сеанс истёк/), null);
});

test("network failure: human message instead of the raw «Failed to fetch»", async () => {
  const a = app(async () => { throw new TypeError("Failed to fetch"); });
  connected(a);
  await a.run("loadGrades(true)");
  assert.equal(a.elements.get("toast").textContent,
    "Нет связи с сервером Timora. Проверьте интернет и попробуйте ещё раз.");
  assert.equal(a.run("state.eios.connected"), true);
});

test("successful load after a failure clears the failure note", async () => {
  let fail = true;
  const a = app(async () => fail
    ? new Response(JSON.stringify({ detail: "ЭИОС не ответил", code: "eios_unavailable" }), { status: 502 })
    : json({ grades: [{ name: "Физика", value: "отл", status: "posted" }] }));
  connected(a);
  await a.run("loadGrades(true)");
  assert.equal(a.elements.get("gradesauth-note").textContent, "не отвечает");
  fail = false;
  await a.run("loadGrades(true)");
  assert.equal(a.elements.get("gradesauth-note").textContent, "подключён");
  assert.match(a.elements.get("eios-block").innerHTML, /ЭИОС подключён · student/);
});

test("EIOS auth failure on another screen (certificates) is not «session expired»", async () => {
  const a = app(async () => new Response(
    JSON.stringify({ detail: "Неверный логин или пароль ЭИОС", code: "eios_auth" }), { status: 401 }));
  const message = await a.run("api('certificates', {}).then(() => '', error => error.message)");
  assert.equal(message, "Неверный логин или пароль ЭИОС");
});

test("forgetting grades clears the failure note with the connection", async () => {
  const unavailable = () => new Response(
    JSON.stringify({ detail: "ЭИОС не ответил", code: "eios_unavailable" }), { status: 502 });
  const a = app(async url => String(url).endsWith("/grades") ? unavailable() : json({ ok: true }));
  connected(a);
  await a.run("loadGrades(true)");
  assert.equal(a.elements.get("gradesauth-note").textContent, "не отвечает");
  await a.run("forgetGrades()");
  assert.equal(a.run("state.eios"), null);
  assert.equal(a.elements.get("gradesauth-note").textContent, "");
});
