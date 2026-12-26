const assert = require("node:assert/strict");
const { test } = require("node:test");
const { app, json } = require("./app.fixture.cjs");

// ATH-5-01: подписанные параметры запуска живут ограниченное время, сервер отвечает 401 с кодом
// init_data_expired — мини-апп один раз перезагружает страницу, чтобы мессенджер выдал свежие.
const REOPEN = "Сеанс истёк. Закройте мини-апп и откройте его снова.";
const expired = () => new Response(JSON.stringify({ detail: "init data expired", code: "init_data_expired" }),
  { status: 401 });

/** Мини-апп с перехваченной перезагрузкой страницы и sessionStorage, как в браузере. */
function miniApp(fetchImpl) {
  const a = app(fetchImpl);
  const store = new Map();
  const reloads = [];
  a.context.sessionStorage = {
    getItem: key => store.get(key) ?? null, setItem: (key, value) => store.set(key, String(value)),
    removeItem: key => store.delete(key),
  };
  a.context.location.reload = () => reloads.push(1);
  return { ...a, store, reloads };
}

const call = (a, path = "roles") => a.run(`api(${JSON.stringify(path)})`);

test("an expired launch signature reloads the page once and rejects the call", async () => {
  const a = miniApp(async () => expired());
  await assert.rejects(call(a), error => error.status === 401 && error.code === "init_data_expired");
  assert.deepEqual(a.reloads, [1]);
});

test("a second expired answer does not loop and asks to reopen the mini app", async () => {
  const a = miniApp(async () => expired());
  await assert.rejects(call(a));
  await assert.rejects(call(a, "roles/settings"), error => error.message === REOPEN && error.status === 401);
  assert.equal(a.reloads.length, 1);
});

test("a successful answer after the reload re-arms the recovery", async () => {
  let stale = true;
  const a = miniApp(async () => stale ? expired() : json({ ok: true }));
  await assert.rejects(call(a));
  stale = false;
  assert.deepEqual(await call(a), { ok: true });
  stale = true;
  await assert.rejects(call(a));
  assert.deepEqual(a.reloads, [1, 1]);
});

test("without session storage the page is not reloaded", async () => {
  const reloads = [];
  const a = app(async () => expired());
  a.context.location.reload = () => reloads.push(1);
  await assert.rejects(call(a), error => error.message === REOPEN);
  assert.deepEqual(reloads, []);
});

test("other 401 answers never reload the page", async () => {
  const a = miniApp(async () => new Response(JSON.stringify({ detail: "invalid init data" }), { status: 401 }));
  await assert.rejects(call(a), error => error.message === REOPEN);
  assert.deepEqual(a.reloads, []);
});
