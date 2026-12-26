/* Timora Mini App — выбор домена для API.
 *
 * Мини-апп открыт на одном домене Timora, но сеть меняется (VPN включили или выключили), и тот же домен вдруг
 * отвечает медленно или не отвечает вовсе. Поэтому запросы к /api/mini/* могут уйти на другой домен Timora
 * (тот же сервер или новосибирский узел): сервер разрешает это (mini_cors.py), подпись мессенджера лежит в теле запроса.
 *
 * - Запросы на чтение при молчании основного домена дублируются на запасной; побеждает первый ответ.
 * - Запросы с записью (заказ справки, отметка, заметки) отправляются на один домен.
 * - Фоновая проверка (/health всех доменов) и смена сети выбирают самый быстрый; смена — только при заметном выигрыше.
 */
(function (root) {
  "use strict";

  const KNOWN = [
    "https://mytimora.ru",
    "https://miniapp.timoraspace.dev",
    "https://ru.mytimora.ru",
    "https://ru.timoraspace.dev",
    "https://timora.pryvexacloud.online",
  ];
  const ZONES = /(^|\.)(mytimora\.ru|timoraspace\.dev|pryvexacloud\.online)$/;
  // Только чтение: повторный запрос ничего не меняет на сервере.
  const READ_ONLY = new Set([
    "schedule", "schedule/range", "groups", "institutions", "teachers", "teacher-schedule",
    "exams", "retakes", "places", "changes", "notes/list", "lessons/list", "sheets/list",
    "textbooks/list", "textbooks/pdf", "study-practice/list", "study-practice/get",
  ]);
  const BEST_KEY = "timora.api.best";
  const BEST_TTL = 5 * 60 * 1000;

  function isReadOnly(path) { return READ_ONLY.has(path); }

  /** Сколько ждать основной домен, прежде чем спросить запасной: 1,6 обычного ответа, 0,7–2,5 с; данных нет — 1,2 с. */
  function hedgeDelay(averageMs) {
    if (!averageMs) return 1200;
    return Math.min(2500, Math.max(700, averageMs * 1.6));
  }

  /** Другой домен берём, только если текущий молчит или другой быстрее заметно: на 60 мс и на 30 %. */
  function shouldSwitch(currentMs, candidateMs) {
    if (candidateMs == null) return false;
    if (currentMs == null) return true;
    const gain = currentMs - candidateMs;
    return gain > 60 && gain > currentMs * 0.3;
  }

  /** Домены, на которые можно уйти: свой первым, остальные известные, без повторов. Вне доменов Timora — только свой. */
  function candidates(own, hostname, known) {
    if (!own) return [];
    if (!ZONES.test(hostname || "")) return [own];
    const list = [own];
    for (const origin of known || KNOWN) if (!list.includes(origin)) list.push(origin);
    return list;
  }

  function create(env) {
    const own = env.own;
    const list = candidates(own, env.hostname, env.known);
    const now = env.now || (() => Date.now());
    const doFetch = env.fetch;
    const delayOf = env.hedgeDelay || hedgeDelay;
    const storage = env.storage;
    const stats = new Map(list.map(origin => [origin, { average: 0, fails: 0, confirmed: null }]));
    let best = loadBest() || own;
    let probing = null;
    let firstReady = null;
    let lastProbe = -Infinity;

    function loadBest() {
      try {
        const saved = JSON.parse(storage?.getItem(BEST_KEY) || "null");
        if (saved && list.includes(saved.origin) && now() - saved.at < BEST_TTL) return saved.origin;
      } catch (e) { /* без хранилища выбор живёт до перезагрузки */ }
      return null;
    }
    function remember() {
      try { storage?.setItem(BEST_KEY, JSON.stringify({ origin: best, at: now() })); } catch (e) { /* ничего */ }
    }
    function setBest(origin) {
      if (origin === best) return;
      best = origin;
      remember();
    }
    const urlOf = (origin, path) => `${origin === own ? "" : origin}/api/mini/${path}`;

    /** Порядок попыток: выбранный домен, затем остальные — сначала те, что отвечали быстрее и без сбоев. */
    function order() {
      const rest = list.filter(origin => origin !== best).sort((a, b) => {
        const left = stats.get(a), right = stats.get(b);
        if (left.fails !== right.fails) return left.fails - right.fails;
        return (left.average || 1e9) - (right.average || 1e9);
      });
      return [best, ...rest];
    }

    function noteSuccess(origin, ms) {
      const item = stats.get(origin);
      item.fails = 0;
      item.average = item.average ? item.average * 0.7 + ms * 0.3 : ms;
      item.confirmed = now();
    }
    function noteFailure(origin) { stats.get(origin).fails += 1; }

    /** fetch к /api/mini/{path} с запасными доменами. Возвращает Response, как обычный fetch. */
    function request(path, init) {
      if (list.length < 2) return doFetch(urlOf(own, path), init);
      const readOnly = isReadOnly(path);
      const outer = init && init.signal;
      const candidatesInOrder = order();
      return new Promise((resolve, reject) => {
        const attempts = [];
        let next = 0, settled = false, failedResponse = null, lastError = null, timer = null, deadline = null;

        const onAbort = () => finish(reject, outer.reason || new DOMException("Aborted", "AbortError"));
        function finish(fn, value) {
          if (settled) return;
          settled = true;
          clearTimeout(timer);
          clearTimeout(deadline);
          outer?.removeEventListener?.("abort", onAbort);
          for (const attempt of attempts) if (!attempt.done) attempt.controller.abort();
          fn(value);
        }
        function scheduleNext() {
          clearTimeout(timer);
          if (readOnly && !settled && next < candidatesInOrder.length) {
            timer = setTimeout(startNext, delayOf(stats.get(candidatesInOrder[0]).average));
          }
        }
        function startNext() {
          if (settled || next >= candidatesInOrder.length) return false;
          const origin = candidatesInOrder[next++];
          const controller = new AbortController();
          const attempt = { origin, controller, done: false };
          attempts.push(attempt);
          const started = now();
          Promise.resolve().then(() => {
            if (controller.signal.aborted) throw controller.signal.reason;
            return doFetch(urlOf(origin, path), { ...init, signal: controller.signal });
          }).then(response => {
            attempt.done = true;
            if (settled) return;
            const gateway = response.status >= 502 && response.status <= 504;
            const unexpectedHtml = response.ok && response.headers?.get("content-type")?.startsWith("text/html");
            if (readOnly && (gateway || unexpectedHtml)) {
              noteFailure(origin);
              if (gateway) failedResponse ||= response;
              if (unexpectedHtml) lastError = new Error("Сервер вернул страницу вместо данных Timora.");
              if (!startNext() && attempts.every(a => a.done)) {
                if (failedResponse) finish(resolve, failedResponse);
                else finish(reject, lastError);
              }
              return;
            }
            noteSuccess(origin, now() - started);
            // Ответил не первый в очереди домен (основной молчал или сорвался) — дальше идём сразу на него.
            if (origin !== candidatesInOrder[0]) setBest(origin);
            finish(resolve, response);
          }, error => {
            attempt.done = true;
            if (settled) return;
            if (outer?.aborted) { finish(reject, error); return; }
            noteFailure(origin);
            lastError = error;
            // Для записи браузер не может установить, получил ли сервер запрос.
            if (readOnly && startNext()) return;
            if (attempts.every(a => a.done)) {
              if (failedResponse) finish(resolve, failedResponse); else finish(reject, lastError);
            }
          });
          scheduleNext();
          return true;
        }

        if (outer?.aborted) { onAbort(); return; }
        outer?.addEventListener?.("abort", onAbort, { once: true });
        if (readOnly) deadline = setTimeout(() => {
          if (failedResponse) finish(resolve, failedResponse);
          else finish(reject, lastError || new DOMException("Timed out", "TimeoutError"));
        }, 15000);
        startNext();
      });
    }

    /** Общая проверка для возврата в приложение, смены сети и запуска. */
    function probe(force = false) {
      if (probing) return probing;
      if (list.length < 2 || (!force && now() - lastProbe < 15000)) return Promise.resolve();
      let ready;
      firstReady = new Promise(resolve => { ready = resolve; });
      probing = measure(ready).finally(() => {
        ready(null);
        lastProbe = now();
        probing = null;
      });
      return probing;
    }

    function confirmed(origin) {
      const entry = stats.get(origin);
      return entry.confirmed != null && entry.fails === 0 && now() - entry.confirmed < 15_000;
    }

    async function prepare(signal) {
      if (signal?.aborted || list.length < 2 || confirmed(best)) return;
      probe(true);
      const origin = await firstReady;
      if (origin && !signal?.aborted && !confirmed(best)) setBest(origin);
    }

    async function measure(onReady) {
      const initial = best;
      const results = await Promise.all(list.map(async origin => {
        const controller = new AbortController();
        const timeout = setTimeout(() => controller.abort(), 4000);
        const started = now();
        try {
          const response = await doFetch(`${origin === own ? "" : origin}/health/ready`, { mode: "cors", cache: "no-store", signal: controller.signal });
          const health = response.status === 200 ? await response.json() : null;
          const ok = health?.ok === true && health.service === "native-api";
          const ms = ok ? now() - started : null;
          if (ok) {
            noteSuccess(origin, ms);
            onReady(origin);
          } else noteFailure(origin);
          return { origin, ms };
        } catch (e) {
          noteFailure(origin);
          return { origin, ms: null };
        }
        finally { clearTimeout(timeout); }
      }));
      const alive = results.filter(item => item.ms != null).sort((a, b) => a.ms - b.ms);
      if (!alive.length || best !== initial) return;
      const current = results.find(item => item.origin === best);
      if (shouldSwitch(current ? current.ms : null, alive[0].ms)) setBest(alive[0].origin);
    }

    return { request, probe, prepare, order, get best() { return best; }, stats, setBest };
  }

  const api = { create, candidates, hedgeDelay, shouldSwitch, isReadOnly, KNOWN, ZONES };
  if (typeof module !== "undefined" && module.exports) module.exports = api;
  else root.ApiRoute = api;

  // В браузере: запуск маршрутизатора и фоновая проверка.
  if (typeof window !== "undefined" && window.location && window.fetch && /^https:$/.test(window.location.protocol)) {
    let storage = null;
    try { storage = window.sessionStorage; } catch (e) { /* закрыто */ }
    const router = create({ own: window.location.origin, hostname: window.location.hostname,
                            fetch: window.fetch.bind(window), storage });
    api.router = router;
    const reprobe = () => router.probe().catch(() => {});
    const networkChanged = () => router.probe(true).catch(() => {});
    setTimeout(reprobe, 1500);
    window.addEventListener("online", networkChanged);
    document.addEventListener("visibilitychange", () => { if (document.visibilityState === "visible") reprobe(); });
    try { navigator.connection?.addEventListener?.("change", networkChanged); } catch (e) { /* нет в этом WebView */ }
    setInterval(() => { if (document.visibilityState === "visible") reprobe(); }, 75000);
  }
})(typeof window !== "undefined" ? window : globalThis);
