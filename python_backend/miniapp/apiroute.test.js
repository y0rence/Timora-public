const assert = require("node:assert/strict");
const { test } = require("node:test");
const ApiRoute = require("./apiroute.js");

const OWN = "https://miniapp.timoraspace.dev";
const OK = () => new Response("{}", { status: 200 });
const fast = () => 30;

function make(fetchImpl, extra = {}) {
  return ApiRoute.create({ own: OWN, hostname: "miniapp.timoraspace.dev", fetch: fetchImpl, hedgeDelay: fast, ...extra });
}
/** fetch, который отвечает по таблице {подстрока адреса: функция(signal)}; всё остальное — зависает до отмены. */
function table(rules, log = []) {
  return (url, init) => {
    const full = url.startsWith("/") ? OWN + url : url;
    log.push(full);
    const rule = Object.entries(rules).find(([part]) => full.startsWith(part));
    if (rule) return Promise.resolve().then(() => rule[1](init));
    return new Promise((_, reject) => init.signal.addEventListener("abort", () => reject(new DOMException("abort", "AbortError"))));
  };
}

test("outside Timora domains there is only one route; inside, own comes first without duplicates", () => {
  assert.deepEqual(ApiRoute.candidates("https://example.com", "example.com"), ["https://example.com"]);
  const list = ApiRoute.candidates(OWN, "miniapp.timoraspace.dev");
  assert.equal(list[0], OWN);
  assert.equal(new Set(list).size, list.length);
  assert.ok(list.includes("https://mytimora.ru") && list.includes("https://ru.mytimora.ru"));
  assert.deepEqual(ApiRoute.candidates("https://evil-mytimora.ru", "evil-mytimora.ru"), ["https://evil-mytimora.ru"]);
});

test("hedge delay and switching thresholds", () => {
  assert.equal(ApiRoute.hedgeDelay(0), 1200);
  assert.equal(ApiRoute.hedgeDelay(100), 700);
  assert.equal(ApiRoute.hedgeDelay(5000), 2500);
  assert.equal(ApiRoute.shouldSwitch(null, 200), true);
  assert.equal(ApiRoute.shouldSwitch(300, 280), false);   // выигрыш меньше 60 мс
  assert.equal(ApiRoute.shouldSwitch(1000, 800), false);  // меньше 30 %
  assert.equal(ApiRoute.shouldSwitch(1000, 300), true);
});

test("a read request goes to the backup domain when the main one is silent, and the router then stays there", async () => {
  const log = [];
  const router = make(table({ "https://mytimora.ru/api/mini/schedule": OK }, log));
  const response = await router.request("schedule", { method: "POST", body: "{}", signal: new AbortController().signal });
  assert.equal(response.status, 200);
  assert.equal(router.best, "https://mytimora.ru");
  log.length = 0;
  await router.request("schedule", { method: "POST", body: "{}", signal: new AbortController().signal });
  assert.equal(log[0], "https://mytimora.ru/api/mini/schedule", "next request goes straight to the new best domain");
});

test("a 502 from the node on a read request is answered by another domain", async () => {
  const router = make(table({
    [OWN]: () => new Response("bad", { status: 502 }),
    "https://mytimora.ru": OK,
  }));
  const response = await router.request("groups", { method: "POST", body: "{}", signal: new AbortController().signal });
  assert.equal(response.status, 200);
});

test("a write is never duplicated while the main domain only answers slowly", async () => {
  const log = [];
  let release;
  const slow = (url, init) => {
    log.push(url);
    return new Promise(resolve => { release = () => resolve(OK()); init.signal.addEventListener("abort", () => resolve(OK())); });
  };
  const router = make(slow);
  const pending = router.request("notes/save", { method: "POST", body: "{}", signal: new AbortController().signal });
  await new Promise(resolve => setTimeout(resolve, 120));   // дольше задержки дублирования
  assert.equal(log.length, 1, "no second request for a write");
  release();
  assert.equal((await pending).status, 200);
});

test("ambiguous browser network failures never replay writes", async () => {
  const log = [];
  const router = make(table({
    [OWN]: () => { throw new TypeError("Failed to fetch"); },
    "https://mytimora.ru": OK,
  }, log));
  for (const path of ["certificates/order", "group", "digest", "session"]) {
    await assert.rejects(router.request(path, { method: "POST", body: "{}" }), TypeError);
  }
  assert.equal(log.length, 4);
  assert.ok(log.every(url => url.startsWith(OWN)));
});

test("the first authenticated session waits for a confirmed route and only sends once", async () => {
  const backup = "https://ru.mytimora.ru";
  const logs = [];
  const router = make(async (url, init) => {
    const full = url.startsWith("/") ? OWN + url : url;
    logs.push(full);
    if (full === backup + "/health/ready") {
      return new Response('{"ok":true,"service":"native-api"}');
    }
    if (full === backup + "/api/mini/session") return OK();
    if (full.endsWith("/health/ready")) {
      await new Promise(resolve => setTimeout(resolve, 50));
      return new Response("unavailable", { status: 503 });
    }
    throw new Error("session was sent to an unconfirmed domain");
  }, { known: [backup] });
  await router.prepare();
  await router.request("session", { method: "POST", body: '{"code":"abcdef"}' });
  assert.deepEqual(logs.filter(url => url.endsWith("/api/mini/session")), [backup + "/api/mini/session"]);
  await router.probe();
});

test("an HTML page from a gateway cannot win a schedule request", async () => {
  const router = make(table({
    [OWN]: () => new Response("<h1>Proxy</h1>", { headers: { "Content-Type": "text/html" } }),
    "https://mytimora.ru": OK,
  }));
  assert.equal(await (await router.request("schedule", { method: "POST" })).text(), "{}");
});

test("a third domain answers while two earlier read attempts hang", async () => {
  const third = ApiRoute.candidates(OWN, "miniapp.timoraspace.dev")[2];
  const log = [];
  const router = make(table({ [third]: OK }, log));
  assert.equal((await router.request("schedule", { method: "POST", body: "{}" })).status, 200);
  assert.equal(log.length, 3);
});

test("readiness rejects invalid JSON and gateway errors", async () => {
  const third = ApiRoute.candidates(OWN, "miniapp.timoraspace.dev")[2];
  const router = make(table({
    [OWN]: () => new Response("{}", { status: 502 }),
    "https://mytimora.ru": () => new Response("not json", { status: 200 }),
    [third]: () => new Response('{"ok":true,"service":"native-api"}', { status: 200 }),
  }));
  await router.probe();
  assert.equal(router.best, third);
});

test("a server error on a write is returned as is, not retried elsewhere", async () => {
  const log = [];
  const router = make(table({ [OWN]: () => new Response('{"detail":"x"}', { status: 500 }) }, log));
  const response = await router.request("notes/save", { method: "POST", body: "{}", signal: new AbortController().signal });
  assert.equal(response.status, 500);
  assert.equal(log.length, 1);
});

test("when every domain fails the error reaches the caller", async () => {
  const router = make(() => { throw new TypeError("Failed to fetch"); });
  await assert.rejects(router.request("schedule", { method: "POST", body: "{}", signal: new AbortController().signal }), TypeError);
});

test("aborting the caller's signal stops everything", async () => {
  const controller = new AbortController();
  const router = make(table({}));
  const pending = router.request("schedule", { method: "POST", body: "{}", signal: controller.signal });
  setTimeout(() => controller.abort(), 10);
  await assert.rejects(pending);
});

function probeRouter(latency) {
  const fetchImpl = (url) => {
    const full = url.startsWith("/") ? OWN + url : url;
    const origin = Object.keys(latency).find(key => full.startsWith(key));
    return new Promise(resolve => setTimeout(() => resolve(new Response('{"ok":true,"service":"native-api"}', { status: 200 })), origin ? latency[origin] : 400));
  };
  return ApiRoute.create({ own: OWN, hostname: "miniapp.timoraspace.dev", fetch: fetchImpl, hedgeDelay: fast });
}

test("probe moves to a clearly faster domain", async () => {
  const router = probeRouter({ [OWN]: 160, "https://mytimora.ru": 15 });
  await router.probe();
  assert.equal(router.best, "https://mytimora.ru");
});

test("probe does not switch for a small gain", async () => {
  const router = probeRouter({ [OWN]: 70, "https://mytimora.ru": 50, "https://miniapp": 400 });
  await router.probe();
  assert.equal(router.best, OWN);
});


test("concurrent network checks share one request per domain", async () => {
  const log = [];
  const fastHealth = () => new Response('{"ok":true,"service":"native-api"}', { status: 200 });
  const alternate = "https://mytimora.ru";
  const router = make(table({ [OWN]: fastHealth, [alternate]: fastHealth }, log), { known: [alternate] });
  const first = router.probe();
  assert.equal(router.probe(true), first);
  await first;
  await router.probe();
  assert.equal(log.length, 2);
});
