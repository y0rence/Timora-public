/* Timora Mini App — та же логика, что в iOS-приложении, поверх /api/mini/*.
   Авторизация: подпись Telegram (initData). Ключей и токенов в клиенте нет. */

/* Платформа определяется по параметрам запуска: у ВК в URL есть vk_user_id,
   у Telegram — initData из SDK. Дальше весь код работает одинаково. */
const tg = window.Telegram?.WebApp;
const vkBridge = window.vkBridge;
const VK_QUERY = location.search.replace(/^\?/, "");
const IS_VK = /(^|&)vk_user_id=/.test(VK_QUERY);
const PLATFORM = IS_VK ? "vk" : "telegram";
const INIT = IS_VK ? VK_QUERY : (tg?.initData ||
  new URLSearchParams((location.hash || "").slice(1)).get("tgWebAppData") || "");

/* ── Тема оформления ────────────────────────────────────────────────────────
   Раньше мини-апп был всегда светлым и вдобавок навязывал мессенджеру светлую
   шапку. Теперь тему берём у мессенджера (Telegram отдаёт colorScheme, ВК —
   параметр запуска vk_appearance и событие VKWebAppUpdateConfig), а если её нет —
   у системы. Выбор мессенджера важнее системного: внутри тёмного Telegram
   мини-апп тоже должен быть тёмным. */
function applyTheme(mode) {
  const root = document.documentElement;
  if (mode === "dark" || mode === "light") {
    root.setAttribute("data-theme", mode);
  } else {
    root.removeAttribute("data-theme");     // решает системная настройка
  }
  const dark = mode === "dark" || (!mode && window.matchMedia?.("(prefers-color-scheme: dark)").matches);
  const background = dark ? "#101012" : "#F6F6F7";
  // Шапку мессенджера красим в тон страницы, иначе получается стык двух тем.
  try { tg?.setHeaderColor?.(background); tg?.setBackgroundColor?.(background); } catch (e) { /* старый клиент */ }
  try {
    vkBridge?.send?.("VKWebAppSetViewSettings", {
      status_bar_style: dark ? "light" : "dark",
      action_bar_color: background,
    });
  } catch (e) { /* вне ВК */ }
  // У рекламы своя картинка для тёмной темы — баннеры подменяются сразу, без перезапуска.
  try { window.dispatchEvent?.(new CustomEvent("timora:theme")); } catch (e) { /* старый WebView */ }
}

/** Тёмная ли сейчас тема: явный выбор (data-theme) или системная настройка. */
function isDarkTheme() {
  const mode = document.documentElement.getAttribute("data-theme");
  if (mode === "dark" || mode === "light") return mode === "dark";
  return !!window.matchMedia?.("(prefers-color-scheme: dark)").matches;
}

function detectTheme() {
  if (IS_VK) {
    const appearance = new URLSearchParams(VK_QUERY).get("vk_appearance");
    if (appearance === "dark" || appearance === "light") return appearance;
    return "";
  }
  const scheme = tg?.colorScheme;
  return scheme === "dark" || scheme === "light" ? scheme : "";
}

/* Выбор в профиле: «Системная» (по умолчанию) — как в мессенджере, либо всегда светлая
   или тёмная. Хранится на этом устройстве; boot.js применяет его ещё до отрисовки. */
const THEME_KEY = "timora.theme";
const THEME_CHOICES = ["system", "light", "dark"];

function themeChoice() {
  try {
    const value = localStorage.getItem(THEME_KEY);
    return THEME_CHOICES.includes(value) ? value : "system";
  } catch (e) { return "system"; }
}

function currentTheme() {
  const choice = themeChoice();
  return choice === "system" ? detectTheme() : choice;
}

function renderThemeChoice() {
  const choice = themeChoice();
  for (const value of THEME_CHOICES) {
    const button = document.getElementById(`theme-${value}`);
    button?.classList.toggle("on", value === choice);
    button?.setAttribute("aria-checked", String(value === choice));
  }
  const note = document.getElementById("theme-note");
  if (note) {
    note.textContent = choice === "light" ? "Всегда светлая"
      : choice === "dark" ? "Всегда тёмная"
      : `Системная — как в ${IS_VK ? "ВКонтакте" : "Telegram"}`;
  }
}

function setThemeChoice(value) {
  if (!THEME_CHOICES.includes(value)) return;
  try {
    if (value === "system") localStorage.removeItem(THEME_KEY); else localStorage.setItem(THEME_KEY, value);
  } catch (e) { /* приватный режим: тема продержится до закрытия */ }
  applyTheme(value === "system" ? detectTheme() : value);
  renderThemeChoice();
}

/* ── Праздничное оформление (holidays.js) ──────────────────────────────────
   По умолчанию включено и работает по календарю: за 7 дней до праздника и 5 после. Новый год — с 25 ноября по 12 января.
   «Вручную» — оформление выбранного праздника держится, пока человек его не сменит. */
function renderHolidaySettings() {
  const H = window.TimoraHolidays;
  if (!H) return;
  const s = H.settings();
  const active = H.render();
  const toggle = document.getElementById("holiday-toggle");
  document.getElementById("holiday-switch")?.classList.toggle("on", s.on);
  toggle?.classList.toggle("on", s.on);
  toggle?.setAttribute("aria-checked", String(s.on));
  const options = document.getElementById("holiday-options");
  if (options) options.hidden = !s.on;
  for (const mode of ["auto", "manual"]) {
    const button = document.getElementById(`holiday-${mode}`);
    button?.classList.toggle("on", s.mode === mode);
    button?.setAttribute("aria-checked", String(s.mode === mode));
  }
  const picks = document.getElementById("holiday-picks");
  if (picks) {
    picks.hidden = !s.on || s.mode !== "manual";
    if (!picks.childElementCount) {
      for (const holiday of H.list) {
        const chip = document.createElement("button");
        chip.type = "button";
        chip.className = "holiday-chip";
        chip.dataset.holiday = holiday.id;
        chip.textContent = `${holiday.icon} ${holiday.title}`;
        chip.addEventListener("click", () => { haptic(); H.update({ pick: holiday.id }); renderHolidaySettings(); });
        picks.appendChild(chip);
      }
    }
    picks.querySelectorAll(".holiday-chip").forEach(chip => chip.classList.toggle("on", chip.dataset.holiday === s.pick));
  }
  const note = document.getElementById("holiday-note");
  if (note) {
    note.textContent = !s.on ? "Выключено"
      : s.mode === "manual" ? `Вручную: ${H.list.find(h => h.id === s.pick)?.title || ""}`
      : active ? `Сейчас: ${active.holiday.title} · до ${H.untilText(active.until)}`
      : (next => next ? `Само включится ${H.untilText(next.from)}: ${next.holiday.title}` : "Само включается к праздникам")(H.upcoming());
  }
}

function watchHolidays() {
  renderHolidaySettings();
  document.getElementById("holiday-toggle")?.addEventListener("click", () => {
    haptic();
    window.TimoraHolidays?.update({ on: !window.TimoraHolidays.settings().on });
    renderHolidaySettings();
  });
  for (const mode of ["auto", "manual"]) {
    document.getElementById(`holiday-${mode}`)?.addEventListener("click", () => {
      haptic();
      window.TimoraHolidays?.update({ mode });
      renderHolidaySettings();
    });
  }
}

function watchTheme() {
  applyTheme(currentTheme());
  renderThemeChoice();
  // Тему можно поменять, не закрывая мини-апп, — реагируем на все три источника,
  // пока человек не выбрал светлую или тёмную сам.
  try { tg?.onEvent?.("themeChanged", () => applyTheme(currentTheme())); } catch (e) {}
  try {
    vkBridge?.subscribe?.(event => {
      const type = event?.detail?.type;
      if (type === "VKWebAppUpdateConfig" && themeChoice() === "system") {
        const appearance = event.detail.data?.appearance;
        applyTheme(appearance === "dark" || appearance === "light" ? appearance : "");
      }
    });
  } catch (e) {}
  window.matchMedia?.("(prefers-color-scheme: dark)").addEventListener?.("change", () => {
    if (themeChoice() === "system" && !document.documentElement.hasAttribute("data-theme")) applyTheme("");
  });
  for (const value of THEME_CHOICES) {
    document.getElementById(`theme-${value}`)?.addEventListener("click", () => { haptic(); setThemeChoice(value); });
  }
}

/* Открытие внешних ссылок: в Telegram — через SDK, в ВК — обычным переходом. */
function openExternal(url) {
  if (!url) return;
  if (IS_VK) { window.open(url, "_blank", "noopener,noreferrer"); return; }
  if (/t\.me\//.test(url) && tg?.openTelegramLink) { tg.openTelegramLink(url); return; }
  if (tg?.openLink) { tg.openLink(url); return; }
  window.open(url, "_blank", "noopener,noreferrer");   // без доступа чужой страницы к окну мини-аппа
}

const NSK_TZ = "Asia/Novosibirsk";   // запасной пояс: если вуз не сообщил свой
// Пояс вуза (Екатеринбург UTC+5, Новосибирск UTC+7): «сегодня» и «сейчас» считаем по нему.
function scheduleTz() {
  try { return currentInstitution()?.tz || NSK_TZ; } catch (e) { return NSK_TZ; }
}
const state = {
  user: null,
  // Группу помним между запусками: это позволяет начать грузить расписание
  // СРАЗУ, не дожидаясь ответа /session (экономит целый round-trip).
  group: safeRead("timora.group") || "",
  link: null,
  selectedDate: startOfToday(),
  weekStart: null,
  lessonsByDay: {},   // "yyyy-mm-dd" -> lessons[]
  scheduleUpdatedAt: {},
  scheduleErrors: {},
  scheduleVersion: 0,
  exams: [],
  grades: [],
  groups: [],
  eios: null,         // только логин и состояние; пароль не сохраняем в state
  roles: null,        // посещаемость: номер, галочка, заявка (с сервера, /api/mini/session)
  att: null,          // сегодняшние пары для кнопки «Отметиться» (/api/mini/att/me)
  institution: "",    // id вуза; пока пуст — показываем экран выбора
  institutions: [],
  gradesLoading: false,
  consumedLinkCode: "",
};

// ── Локальная память между запусками ───────────────────────────────────────
// Мини-апп открывают часто и ненадолго, а сеть в мессенджере медленная. Поэтому
// последнюю группу и расписание держим в браузере: экран заполняется мгновенно,
// а свежие данные подтягиваются фоном и заменяют показанное.
const SCHEDULE_CACHE_KEY = "timora.schedule.v2";
// Сохранённое расписание показываем сразу при открытии, свежее приходит следом (SCHEDULE_FRESH_TTL).
// Было 12 часов — утром кэш с вечера уже выбрасывался, и главная ждала сеть (с VPN и без — секунды).
const SCHEDULE_CACHE_TTL = 3 * 24 * 60 * 60 * 1000;
// Повторное открытие в течение трёх минут берёт расписание из памяти без сети.
const SCHEDULE_FRESH_TTL = 3 * 60 * 1000;
const SCHEDULE_CACHE_DAYS = 35;
let scheduleSaveTimer = null;

function rememberGroup(name) {
  try { localStorage.setItem("timora.group", name || ""); } catch (e) { /* приватный режим */ }
}

function loadScheduleCache() {
  try {
    const raw = safeRead(SCHEDULE_CACHE_KEY);
    if (!raw) return;
    const data = JSON.parse(raw);
    if (!data || data.group !== state.group || data.institution !== state.institution) return;
    for (const [day, lessons] of Object.entries(data.days || {}).slice(0, SCHEDULE_CACHE_DAYS)) {
      const updatedAt = Number(data.updatedAt?.[day]);
      if (!/^\d{4}-\d{2}-\d{2}$/.test(day) || !Array.isArray(lessons) ||
          !Number.isFinite(updatedAt) || updatedAt > Date.now() || Date.now() - updatedAt > SCHEDULE_CACHE_TTL) continue;
      if (data.winterSession !== 2 && state.institution === "sibsutis" &&
          (winterSessionOn(day) || ["12-20", "12-21", "12-22"].includes(day.slice(5)))) continue;
      state.lessonsByDay[day] = scheduleEntries(lessons, day);
      state.scheduleUpdatedAt[day] = updatedAt;
    }
  } catch (e) { /* битый кэш просто игнорируем */ }
}

function saveScheduleCache() {
  if (scheduleSaveTimer !== null) return;
  scheduleSaveTimer = setTimeout(flushScheduleCache, 250);
}

function flushScheduleCache() {
  if (scheduleSaveTimer === null) return;
  clearTimeout(scheduleSaveTimer);
  scheduleSaveTimer = null;
  try {
    const days = {}, updatedAt = {};
    Object.keys(state.lessonsByDay)
      .filter(day => Date.now() - state.scheduleUpdatedAt[day] <= SCHEDULE_CACHE_TTL)
      .sort((a, b) => state.scheduleUpdatedAt[b] - state.scheduleUpdatedAt[a])
      .slice(0, SCHEDULE_CACHE_DAYS).forEach(day => {
        days[day] = state.lessonsByDay[day];
        updatedAt[day] = state.scheduleUpdatedAt[day];
      });
    localStorage.setItem(SCHEDULE_CACHE_KEY, JSON.stringify({
      institution: state.institution, group: state.group, updatedAt, days, winterSession: 2,
    }));
  } catch (e) { /* переполнение хранилища не должно ломать приложение */ }
}

// ── Утилиты ────────────────────────────────────────────────────────────────

/* Расписание составлено по Новосибирску, поэтому «сегодня» и «сейчас» считаем
   в этом поясе, а не в часовом поясе телефона: иначе у студента в поездке
   подсветка текущей пары и подпись «через X мин» врут. */
function nskParts(date = new Date()) {
  try {
    const tz = scheduleTz();
    const cache = nskParts.formatters || (nskParts.formatters = {});
    const formatter = cache[tz] || (cache[tz] = new Intl.DateTimeFormat("ru-RU", {
      timeZone: tz, year: "numeric", month: "2-digit", day: "2-digit",
      hour: "2-digit", minute: "2-digit", hour12: false,
    }));
    const parts = formatter.formatToParts(date);
    const out = {};
    for (const part of parts) if (part.type !== "literal") out[part.type] = Number(part.value);
    if (out.hour === 24) out.hour = 0;
    return out;
  } catch (e) {
    return { year: date.getFullYear(), month: date.getMonth() + 1, day: date.getDate(),
             hour: date.getHours(), minute: date.getMinutes() };
  }
}
function startOfToday() { const p = nskParts(); const d = new Date(p.year, p.month - 1, p.day); d.setHours(0, 0, 0, 0); return d; }
// Выбор языка в профиле: «Как в аккаунте» — по языку Telegram/ВКонтакте (boot.js). Смена — перезапуск страницы.
document.addEventListener("DOMContentLoaded", () => {
  const select = document.getElementById("lang-select");
  if (!select) return;
  let saved = "";
  try { saved = localStorage.getItem("timora.lang") || ""; } catch (e) { /* хранилище недоступно */ }
  select.value = saved || "auto";
  select.addEventListener("change", () => {
    try {
      if (select.value === "auto") localStorage.removeItem("timora.lang");
      else localStorage.setItem("timora.lang", select.value);
    } catch (e) { /* без хранилища выбор живёт до перезапуска */ }
    location.reload();
  });
});
// Язык дат и чисел — как у интерфейса (i18n.js).
const LOCALE = (window.I18N && I18N.locale) || "ru-RU";
const tr = text => (window.I18N ? I18N.t(text) : text);
function key(d) { return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`; }
function ddmmyyyy(d) { return `${String(d.getDate()).padStart(2, "0")}.${String(d.getMonth() + 1).padStart(2, "0")}.${d.getFullYear()}`; }
function addDays(d, n) { const c = new Date(d); c.setDate(c.getDate() + n); c.setHours(0, 0, 0, 0); return c; }
function mondayOf(d) { const wd = (d.getDay() + 6) % 7; return addDays(d, -wd); }
function sameDay(a, b) { return key(a) === key(b); }
function winterSessionOn(day, institution = state.institution) {
  const date = day.slice(5);
  return institution === "sibsutis" && ((date >= "12-23" && date <= "12-31") || (date >= "01-01" && date <= "01-29"));
}
function scheduleEntries(lessons, day) {
  if (!winterSessionOn(day)) return lessons;
  return lessons.filter(lesson => ["exam", "consultation", "preexam"].includes(lesson.kind) ||
    /^(?:пред[\s-]*экз|экзам|экз\b|конс(?:ульт|\b))/i.test(String(lesson.type || "").trim()));
}
function esc(s) { return String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c])); }
function plural(n, one, few, many) {
  // Другие языки — свои правила склонения (i18n.js): «1 lesson / 2 lessons», в китайском и казахском одна форма.
  if (window.I18N && I18N.lang !== "ru") return I18N.plural(n, one, few, many);
  const m100 = Math.abs(n) % 100, m10 = Math.abs(n) % 10;
  if (m100 >= 11 && m100 <= 14) return many;
  if (m10 === 1) return one;
  if (m10 >= 2 && m10 <= 4) return few;
  return many;
}
function minutesOf(t) {
  const match = /^(\d{1,2}):(\d{1,2})$/.exec(String(t ?? ""));
  if (!match) return null;
  const hour = Number(match[1]), minute = Number(match[2]);
  return hour < 24 && minute < 60 ? hour * 60 + minute : null;
}
function nowMinutes() { const p = nskParts(); return p.hour * 60 + p.minute; }

function haptic(style = "light") {
  try { tg?.HapticFeedback?.impactOccurred?.(style); } catch (e) { /* вне Telegram недоступно */ }
  // Во ВКонтакте тот же отклик даёт мост клиента; ошибку (веб-версия без вибро) глушим.
  if (IS_VK) vkBridge?.send?.("VKWebAppTapticImpactOccurred", { style })?.catch?.(() => {});
}

function toast(text) {
  const el = document.getElementById("toast");
  el.textContent = text;
  el.classList.add("show");
  clearTimeout(toast._t);
  toast._t = setTimeout(() => el.classList.remove("show"), 2200);
}

// ATH-5-01. Подписанные параметры запуска (initData) живут ограниченное время; сервер отвечает 401 с кодом
// init_data_expired. Перезагрузка страницы заставляет мессенджер выдать свежие параметры, поэтому перезагружаем
// один раз: отметка в sessionStorage не даёт зациклиться, если свежих параметров не появилось, — тогда честно
// просим открыть мини-апп заново. Отметку снимает первый успешный ответ после перезагрузки.
const INIT_RELOAD_KEY = "timora.initdata.reload";
function reloadForInitData() {
  let store = null;
  try { store = window.sessionStorage; } catch (e) { /* хранилище закрыто: без отметки перезагрузка зациклится */ }
  if (!store) return false;
  try {
    if (store.getItem(INIT_RELOAD_KEY)) return false;
    store.setItem(INIT_RELOAD_KEY, String(Date.now()));
  } catch (e) { return false; }
  location.reload();
  return true;
}
function initReloadSucceeded() {
  try { window.sessionStorage?.removeItem(INIT_RELOAD_KEY); } catch (e) { /* без хранилища перезагрузки не было */ }
}

async function api(path, body, signal, format = "json") {
  const controller = new AbortController();
  const cancel = () => controller.abort();
  signal?.addEventListener("abort", cancel, { once: true });
  if (signal?.aborted) cancel();
  // Оценки и справки идут с сайта вуза — отвечают медленно, ждём их дольше. Для заказа
  // справки это особенно важно: оборвав ожидание, студент нажал бы ещё раз и заказал дважды.
  const slow = path === "grades" || path === "certificates" || path === "certificates/order"
    || path === "study-practice/quiz" || path === "textbooks/upload" || path === "textbooks/pdf";
  const timeout = setTimeout(() => controller.abort(),
    path === "certificates/order" ? 110000 : slow ? 65000 : path === "session" ? 12000 : 20000);
  const options = { method: "POST", headers: { "Content-Type": "application/json" }, signal: controller.signal };
  options.body = JSON.stringify({ initData: INIT, ...(body || {}) });
  try {
    // Домен API выбирает apiroute.js (смена сети, VPN); без него — свой домен, как раньше.
    const router = typeof ApiRoute !== "undefined" && ApiRoute.router;
    if (path === "session" && router?.prepare) await router.prepare(controller.signal);
    const response = router
      ? await router.request(path, options)
      : await fetch(`/api/mini/${path}`, options);
    if (!response.ok) {
      const data = await response.json().catch(() => ({}));
      // EIOS-BE: каждая ошибка ЭИОС отвечает машинным кодом (eios_auth, eios_throttled, …). Это НЕ
      // «сеанс мини-аппа истёк»: неверный пароль ЭИОС в «Справках» не значит, что студента
      // разлогинило, — показываем готовый текст сервера как есть.
      const eiosCode = typeof data?.code === "string" && data.code.startsWith("eios_");
      // Подпись запуска устарела: один раз перезагружаем страницу, повторный отказ — уже без перезагрузки.
      const message = response.status === 401 && data?.code === "init_data_expired" && reloadForInitData()
        ? "Сеанс истёк, обновляем…"
        : response.status === 401 && path !== "grades" && !eiosCode
          ? "Сеанс истёк. Закройте мини-апп и откройте его снова."
          : typeof data.detail === "string" ? data.detail : "Не удалось загрузить данные. Попробуйте ещё раз.";
      // Код ответа нужен экранам: например, 409 от ЭИОС значит «войдите заново».
      const error = new Error(message);
      error.status = response.status;
      error.code = typeof data?.code === "string" ? data.code : "";
      throw error;
    }
    initReloadSucceeded();
    return format === "binary" ? await response.arrayBuffer() : await response.json();
  } catch (error) {
    if (signal?.aborted) throw error;
    if (controller.signal.aborted) throw new Error("Сервер не ответил вовремя. Проверьте соединение и попробуйте ещё раз.");
    throw error;
  } finally {
    clearTimeout(timeout);
    signal?.removeEventListener("abort", cancel);
  }
}

// Кнопки карточек состояний работают через один общий обработчик: разметка карточки
// получается одинаковой при каждой перерисовке, и её можно не пересоздавать.
const cardActions = new Map();
function hashText(text) {
  let h = 5381;
  for (let i = 0; i < text.length; i++) h = (h * 33 + text.charCodeAt(i)) | 0;
  return (h >>> 0).toString(36);
}
function stateCard(glyph, head, note, actionText, action) {
  let button = "";
  if (actionText) {
    const id = hashText(`${glyph}|${head}|${note}|${actionText}`);
    if (action) cardActions.set(id, action);
    button = `<button class="secondary small" data-act="${id}" style="margin-top:12.5px">${esc(actionText)}</button>`;
  }
  return `<div class="card state"><div class="glyph">${glyph}</div><div class="head">${esc(head)}</div><div class="muted">${esc(note || "")}</div>${button}</div>`;
}
document.addEventListener("click", event => {
  const button = event.target.closest?.("[data-act]");
  if (button) cardActions.get(button.dataset.act)?.();
});

/** Меняет разметку, только если она действительно другая: без лишней перерисовки
 *  экран не мигает, когда фоном приходят те же данные. */
function setHTML(el, html) {
  if (!el || el.__html === html) return false;
  el.innerHTML = html;
  el.__html = html;
  return true;
}

function skeleton(rows = 3) {
  return Array.from({ length: rows }, () => `
    <div class="card compact">
      <div class="skeleton" style="width:40%"></div>
      <div class="skeleton" style="width:70%;margin-top:9px"></div>
    </div>`).join("");
}

// ── Навигация ──────────────────────────────────────────────────────────────

// Карточки «въезжают» только при открытии вкладки. Раньше анимация повторялась при
// каждом обновлении данных — при запуске экран дёргался по 4–5 раз подряд.
let entranceTimer = 0;
function playEntrance(screen) {
  document.querySelectorAll(".screen.entering").forEach(s => s.classList.remove("entering"));
  if (!screen) return;
  screen.classList.add("entering");
  clearTimeout(entranceTimer);
  entranceTimer = setTimeout(() => screen.classList.remove("entering"), 520);
}

// Вложенные экраны: к какой вкладке относятся и что делает «Назад» (заполняется ниже).
const NESTED_SCREENS = { chats: { parent: "profile" }, teachers: { parent: "study" }, starosta: { parent: "profile" },
  myatt: { parent: "study" }, certs: { parent: "study" }, grades: { parent: "study" },
  retakes: { parent: "study" }, gradesauth: { parent: "study" } };

// Статистика экранов (./allstatick в админ-боте): код вкладки, без содержимого; тот же экран подряд — один раз.
let lastScreenSent = "";
function trackScreen(code) {
  if (!code || code === lastScreenSent || !INIT) return;
  lastScreenSent = code;
  api("screen", { screen: code }).catch(() => {});
}

function showTab(tab) {
  trackScreen(tab);
  document.querySelectorAll(".screen").forEach(s => s.classList.remove("active"));
  const screen = document.getElementById(`screen-${tab}`);
  // Активируем синхронно: отложенный callback старого нажатия мог открыть две вкладки.
  screen?.classList.add("active");
  playEntrance(screen);
  window.TimoraHolidays?.render();
  if (tab === "home") {
    const today = startOfToday();
    rollScheduleDay(today);
    if (state.group && state.lessonsByDay[key(today)] === undefined) loadDay(today);
    renderHome();
  }
  if (tab === "schedule") { renderSchedule(); showSwipeHint(); }
  if (tab === "map") setTimeout(initMap, 30);
  if (tab === "study") {
    loadExams();
    window.TimoraSheets?.load();
    window.TimoraRetakes?.load();
    // Оценки при запуске не пришли (сбой сети) — подтягиваем сами, а не ждём «Обновить оценки».
    if (state.eios?.saved && !state.grades.length && !state.gradesLoading && institutionHas("grades")) loadGrades(true, true);
  }
  if (tab === "retakes") {
    renderSessionExams();
    loadExams();
    window.TimoraRetakes?.load();
  }
  if (tab === "profile") { ensureVKStatus(); ensureTGStatus(); loadTeacherProfile(); }
  // Системная кнопка «Назад» Telegram видна только на вложенных экранах.
  try { if (NESTED_SCREENS[tab]) tg?.BackButton?.show?.(); else tg?.BackButton?.hide?.(); } catch (e) { /* старый клиент */ }
  const tabKey = NESTED_SCREENS[tab]?.parent || tab;
  document.querySelectorAll(".tabbar button").forEach(button => {
    const active = button.dataset.tab === tabKey;
    button.classList.toggle("active", active);
    button.setAttribute("aria-current", active ? "page" : "false");
  });
  window.scrollTo({ top: 0 });
  if (tab === "home") showDownloadOffer();
  tg?.HapticFeedback?.selectionChanged?.();
  if (IS_VK) vkBridge?.send?.("VKWebAppTapticSelectionChanged")?.catch?.(() => {});
}

document.querySelectorAll(".tabbar button").forEach(b => b.addEventListener("click", () => {
  haptic();
  showTab(b.dataset.tab);
}));
document.querySelectorAll("[data-goto]").forEach(el => el.addEventListener("click", () => showTab(el.dataset.goto)));

// ── Главная ────────────────────────────────────────────────────────────────

const dismissedDownloadOffers = new Set();
const clickedDownloadPlatforms = new Set();
let visibleDownloadOfferKey;
let downloadObservation;
let downloadImpressionSent = false;

function downloadPlatform(agent = globalThis.navigator, host = tg) {
  const platform = String(host?.platform || "").toLowerCase();
  if (platform === "ios" || platform === "android") return platform;
  const ua = agent?.userAgent || "";
  if (/Android/i.test(ua)) return "android";
  if (/iPhone|iPad|iPod/i.test(ua) || (/Macintosh/i.test(ua) && agent.maxTouchPoints > 1)) return "ios";
  return "";
}

function downloadEvent(code) {
  api("screen", { screen: code }).catch(() => {});
}

function recordDownloadImpression() {
  if (downloadImpressionSent) return;
  downloadImpressionSent = true;
  downloadObservation?.disconnect();
  downloadEvent("download_offer");
}

function downloadOfferKey() {
  if (!INIT || !state.user?.id) return "";
  return "timora.download-offer.dismissed.v2." + (IS_VK ? "vk" : "telegram") + "." + state.user.id;
}

function showDownloadOffer() {
  const offer = document.getElementById("app-download-offer");
  if (!offer || !document.getElementById("screen-home")?.classList.contains("active")) return;
  const key = downloadOfferKey();
  if (!key || dismissedDownloadOffers.has(key) || safeRead(key) === "1") {
    offer.hidden = true;
    downloadObservation?.disconnect();
    visibleDownloadOfferKey = undefined;
    return;
  }
  if (visibleDownloadOfferKey === key && !offer.hidden) return;
  visibleDownloadOfferKey = key;

  const platform = downloadPlatform();
  offer.setAttribute("data-device", platform);
  const links = document.getElementById("app-download-platforms");
  const preferred = platform && links?.querySelector?.(`[data-download-platform="${platform}"]`);
  if (preferred) links.prepend(preferred);
  offer.hidden = false;
  downloadObservation?.disconnect();
  downloadImpressionSent = false;
  if (typeof globalThis.IntersectionObserver === "function") {
    downloadObservation = new IntersectionObserver(entries => {
      if (!offer.hidden && entries.some(entry => entry.isIntersecting && entry.intersectionRatio >= 0.5)) {
        recordDownloadImpression();
      }
    }, { threshold: 0.5 });
    downloadObservation.observe(offer);
  } else {
    recordDownloadImpression();
  }
}

function dismissDownloadOffer() {
  const offer = document.getElementById("app-download-offer");
  const key = downloadOfferKey();
  if (!offer || offer.hidden || !key) return;
  recordDownloadImpression();
  downloadEvent("download_dismiss");
  dismissedDownloadOffers.add(key);
  try { localStorage.setItem(key, "1"); } catch (_) { /* Скрываем до закрытия мини-аппа без хранилища. */ }
  offer.hidden = true;
}

document.getElementById("app-download-close")?.addEventListener("click", dismissDownloadOffer);
document.getElementById("app-download-offer")?.addEventListener("click", event => {
  const link = event.target.closest?.("a[data-download-platform]");
  const platform = link?.dataset.downloadPlatform;
  if (platform !== "ios" && platform !== "android") return;
  const key = downloadOfferKey() + ":" + platform;
  if (!clickedDownloadPlatforms.has(key)) {
    clickedDownloadPlatforms.add(key);
    recordDownloadImpression();
    downloadEvent("download_" + platform);
  }
  if (!IS_VK && tg?.openLink) {
    try { tg.openLink(link.href); event.preventDefault(); } catch (_) { /* Обычная ссылка остаётся доступной. */ }
  }
});

function renderHome() {
  showDownloadOffer();
  const name = state.user?.firstName || "студент";
  const hour = nskParts().hour;
  const greet = hour < 5 ? "Доброй ночи" : hour < 12 ? "Доброе утро" : hour < 18 ? "Добрый день" : "Добрый вечер";
  document.getElementById("greeting").textContent = `${greet}, ${name}`;
  document.getElementById("today-date").textContent =
    startOfToday().toLocaleDateString(LOCALE, { weekday: "long", day: "numeric", month: "long" }).replace(/^./, c => c.toUpperCase());

  const todayKey = key(startOfToday());
  const session = winterSessionOn(todayKey);
  const today = state.lessonsByDay[todayKey];
  const nextBox = document.getElementById("home-next");
  const todayBox = document.getElementById("home-today");
  const groupLabel = document.getElementById("home-day-group");
  if (groupLabel) groupLabel.textContent = state.group;
  state.heroLesson = null;

  if (!state.group) {
    setHTML(nextBox, stateCard("🎓", "Выберите группу", "Без неё расписание не загрузится.", "Открыть профиль", () => showTab("profile")));
    setHTML(todayBox, "");
  } else if (today === undefined && state.scheduleErrors[todayKey]) {
    setHTML(nextBox, stateCard("⚠️", "Расписание не загрузилось", state.scheduleErrors[todayKey], "Повторить", () => loadDay(startOfToday(), true)));
    setHTML(todayBox, "");
  } else if (today === undefined) {
    setHTML(nextBox, skeleton(1));
    setHTML(todayBox, skeleton(2));
  } else {
    const now = nowMinutes();
    const ordered = [...today].sort((a, b) => (minutesOf(a.start) || 0) - (minutesOf(b.start) || 0));
    const activeLessons = ordered.filter(lesson => lesson.status !== "canceled");
    const current = activeLessons.find(lesson => {
      const start = minutesOf(lesson.start), end = minutesOf(lesson.end);
      return start !== null && end !== null && start <= now && now < end;
    });
    const next = current || activeLessons.find(l => (minutesOf(l.start) || 0) > now);
    const remaining = current && settings.lessonCountdown ? minutesLeft(current) : null;
    const pill = current
      ? (remaining == null ? "" : `Осталось ${remaining} ${plural(remaining, "минута", "минуты", "минут")}`)
      : (next ? countdown(next.start) : "");

    state.heroLesson = next || null;
    setHTML(nextBox, next ? `
      <div class="card ink shadow lesson-hero-card${kindClass(next)}${session ? " session-entry" : ""}${current ? " lesson-hero-current" : ""}">
        <div class="seasonal-baubles" aria-hidden="true"></div>
        <div class="row between">
          <div class="overline hero-status">${current ? "Идёт сейчас" : session ? "Следующее событие сессии" : "Следующая пара"}</div>
          ${pill ? `<span class="badge">${esc(pill)}</span>` : ""}
        </div>
        <div class="hero-subject" data-tr="s">${esc(next.name)}</div>
        <div class="muted lesson-hero-time" style="margin-top:9px;font-size:13px">${esc(next.start)}${next.end ? " — " + esc(next.end) : ""}${next.room && !lessonParts(next).length ? " · " + esc(lessonRoom(next)) : ""}
        ${current ? `<span class="seasonal-timer" role="progressbar" aria-label="Прошло времени пары"
          aria-valuemin="0" aria-valuemax="100" data-start="${minutesOf(current.start)}" data-end="${minutesOf(current.end)}">
          <span class="seasonal-rail"><span class="seasonal-characters" aria-hidden="true"><img class="seasonal-marker" alt="">
          <span class="seasonal-snow-dust"></span>
          <span class="seasonal-vampire"><i class="vampire-cape"></i>
          ${["rear", "front"].map(side => `<i class="vampire-leg ${side}"><i class="vampire-shin"><i class="vampire-shoe"></i></i></i>`).join("")}
          <i class="vampire-torso"></i></span>
          ${[1, 2, 3].map(n => `<img class="seasonal-bat bat-${n}" alt="" decoding="async">`).join("")}</span></span></span>` : ""}
        </div>
        ${lessonParts(next).length ? subgroupsHtml(next) : next.teachers?.length ? `<div class="tertiary" style="margin-top:7.5px" data-tr="p">${esc(next.teachers.join(", "))}</div>` : ""}
        ${homeNotesHtml(next)}
        ${heroActionsHtml(next)}
        ${attActionHtml(next)}
      </div>` : stateCard(activeLessons.length ? "🌙" : "🌿",
        activeLessons.length ? "Учебный день завершён" : today.length ? (session ? "Все события на сегодня отменены" : "Все пары сегодня отменены")
          : (session ? "Событий сессии на сегодня пока нет" : "Сегодня пар нет"),
        activeLessons.length ? "Все занятия на сегодня завершились." : "Расписание на другие дни — во вкладке «Расписание»."));

    setHTML(todayBox, today.length
      ? withWindows(ordered, l => lessonRow(l, l === current, session), session)
      : stateCard("🌿", session ? "Событий сессии пока нет" : "Пар на сегодня нет",
          "Проверьте другой день во вкладке «Расписание»."));
  }

  window.TimoraHolidays?.trackLesson();

  // Плитки «события сессии», «средний балл» и карточка «Ближайший дедлайн» с главной убраны (11.11): всё это — в «Учёбе».
}

// ── Реклама на главной ─────────────────────────────────────────────────────
// Верхняя полоска (6:1) и центральная карточка (2:1) — независимые баннеры: у каждого
// своя картинка и своя ссылка. Верхняя статична, а центральная состоит из «слотов»,
// которые сами сменяют друг друга каждые rotateSeconds (владелец меняет /timerslot).
// Список приходит с сессией; последний храним локально, чтобы при следующем открытии
// баннеры стояли на месте сразу. Нет рекламы или студент её отключил — блоков нет вовсе.
const PROMO_KEY = "timora.promo";
const PROMO_ROTATE_KEY = "timora.promo.rotate";
const ADS_OFF_KEY = "timora.ads.off";
const promoSeen = new Map();
let stopPromoVisibility = () => {};
const ads = { off: safeRead(ADS_OFF_KEY) === "1", busy: false };
// С какой рекламы начинать: при каждом открытии — со случайной, чтобы показы делились поровну.
let promoStart = -1;
let promoTimer = 0;
let promoRotate = Number(safeRead(PROMO_ROTATE_KEY)) || 10;   // по умолчанию 10 с, как на сервере
try { localStorage.removeItem("timora.promo.hidden"); } catch (e) { /* ключ прошлой версии */ }
try { localStorage.removeItem("timora.ai.model"); } catch (e) { /* Timora AI убран из мини-аппа */ }

function readJSON(key, fallback) {
  try { return JSON.parse(localStorage.getItem(key) || "") ?? fallback; } catch (e) { return fallback; }
}

// Картинки рекламы лежат ещё и в Cache Storage: HTTP-кэш WebView мессенджера система
// чистит, и баннер снова ехал через границу. Здесь он живёт, пока его не снимут с показа.
const PROMO_CACHE = "timora-promo-v1";
const promoObjectURLs = new Map();

function promoCacheable(url) {
  return typeof caches !== "undefined" && typeof URL === "function" && typeof URL.createObjectURL === "function" &&
    /^\/api\/mini\/media\/banners\/[0-9a-f]{16}t?d?\.jpg$/.test(url || "");
}

async function promoImageSrc(url) {
  if (promoObjectURLs.has(url)) return promoObjectURLs.get(url);
  if (!promoCacheable(url)) return url;
  try {
    const cache = await caches.open(PROMO_CACHE);
    let response = await cache.match(url);
    if (!response) {
      response = await fetch(url);
      if (!response.ok) return url;
      await cache.put(url, response.clone());
    }
    const objectURL = URL.createObjectURL(await response.blob());
    promoObjectURLs.set(url, objectURL);
    return objectURL;
  } catch (e) {
    return url;                      // Cache Storage недоступен — обычная загрузка
  }
}

function prunePromoCache(keep) {
  if (typeof caches === "undefined") return;
  caches.open(PROMO_CACHE)
    .then(cache => cache.keys().then(requests => requests.forEach(request => {
      if (!keep.has(new URL(request.url).pathname)) cache.delete(request);
    })))
    .catch(() => {});
}

/** Реклама по вузам: баннер без списка вузов — для всех, со списком — только студентам этих вузов. */
function promoShown(banner, institution = state.institution) {
  const chosen = Array.isArray(banner?.institutions) ? banner.institutions : [];
  return !chosen.length || chosen.includes(institution);
}

/** Картинка баннера под текущую тему: у рекламы есть светлая и тёмная версии (у старых — только светлая). */
function promoImage(banner) {
  return isDarkTheme() && banner.imageDark ? banner.imageDark : banner.image;
}

function applyBanners(list, off, rotateSeconds) {
  if (typeof off === "boolean") setAdsOffLocal(off);
  if (Number(rotateSeconds) >= 2) {
    promoRotate = Number(rotateSeconds);
    try { localStorage.setItem(PROMO_ROTATE_KEY, String(promoRotate)); } catch (e) { /* не критично */ }
  }
  if (!Array.isArray(list)) return;
  const banners = list.filter(b => b && b.id && b.image && b.link).slice(0, 10);
  try { localStorage.setItem(PROMO_KEY, JSON.stringify(banners)); } catch (e) { /* не критично */ }
  // Все картинки текущей темы — сразу и параллельно: листаемые слоты тоже должны быть готовы к показу.
  // Вторая тема подгрузится, когда её включат: через границу лишнего не тянем.
  if (!ads.off) {
    banners.filter(b => promoShown(b)).forEach(b => {
      const url = promoImage(b);
      if (promoCacheable(url)) { promoImageSrc(url); return; }
      if (typeof Image === "function") { const img = new Image(); img.decoding = "async"; img.src = url; }
    });
    prunePromoCache(new Set(banners.flatMap(b => [b.image, b.imageDark].filter(Boolean))));
  }
  renderPromo(banners);
}

/** Готовая картинка из Cache Storage — сразу в src; иначе адрес подставится, когда кэш ответит. */
function promoImgAttrs(url) {
  const ready = promoObjectURLs.get(url);
  if (ready) return `src="${esc(ready)}"`;
  return promoCacheable(url) ? `data-promo="${esc(url)}"` : `src="${esc(url)}"`;
}

function setAdsOffLocal(off) {
  ads.off = off;
  try { localStorage.setItem(ADS_OFF_KEY, off ? "1" : "0"); } catch (e) { /* не критично */ }
  renderAdsSetting();
}

function renderPromo(list = readJSON(PROMO_KEY, [])) {
  const topBox = document.getElementById("home-promo-top");
  const box = document.getElementById("home-promo");
  if (!box || !topBox) return;
  // Сервер присылает рекламу всех вузов — показываем ту, что для выбранного; смена вуза перерисовывает.
  const all = ads.off || !Array.isArray(list) ? [] : list.filter(b => promoShown(b));
  const rotate = items => {
    if (items.length < 2) return items;
    const start = (promoStart < 0 ? (promoStart = Math.floor(Math.random() * 1000)) : promoStart) % items.length;
    return [...items.slice(start), ...items.slice(0, start)];
  };
  const top = rotate(all.filter(b => b.place === "top"));
  const main = rotate(all.filter(b => b.place !== "top"));
  const signature = [top, main].map(group => group.map(b => b.id + promoImage(b)).join(",")).join("|") + "|" + promoRotate;
  if (box.dataset.signature === signature) return;     // тот же набор — не перерисовываем картинки
  box.dataset.signature = signature;
  stopPromoVisibility();
  stopPromoVisibility = () => {};

  setHTML(topBox, top.length ? `
    <button class="ad-top" type="button" data-ad="${esc(top[0].id)}" aria-label="Реклама">
      <img ${promoImgAttrs(promoImage(top[0]))} alt="" decoding="async" fetchpriority="high">
      <span class="ad-tag">Реклама</span>
    </button>` : "");

  setHTML(box, main.length ? `
    <div class="ad-card" role="region" aria-label="Реклама">
      <div class="ad-track">
        ${main.map((b, i) => `
          <button class="ad-slide" type="button" data-ad="${esc(b.id)}" aria-label="Реклама ${i + 1} из ${main.length}">
            <img ${promoImgAttrs(promoImage(b))} alt="" decoding="async" ${i ? "" : 'fetchpriority="high"'}>
          </button>`).join("")}
        ${main.length > 1 ? `
          <button class="ad-slide ad-clone" type="button" data-ad="${esc(main[0].id)}" aria-hidden="true" tabindex="-1">
            <img ${promoImgAttrs(promoImage(main[0]))} alt="" decoding="async">
          </button>` : ""}
      </div>
      <span class="ad-tag">Реклама</span>
      ${main.length > 1 ? `<div class="ad-dots">${main.map((_, i) => `<i class="${i ? "" : "on"}"></i>`).join("")}</div>` : ""}
    </div>` : "");

  const byId = Object.fromEntries([...top, ...main].map(b => [b.id, b]));
  [topBox, box].forEach(container => {
    container.querySelectorAll("img").forEach(img => {
      if (img.dataset.promo) promoImageSrc(img.dataset.promo).then(src => { if (img.isConnected) img.src = src; });
      const done = () => { img.classList.add("ready"); img.parentElement?.classList.add("loaded"); };
      if (img.complete && img.naturalWidth) done(); else img.addEventListener("load", done, { once: true });
      // Картинка не загрузилась — прячем место под неё, а не показываем пустую рамку.
      img.addEventListener("error", () => img.closest(".ad-top, .ad-card")?.classList.add("hidden"), { once: true });
    });
    container.querySelectorAll("[data-ad]").forEach(el => el.addEventListener("click", () => {
      const banner = byId[el.dataset.ad];
      if (!banner) return;
      haptic();
      promoEvent(banner.id, "click");
      openExternal(banner.link);
    }));
  });
  stopPromoVisibility = observePromoVisibility([
    ...topBox.querySelectorAll("[data-ad]"), ...box.querySelectorAll("[data-ad]")
  ]);
  const track = box.querySelector(".ad-track");
  if (!track) return;
  const dots = box.querySelectorAll(".ad-dots i");
  // Слоты едут только вперёд по кругу (просьба владельца 29.09): за последним стоит копия первого;
  // доехали до неё — незаметно перескакиваем на настоящий первый, и дальше снова вперёд: 1 → 2 → 1 → 2…
  const position = () => Math.round(track.scrollLeft / Math.max(1, track.clientWidth));
  const current = () => position() % main.length;
  track.addEventListener("scroll", () => {
    dots.forEach((dot, i) => dot.classList.toggle("on", i === current()));
    clearTimeout(track.loopTimer);
    track.loopTimer = setTimeout(() => {
      if (main.length > 1 && position() >= main.length) track.scrollTo({ left: 0, behavior: "instant" });
    }, 140);
  }, { passive: true });
  startPromoRotation(track, main.length, current);
}

// Сменилась тема — баннеры перерисуются с картинкой для неё (подпись набора учитывает выбранную картинку).
try { window.addEventListener?.("timora:theme", () => renderPromo()); } catch (e) { /* вне браузера */ }

/** Центральные слоты сменяются сами по кругу и только вперёд; пока студент листает пальцем — ждём. */
function startPromoRotation(track, count, current) {
  clearInterval(promoTimer);
  promoTimer = 0;
  if (count < 2) return;
  const every = Math.max(2, promoRotate) * 1000;
  let resumeAt = 0;
  const hold = () => { resumeAt = Date.now() + every; };
  track.addEventListener("pointerdown", hold, { passive: true });
  track.addEventListener("touchstart", hold, { passive: true });
  promoTimer = setInterval(() => {
    // Скрытая вкладка или другой экран — не крутим: показ засчитывается, только когда видно.
    if (document.hidden || Date.now() < resumeAt || !track.isConnected) return;
    if (!document.getElementById("screen-home")?.classList.contains("active")) return;
    // Следующий слот, картинка которого уже загружена: пустую рамку не показываем. Номер позиции идёт
    // дальше вперёд (count — копия первого в конце ленты), назад лента не прокручивается никогда.
    const slides = track.querySelectorAll(".ad-slide img");
    const from = current();
    let next = -1;
    for (let step = 1; step < count; step++) {
      const i = (from + step) % count;
      if (!slides[i] || slides[i].classList.contains("ready")) { next = from + step; break; }
    }
    // За копией первого ленты нет: если первый ещё не загрузился, подождём, а не поедем назад.
    if (next < 0 || next > count) return;
    track.scrollTo({ left: next * track.clientWidth, behavior: "smooth" });
  }, every);
}

function observePromoVisibility(banners) {
  if (!banners.length || typeof IntersectionObserver !== "function") return () => {};
  const inViewport = new Set();
  const timers = new Map();
  const isEligible = element => {
    const image = element.querySelector("img");
    return !document.hidden && element.isConnected && inViewport.has(element) &&
      image?.complete && image.naturalWidth > 0;
  };
  const cancel = element => { clearTimeout(timers.get(element)); timers.delete(element); };
  const check = element => {
    if (!isEligible(element)) { cancel(element); return; }
    if (!timers.has(element)) {
      timers.set(element, setTimeout(() => {
        timers.delete(element);
        if (isEligible(element)) promoEvent(element.dataset.ad, "view", true);
      }, 1000));
    }
  };
  const observer = new IntersectionObserver(entries => {
    for (const entry of entries) {
      if (entry.isIntersecting && entry.intersectionRatio >= 0.5) inViewport.add(entry.target);
      else inViewport.delete(entry.target);
      check(entry.target);
    }
  }, { threshold: [0, 0.5] });
  const visibility = () => banners.forEach(check);
  const loaded = banners.map(element => {
    const img = element.querySelector("img");
    const notify = () => check(element);
    img?.addEventListener("load", notify);
    observer.observe(element);
    return [img, notify];
  });
  document.addEventListener("visibilitychange", visibility);
  return () => {
    observer.disconnect();
    banners.forEach(cancel);
    loaded.forEach(([img, notify]) => img?.removeEventListener("load", notify));
    document.removeEventListener("visibilitychange", visibility);
  };
}

function promoEvent(id, kind, visible = false) {
  const now = Date.now();
  if (kind === "view") {
    if (now - (promoSeen.get(id) || 0) < 1800000) return;
    promoSeen.set(id, now);
  }
  api("banner/event", { id, kind, visible }).catch(() => {
    if (kind === "view" && promoSeen.get(id) === now) promoSeen.delete(id);
  });
}

// ── Бот в групповом чате (только Telegram) ─────────────────────────────────
// Настройки выбираются здесь, а добавление — стандартным выбором чата Telegram:
// бот не может вступить в чат по ссылке сам, его добавляет участник чата.
const chats = { list: [], loaded: false, editing: null, busy: false, waitTimer: 0, groupsFor: "" };

function chatsSummary(chat) {
  const parts = [chat.group];
  parts.push(chat.daily ? `расписание в ${chat.time}` : "без расписания");
  if (chat.changes) parts.push("изменения");
  return parts.join(" · ");
}

function renderChatsRow() {
  const row = document.getElementById("chats-row");
  if (!row) return;
  row.hidden = IS_VK || !INIT && !DEV;
  const note = document.getElementById("chats-note");
  if (note) note.textContent = chats.list.length
    ? `Подключён к ${chats.list.length} ${plural(chats.list.length, "чату", "чатам", "чатам")}`
    : "Присылает расписание группы в ваш чат Telegram";
}

function renderChatsList() {
  const box = document.getElementById("chats-list");
  if (!box) return;
  // setHTML: пока ждём появления бота, список опрашивается каждые 3 с — без изменений не перерисовываем.
  setHTML(box, chats.list.length ? chats.list.map(chat => `
    <div class="card compact row between" data-chat="${chat.chatId}" style="margin-bottom:7.5px">
      <div class="grow"><div class="strong">${esc(chat.title || "Чат")}</div><div class="muted">${esc(chatsSummary(chat))}</div></div>
      <span class="tertiary">Настроить</span>
    </div>`).join("") : (chats.loaded ? '<div class="muted">Бот пока не добавлен ни в один чат.</div>' : skeleton(1)));
  renderChatsRow();
}

async function loadChats() {
  try {
    const data = await api("chats", {});
    chats.list = Array.isArray(data.chats) ? data.chats : [];
  } catch (e) { /* покажем то, что есть */ }
  chats.loaded = true;
  renderChatsList();
}

function setSwitch(id, on) {
  const row = document.getElementById(id);
  row?.classList.toggle("on", on);
  row?.querySelector(".switch")?.classList.toggle("on", on);
}
function switchOn(id) { return !!document.getElementById(id)?.classList.contains("on"); }

async function fillChatGroups(institution) {
  if (chats.groupsFor === institution) return;
  chats.groupsFor = institution;
  const list = document.getElementById("chat-group-list");
  try {
    const data = await api("groups", { institution });
    if (chats.groupsFor !== institution) return;
    list.innerHTML = (data.groups || []).map(g => `<option value="${esc(g.name)}"></option>`).join("");
  } catch (e) { list.innerHTML = ""; }
}

function openChatForm(chat = null) {
  chats.editing = chat;
  const select = document.getElementById("chat-inst");
  select.innerHTML = state.institutions.map(i => `<option value="${esc(i.id)}">${esc(i.short)}</option>`).join("");
  select.value = chat?.institution || state.institution || state.institutions[0]?.id || "";
  document.getElementById("chat-group").value = chat?.group || state.group || "";
  document.getElementById("chat-time").value = chat?.time || "07:00";
  setSwitch("chat-daily-row", chat ? chat.daily : true);
  setSwitch("chat-changes-row", chat ? chat.changes : true);
  setSwitch("chat-ads-row", chat ? chat.ads : true);
  document.getElementById("chat-time-wrap").hidden = !switchOn("chat-daily-row");
  document.getElementById("chat-save").textContent = chat ? "Сохранить" : "Выбрать чат и добавить бота";
  document.getElementById("chat-remove").hidden = !chat;
  document.getElementById("chat-hint").hidden = !!chat;
  document.getElementById("chats-heading").textContent = chat ? (chat.title || "Настройки чата") : "Новый чат";
  document.getElementById("chats-list-view").hidden = true;
  document.getElementById("chats-form-view").hidden = false;
  document.getElementById("chats-back").textContent = "‹ Назад";
  window.scrollTo({ top: 0 });
  fillChatGroups(select.value);
}

function showChatsList() {
  chats.editing = null;
  document.getElementById("chats-heading").textContent = "Бот в чате";
  document.getElementById("chats-list-view").hidden = false;
  document.getElementById("chats-form-view").hidden = true;
  document.getElementById("chats-back").textContent = "‹ Профиль";
  window.scrollTo({ top: 0 });
  renderChatsList();
}

// Отдельный экран, а не выезжающая панель: в Telegram панель у нижнего края
// прыгала при смене вида и при открытии клавиатуры, а её части выходили за экран.
function openChatsScreen() {
  haptic();
  showTab("chats");
  showChatsList();
  loadChats();
}

function chatsGoBack() {
  if (!document.getElementById("chats-form-view").hidden) { showChatsList(); return; }
  clearInterval(chats.waitTimer);
  showTab("profile");
}

function chatFormPayload() {
  return {
    chatId: chats.editing?.chatId || 0,
    institution: document.getElementById("chat-inst").value,
    group: document.getElementById("chat-group").value.trim(),
    daily: switchOn("chat-daily-row"),
    time: document.getElementById("chat-time").value || "07:00",
    changes: switchOn("chat-changes-row"),
    ads: switchOn("chat-ads-row"),
  };
}

async function saveChat() {
  if (chats.busy) return;
  const payload = chatFormPayload();
  if (!payload.group) { toast("Укажите группу"); return; }
  const button = document.getElementById("chat-save");
  chats.busy = true; button.disabled = true;
  try {
    if (chats.editing) {
      const data = await api("chats/update", payload);
      chats.list = chats.list.map(c => c.chatId === data.chat.chatId ? data.chat : c);
      toast("Настройки чата сохранены");
      showChatsList();
    } else {
      const data = await api("chats/invite", payload);
      const before = new Set(chats.list.map(c => c.chatId));
      openExternal(data.link);
      showChatsList();
      toast("Выберите чат в Telegram — бот пришлёт туда сообщение");
      // Ждём, пока бот появится в чате: список обновится сам.
      clearInterval(chats.waitTimer);
      const started = Date.now();
      chats.waitTimer = setInterval(async () => {
        if (Date.now() - started > 3 * 60 * 1000) { clearInterval(chats.waitTimer); return; }
        await loadChats();
        const added = chats.list.find(c => !before.has(c.chatId));
        if (added) { clearInterval(chats.waitTimer); haptic("medium"); toast(`Бот добавлен в «${added.title || "чат"}»`); }
      }, 3000);
    }
  } catch (e) {
    toast(e.message || "Не удалось сохранить");
  } finally {
    chats.busy = false; button.disabled = false;
  }
}

function confirmAction(text) {
  text = tr(text);   // окна Telegram и браузера — не DOM, их переводим сами
  if (typeof tg?.showConfirm === "function" && tg.isVersionAtLeast?.("6.2")) {
    return new Promise(resolve => { try { tg.showConfirm(text, ok => resolve(!!ok)); } catch (e) { resolve(window.confirm(text)); } });
  }
  return Promise.resolve(window.confirm(text));
}

async function removeChat() {
  const chat = chats.editing;
  if (!chat || chats.busy) return;
  if (!(await confirmAction(`Убрать бота Timora из чата «${chat.title || "чат"}»?`))) return;
  chats.busy = true;
  try {
    await api("chats/remove", { chatId: chat.chatId });
    chats.list = chats.list.filter(c => c.chatId !== chat.chatId);
    toast("Бот убран из чата");
    showChatsList();
  } catch (e) {
    toast(e.message || "Не удалось убрать бота");
  } finally {
    chats.busy = false;
  }
}

document.getElementById("chats-row")?.addEventListener("click", openChatsScreen);
document.getElementById("chats-back")?.addEventListener("click", chatsGoBack);
NESTED_SCREENS.chats.back = chatsGoBack;
try {
  tg?.BackButton?.onClick?.(() => {
    const active = document.querySelector(".screen.active")?.id?.replace("screen-", "");
    NESTED_SCREENS[active]?.back?.();
  });
} catch (e) { /* старый клиент */ }
document.getElementById("chats-list")?.addEventListener("click", event => {
  const el = event.target.closest("[data-chat]");
  const chat = el && chats.list.find(c => String(c.chatId) === el.dataset.chat);
  if (chat) openChatForm(chat);
});
document.getElementById("chats-add")?.addEventListener("click", () => openChatForm());
document.getElementById("chat-save")?.addEventListener("click", saveChat);
document.getElementById("chat-remove")?.addEventListener("click", removeChat);
document.getElementById("chat-inst")?.addEventListener("change", event => fillChatGroups(event.target.value));
["chat-daily-row", "chat-changes-row", "chat-ads-row"].forEach(id => document.getElementById(id)?.addEventListener("click", () => {
  haptic();
  setSwitch(id, !switchOn(id));
  if (id === "chat-daily-row") document.getElementById("chat-time-wrap").hidden = !switchOn(id);
}));

// ── Преподаватели (СибГУТИ) ────────────────────────────────────────────────
const TEACHERS_CACHE_KEY = "timora.teachers.v1";
const teachersView = { list: [], institution: "", loading: null, selected: null, weekStart: null, weeks: {}, request: null };

function renderTeachersRow() {
  const row = document.getElementById("teachers-row");
  if (row) row.hidden = !institutionHas("teachers") || !currentInstitution();
  const certs = document.getElementById("certs-row");
  if (certs) certs.hidden = !institutionHas("certificates") || !currentInstitution();
  // Все строки блока скрыты — прячем и сам блок, чтобы не оставался пустой отступ.
  const retakesRow = document.getElementById("retakes-row");
  if (retakesRow) retakesRow.hidden = !(state.institution === "sibsutis" && state.group);
  const tools = ["study-cards-open", "study-quiz-open", "retakes-row", "gradesauth-row", "myatt-row", "certs-row", "teachers-row"].map(id => document.getElementById(id)).filter(Boolean);
  document.querySelector(".study-tools")?.toggleAttribute("hidden", tools.every(el => el.hidden));
}

// ── Справки из ЭИОС ────────────────────────────────────────────────────────
// Виды — ровно те, что принимает форма ЭИОС; этап заявки считает сервер по тексту статуса.
const CERT_STAGES = {
  submitted: { short: "Принята", title: "Заявка принята", icon: "📨", detail: "ЭИОС получил заявку и передал её в работу" },
  processing: { short: "Готовят", title: "Справку готовят", icon: "⚙️", detail: "Справку оформляют и подписывают" },
  ready: { short: "Готова", title: "Готова — можно забирать", icon: "✅", detail: "Справка ждёт вас — возьмите студенческий" },
  issued: { short: "Выдана", title: "Выдана", icon: "🤝", detail: "Справку уже забрали" },
  rejected: { short: "Отклонена", title: "Заявку отклонили", icon: "✕", detail: "Причину уточните в дирекции института или закажите заново" },
};
const CERT_STEPS = ["submitted", "processing", "ready", "issued"];
const CERT_HINTS = [
  [/требован/i, "🏛", "Что вы студент — для работы, общежития, военкомата"],
  [/сесси/i, "📊", "Оценки за сессию"],
  [/пенсион/i, "💳", "Для пенсии по потере кормильца"],
  [/соцзащит/i, "💗", "Для пособий и льгот"],
  [/приказ/i, "🗂", "Зачисление, переводы, отчисление"],
];
const certs = { items: [], types: [], loaded: false, loading: null, error: "", selected: "", amount: 1, busy: false,
  open: "", maxAmount: 4 };

function certHint(title) {
  return CERT_HINTS.find(([re]) => re.test(title)) || [null, "📄", "Электронная заявка в ЭИОС"];
}

function certStage(item) {
  return CERT_STAGES[item.stage] ? item.stage : "submitted";
}

function openCertificates() {
  showTab("certs");
  renderCertificates();
  loadCertificates(false);
}

/** Кнопка «заказать справку» в чате с ботом открывает мини-апп с ?screen=certs. */
let certsLinkDone = false;
let certificatesContext = 0;
function openCertificatesFromLink() {
  if (certsLinkDone || new URLSearchParams(location.search).get("screen") !== "certs") return;
  certsLinkDone = true;
  if (state.institution && institutionHas("certificates")) openCertificates();
}

function loadCertificates(force) {
  if (certs.loading) return certs.loading;
  const context = certificatesContext;
  certs.loading = api("certificates", { force: !!force })
    .then(data => {
      if (context !== certificatesContext) return;
      certs.items = Array.isArray(data.items) ? data.items : [];
      certs.types = Array.isArray(data.types) && data.types.length ? data.types : certs.types;
      certs.maxAmount = Number(data.maxAmount) || 4;
      certs.error = "";
      certs.loaded = true;
    })
    .catch(e => {
      if (context !== certificatesContext) return;
      certs.error = e.message || "Не получилось загрузить справки"; certs.loaded = true;
    })
    .finally(() => {
      if (context !== certificatesContext) return;
      certs.loading = null; renderCertificates();
    });
  return certs.loading;
}

function certProgress(stage) {
  const step = stage === "rejected" ? 0 : CERT_STEPS.indexOf(stage);
  return `<div class="cert-progress ${stage}" aria-hidden="true">${CERT_STEPS.map((_, i) =>
    `<i class="${i <= step ? "on" : ""}" style="--i:${i}"></i>`).join("")}</div>`;
}

function certTimeline(item) {
  const stage = certStage(item);
  const steps = stage === "rejected" ? ["submitted", "rejected"] : CERT_STEPS;
  const current = stage === "rejected" ? 1 : CERT_STEPS.indexOf(stage);
  return `<div class="cert-timeline">${steps.map((key, i) => {
    const state = i < current ? "done" : i === current ? "current" : "pending";
    return `<div class="tl-step ${state} ${key}" style="--i:${i}">
      <span class="tl-dot">${esc(CERT_STAGES[key].icon)}</span>
      <div class="grow"><div class="${state === "current" ? "strong" : ""}">${esc(CERT_STAGES[key].title)}</div>
        ${state === "current" ? `<div class="tertiary">${esc(CERT_STAGES[key].detail)}</div>` : ""}</div>
    </div>`;
  }).join("")}</div>
  ${item.status ? `<div class="tertiary" style="margin-top:9px">Статус в ЭИОС: «${esc(item.status)}»${item.updated ? ` · обновлён ${esc(item.updated)}` : ""}</div>` : ""}`;
}

function renderCertificates() {
  const orderBox = document.getElementById("certs-order");
  const historyBox = document.getElementById("certs-history");
  if (!orderBox || !historyBox) return;
  const ngmu = state.institution === "ngmu";
  const types = certs.types;
  const selected = certs.selected;
  setHTML(orderBox, `<div class="cert-types" role="radiogroup">${types.map(title => {
      const [, icon, hint] = certHint(title);
      const on = title === selected;
      return `<button type="button" class="card compact cert-type${on ? " on" : ""}" data-cert-type="${esc(title)}" role="radio" aria-checked="${on}">
        <span class="cert-icon">${icon}</span>
        <span class="grow"><span class="strong">${esc(title)}</span><span class="muted">${esc(hint)}</span></span>
        <span class="cert-check">${on ? "✓" : ""}</span>
      </button>`;
    }).join("")}</div>
    ${selected ? `<div class="card compact row between amount-row">
      <div><div class="strong">Экземпляров</div><div class="muted">до ${certs.maxAmount} за одну заявку</div></div>
      <div class="stepper">
        <button type="button" data-cert-amount="-1" ${certs.amount <= 1 ? "disabled" : ""} aria-label="Меньше">−</button>
        <span aria-live="polite">${certs.amount}</span>
        <button type="button" data-cert-amount="1" ${certs.amount >= certs.maxAmount ? "disabled" : ""} aria-label="Больше">+</button>
      </div></div>` : ""}
    ${types.length ? `<button type="button" id="cert-order" ${!selected || certs.busy ? "disabled" : ""}>${
      certs.busy ? "Отправляем в вуз…" : selected ? `Заказать · ${esc(selected)}` : "Выберите справку"}</button>` : ""}
    ${ngmu ? '<p><a href="https://ngmu.ru/login" target="_blank" rel="noopener noreferrer">Открыть личный кабинет НГМУ</a></p>' : ""}`);

  if (!certs.loaded) { setHTML(historyBox, skeleton(2)); return; }
  const warn = certs.error ? `<div class="person-warn" style="margin-bottom:9px">${esc(certs.items.length
    ? `Не обновилось: ${certs.error}` : certs.error)}</div>` : "";
  if (!certs.items.length) {
    setHTML(historyBox, warn + (certs.error ? '<button type="button" class="secondary small cert-refresh" data-cert-refresh>Обновить</button>' : stateCard("📄", "Заявок пока нет",
      "Справки, заказанные здесь или на сайте вуза, появятся в этом списке.")));
    return;
  }
  // Шкалы заполняются с анимацией один раз — при появлении списка, а не на каждое нажатие.
  historyBox.classList.toggle("settled", !!certs.settled);
  if (!certs.settled) setTimeout(() => { certs.settled = true; historyBox.classList.add("settled"); }, 1200);
  setHTML(historyBox, warn + certs.items.map(item => {
    const stage = certStage(item);
    const [, icon] = certHint(item.text || "");
    const open = certs.open === item.id;
    const meta = [item.created ? `от ${item.created}` : "", Number(item.amount) > 1 ? `${item.amount} экз.` : ""].filter(Boolean).join(" · ");
    return `<div class="card compact cert-row${open ? " open" : ""}" data-cert="${esc(item.id)}" role="button" aria-expanded="${open}">
      <div class="row" style="align-items:flex-start">
        <span class="cert-icon small">${icon}</span>
        <div class="grow"><div class="strong">${esc(item.text)}</div><div class="muted">${esc(meta || item.status || "")}</div></div>
        <span class="badge cert-badge ${stage}">${esc(CERT_STAGES[stage].short)}</span>
      </div>
      ${certProgress(stage)}
      ${open ? certTimeline(item) : ""}
    </div>`;
  }).join("") + `<button type="button" class="secondary small cert-refresh" data-cert-refresh>Обновить статусы</button>`);
}

async function orderCertificate() {
  if (certs.busy || !certs.selected) return;
  const context = certificatesContext;
  certs.busy = true;
  renderCertificates();
  try {
    const before = new Set(certs.items.map(i => i.id));
    const data = await api("certificates/order", { type: certs.selected, amount: certs.amount });
    if (context !== certificatesContext) return;
    certs.items = Array.isArray(data.items) ? data.items : certs.items;
    const fresh = certs.items.find(i => !before.has(i.id) && i.text === certs.selected) || certs.items.find(i => i.text === certs.selected);
    certs.open = fresh?.id || "";
    certs.selected = ""; certs.amount = 1; certs.error = "";
    haptic("medium");
    const done = document.getElementById("cert-done");
    if (done) { done.hidden = false; setTimeout(() => { done.hidden = true; }, 1400); }
  } catch (e) {
    if (context !== certificatesContext) return;
    if (e.status) {
      toast(e.message || "ЭИОС не принял заявку — попробуйте ещё раз");
    } else {
      // Ответ не дошёл (сеть, долгий ЭИОС) — заявка могла уйти. Не предлагаем повторить
      // вслепую, а перечитываем список: повторный заказ сервер всё равно не пропустит.
      toast("Ответ от ЭИОС не дошёл — проверяем, появилась ли заявка в списке");
      certs.selected = ""; certs.amount = 1;
      certs.busy = false;
      loadCertificates(true);
    }
  } finally {
    if (context === certificatesContext) {
      certs.busy = false;
      renderCertificates();
    }
  }
}

NESTED_SCREENS.certs.back = () => showTab("study");
document.getElementById("certs-row")?.addEventListener("click", () => { haptic(); openCertificates(); });
document.getElementById("certs-back")?.addEventListener("click", () => { haptic(); showTab("study"); });
document.getElementById("screen-certs")?.addEventListener("click", event => {
  const target = event.target;
  let el;
  if ((el = target.closest?.("[data-cert-type]"))) {
    haptic();
    certs.selected = certs.selected === el.dataset.certType ? "" : el.dataset.certType;
    certs.amount = 1;
    renderCertificates();
    return;
  }
  if ((el = target.closest?.("[data-cert-amount]"))) {
    haptic();
    certs.amount = Math.max(1, Math.min(certs.maxAmount, certs.amount + Number(el.dataset.certAmount)));
    renderCertificates();
    return;
  }
  if (target.closest?.("#cert-order")) { haptic(); orderCertificate(); return; }
  if (target.closest?.("[data-cert-refresh]")) {
    haptic(); certs.loaded = false; certs.settled = false; renderCertificates(); loadCertificates(true); return;
  }
  if ((el = target.closest?.("[data-cert]"))) {
    haptic();
    certs.open = certs.open === el.dataset.cert ? "" : el.dataset.cert;
    renderCertificates();
  }
});

function loadTeachers() {
  const institution = state.institution;
  if (teachersView.institution === institution && teachersView.list.length) return Promise.resolve();
  const cached = readJSON(TEACHERS_CACHE_KEY, null);
  if (cached && cached.institution === institution && Array.isArray(cached.list) && Date.now() - cached.at < 24 * 3600 * 1000) {
    teachersView.list = cached.list; teachersView.institution = institution;
    return Promise.resolve();
  }
  if (teachersView.loading) return teachersView.loading;
  teachersView.loading = api("teachers", { institution }).then(data => {
    teachersView.list = (data.teachers || []).map(t => ({ name: t.name, subjects: t.subjects || [] }));
    teachersView.institution = institution;
    try { localStorage.setItem(TEACHERS_CACHE_KEY, JSON.stringify({ institution, at: Date.now(), list: teachersView.list })); } catch (e) { /* не критично */ }
  }).catch(e => { toast(e.message || "Не удалось загрузить преподавателей"); })
    .finally(() => { teachersView.loading = null; });
  return teachersView.loading;
}

function renderTeacherResults() {
  const box = document.getElementById("teacher-results");
  if (!box) return;
  if (teachersView.loading && !teachersView.list.length) { setHTML(box, skeleton(3)); return; }
  const q = (document.getElementById("teacher-search")?.value || "").trim().toLowerCase();
  const found = q ? teachersView.list.filter(t => t.name.toLowerCase().includes(q)) : teachersView.list;
  setHTML(box, found.slice(0, 40).map(t => `
    <div class="card compact row between" data-teacher="${esc(t.name)}" style="margin-bottom:7.5px">
      <div class="grow"><div class="strong" data-tr="p">${esc(t.name)}</div>${t.subjects.length ? `<div class="muted nowrap" data-tr="s">${esc(t.subjects.slice(0, 2).join(" · "))}</div>` : ""}</div>
      <span class="tertiary">›</span>
    </div>`).join("") || '<div class="muted">Никого не нашли — проверьте фамилию.</div>');
}

async function openTeachersScreen() {
  haptic();
  showTab("teachers");
  showTeachersList();
  const pending = loadTeachers();
  renderTeacherResults();
  await pending;
  renderTeacherResults();
}

function showTeachersList() {
  teachersView.selected = null;
  teachersView.request?.abort();
  document.getElementById("teachers-heading").textContent = "Преподаватели";
  document.getElementById("teachers-back").textContent = "‹ Учёба";
  document.getElementById("teachers-list-view").hidden = false;
  document.getElementById("teacher-week-view").hidden = true;
  window.scrollTo({ top: 0 });
}

function openTeacher(name) {
  const teacher = teachersView.list.find(t => t.name === name) || { name, subjects: [] };
  teachersView.selected = teacher;
  teachersView.weekStart = mondayOf(startOfToday());
  document.getElementById("teachers-heading").textContent = teacher.name;
  document.getElementById("teacher-subjects").textContent = teacher.subjects.join(" · ");
  document.getElementById("teachers-back").textContent = "‹ Преподаватели";
  document.getElementById("teachers-list-view").hidden = true;
  document.getElementById("teacher-week-view").hidden = false;
  window.scrollTo({ top: 0 });
  loadTeacherWeek();
}

async function loadTeacherWeek() {
  const teacher = teachersView.selected;
  if (!teacher) return;
  const weekKey = `${teacher.name}|${key(teachersView.weekStart)}`;
  renderTeacherWeek();
  if (teachersView.weeks[weekKey]) return;
  teachersView.request?.abort();
  const controller = new AbortController();
  teachersView.request = controller;
  try {
    const data = await api("teacher-schedule", { teacher: teacher.name, date: ddmmyyyy(teachersView.weekStart) }, controller.signal);
    teachersView.weeks[weekKey] = Array.isArray(data.days) ? data.days : [];
  } catch (e) {
    if (controller.signal.aborted) return;
    teachersView.weeks[weekKey] = { error: e.message || "Не удалось загрузить расписание" };
  }
  if (teachersView.selected === teacher) renderTeacherWeek();
}

function renderTeacherWeek() {
  const teacher = teachersView.selected;
  const box = document.getElementById("teacher-week");
  if (!teacher || !box) return;
  const start = teachersView.weekStart, end = addDays(start, 6);
  const dayMonth = d => d.toLocaleDateString(LOCALE, { day: "numeric", month: "long" });
  document.getElementById("tw-title").textContent = start.getMonth() === end.getMonth()
    ? `${start.getDate()}–${dayMonth(end)}` : `${dayMonth(start)} – ${dayMonth(end)}`;
  const week = teachersView.weeks[`${teacher.name}|${key(start)}`];
  if (!week) { setHTML(box, skeleton(3)); return; }
  if (week.error) {
    setHTML(box, stateCard("⚠️", "Расписание не загрузилось", week.error, "Повторить", () => {
      delete teachersView.weeks[`${teacher.name}|${key(start)}`];
      loadTeacherWeek();
    }));
    return;
  }
  const today = key(startOfToday());
  const html = week.map((day, index) => {
    const lessons = day.lessons || [];
    if (!lessons.length) return "";
    const date = addDays(start, index);
    return `<div class="teacher-day">
      <div class="teacher-day-title${key(date) === today ? " today" : ""}">${esc(day.title || "")}, ${esc(dayMonth(date))}</div>
      ${lessons.map(l => `
        <div class="card compact lesson-mini">
          <div class="time"><div class="strong">${esc(l.start)}</div><div class="tertiary">${esc(l.end || "")}</div></div>
          <div class="grow">
            <div class="strong" data-tr="s">${esc(l.name)}</div>
            <div class="muted">${[l.type, l.room ? "ауд. " + l.room : ""].filter(Boolean).map(esc).join(" · ")}</div>
            ${l.groups?.length ? `<div class="tertiary teacher-groups">${esc(l.groups.join(", "))}</div>` : ""}
          </div>
        </div>`).join("")}
    </div>`;
  }).join("");
  setHTML(box, html || stateCard("🌿", "На этой неделе пар нет", "Посмотрите соседние недели."));
}

function shiftTeacherWeek(delta) {
  haptic();
  teachersView.weekStart = delta === 0 ? mondayOf(startOfToday()) : addDays(teachersView.weekStart, delta * 7);
  loadTeacherWeek();
}

function teachersGoBack() {
  if (!document.getElementById("teacher-week-view").hidden) { showTeachersList(); renderTeacherResults(); return; }
  showTab("study");
}
NESTED_SCREENS.teachers.back = teachersGoBack;

document.getElementById("teachers-row")?.addEventListener("click", openTeachersScreen);
document.getElementById("teachers-back")?.addEventListener("click", teachersGoBack);
document.getElementById("teacher-search")?.addEventListener("input", renderTeacherResults);
document.getElementById("teacher-results")?.addEventListener("click", event => {
  const el = event.target.closest("[data-teacher]");
  if (el) { haptic(); openTeacher(el.dataset.teacher); }
});
document.getElementById("tw-prev")?.addEventListener("click", () => shiftTeacherWeek(-1));
document.getElementById("tw-next")?.addEventListener("click", () => shiftTeacherWeek(1));
document.getElementById("tw-today")?.addEventListener("click", () => shiftTeacherWeek(0));

// ── Посещаемость: роль, подтверждение, кабинет старосты ───────────────────
// Галочку ставит не сам студент: синюю — староста его группы (или администратор),
// жёлтую — администратор после разговора в поддержке. Пока только СибГУТИ.
const attendance = { busy: false, editing: false, role: "student", cabinet: null, cabinetError: "", deepLinkDone: false,
  joinDone: false };
// Ссылка-приглашение старосты: ?join=123456 (Telegram, через бота) или #join=123456 (ВКонтакте).
const JOIN_CODE = (new URLSearchParams(location.search).get("join")
  || new URLSearchParams(location.hash.replace(/^#/, "")).get("join") || "").replace(/\D/g, "").slice(0, 6);
const ROLE_TITLES = { student: "студент", starosta: "староста", deputy: "заместитель старосты" };

// ── Преподаватель в профиле: вход в ЭИОС, красная галочка, приглашения ──────
// Пароль ЭИОС уходит только на проверку и нигде не хранится. Галочка — после входа почтой @sibsutis.ru.
const teacherProfile = { verified: false, invites: [], scopes: [], loaded: false, loading: false, busy: false };

function setTeacherData(data) {
  if (!data || typeof data !== "object") return;
  teacherProfile.verified = !!data.verified;
  teacherProfile.invites = data.invites || [];
  teacherProfile.scopes = data.scopes || [];
  teacherProfile.loaded = true;
  renderTeacherProfile();
}

async function loadTeacherProfile() {
  if (teacherProfile.loading || state.institution !== "sibsutis") return;
  teacherProfile.loading = true;
  try {
    setTeacherData(await api("teacher"));
  } catch (e) {
    // Блок преподавателя не обязателен: без ответа он просто остаётся в прежнем виде.
  } finally {
    teacherProfile.loading = false;
  }
}

function renderTeacherProfile() {
  renderStarostaApply();
  const sibsutis = state.institution === "sibsutis";
  const badge = document.getElementById("teacher-badge");
  if (badge) {
    const shown = sibsutis && teacherProfile.verified;
    badge.hidden = !shown;
    setHTML(badge, shown ? badgeSvg("teacher") : "");
  }
  const box = document.getElementById("teacher-block");
  if (!box) return;
  // Скрыто, пока не включено «Я преподаватель» в настройках; подтверждённый преподаватель окно видит всегда (приглашения).
  const shown = sibsutis && (settings.teacherMode || teacherProfile.verified);
  box.hidden = !shown;
  if (!shown) return;
  setHTML(box, teacherProfile.verified ? teacherVerifiedCard() : teacherLoginCard());
}

// ── Староста в других вузах: заявка, чтобы добавлять пары в расписание группы ──
// В СибГУТИ староста заявляется в разделе «Посещаемость». В остальных вузах посещаемости нет, но расписание меняется
// и там: староста подаёт заявку здесь, команда Timora подтверждает, и у него появляется ✏️ в «Расписании».
const starostaApply = { open: false, busy: false, error: "", role: "starosta" };

function renderStarostaApply() {
  const box = document.getElementById("starosta-apply");
  if (!box) return;
  const other = state.institution !== "sibsutis" && !!state.group;
  const r = state.roles || {};
  const mine = r.institution === state.institution && sameGroupName(r.group, state.group);
  box.hidden = !other;
  if (!other) return;
  if (mine && isLeader()) {
    setHTML(box, `<div class="card compact att-card"><div class="att-status"><span class="verify-badge">${badgeSvg("gold")}</span><div class="grow">
      <div class="strong">Вы староста группы ${esc(r.group || state.group)}</div>
      <div class="muted">Нажмите ✏️ в «Расписании», чтобы добавить пару, которой ещё нет на сайте вуза</div></div></div>
      <button type="button" data-sa="members">Код группы и заявки</button><div id="sa-members"></div></div>`);
    return;
  }
  if (mine && r.request === "starosta") {
    setHTML(box, `<div class="card compact att-card"><div class="strong">Заявка старосты отправлена</div>
      <div class="muted att-hint" style="margin-top:3.5px">Команда Timora проверит её и подтвердит. Когда это случится, в «Расписании» появится ✏️.</div></div>`);
    return;
  }
  if (mine && (r.request === "student" || r.verified)) {
    setHTML(box, `<div class="card compact att-card">${r.verified ? "Участие в группе подтверждено" : "Заявка отправлена старосте"}</div>`);
    return;
  }
  if (!starostaApply.open) {
    setHTML(box, `<div class="card compact att-card"><div class="strong">Вы староста группы ${esc(state.group)}?</div>
      <div class="muted att-hint" style="margin-top:3.5px">Расписание меняется, а сайт вуза обновляется позже. Добавляйте пары сами — их увидит вся группа, с подписью «добавил староста».</div>
      <div class="att-actions"><button type="button" data-sa="open">Я староста</button>
      <button type="button" data-sa="join">Подтвердить участие в группе</button></div></div>`);
    return;
  }
  const v = key => esc(r[key] || state.profile?.[key] || "");
  const student = starostaApply.role === "student";
  setHTML(box, `<div class="card compact att-card"><div class="strong">${student ? "Участие в группе" : "Заявка старосты"} · ${esc(state.group)}</div>
    <div class="att-form">
      <div><label class="field" for="sa-last">Фамилия</label><input id="sa-last" autocomplete="family-name" maxlength="60" value="${v("lastName")}"></div>
      <div><label class="field" for="sa-first">Имя</label><input id="sa-first" autocomplete="given-name" maxlength="60" value="${v("firstName")}"></div>
      <div><label class="field" for="sa-middle">Отчество</label><input id="sa-middle" autocomplete="additional-name" maxlength="60" value="${v("middleName")}"></div>
      ${student ? '<div><label class="field" for="sa-code">Код от старосты (необязательно)</label><input id="sa-code" inputmode="numeric" maxlength="6"></div>' : ""}
      <div class="muted att-hint">${student ? "Староста увидит ваше ФИО и группу, чтобы подтвердить участие." : "Команда Timora увидит ваше ФИО и группу, чтобы проверить заявку старосты."}</div>
      ${starostaApply.error ? `<div class="lessons-error" role="alert">${esc(starostaApply.error)}</div>` : ""}
      <button type="button" data-sa="send"${starostaApply.busy ? " disabled" : ""}>Отправить заявку</button>
      <button type="button" class="secondary" data-sa="cancel">Отмена</button>
    </div></div>`);
}

function renderMembership(info) {
  const box = document.getElementById("sa-members");
  if (!box) return;
  setHTML(box, `<p>Код группы: ${esc(info.invite?.code || "—")}</p>${(info.requests || []).map(request => `
    <div class="row"><span>${esc(request.fullName)}</span>
    <button type="button" data-sa="approve" data-member="${esc(request.userId)}">Принять</button>
    <button type="button" data-sa="reject" data-member="${esc(request.userId)}">Отклонить</button></div>`).join("")}`);
}

document.getElementById("starosta-apply")?.addEventListener("click", async event => {
  const action = event.target.closest?.("[data-sa]")?.dataset.sa;
  if (!action) return;
  if (action === "members" || action === "approve" || action === "reject") {
    try {
      const info = action === "members" ? await api("roles/group", {})
        : await api("roles/decide", { userId: event.target.closest("[data-sa]").dataset.member, approve: action === "approve" });
      renderMembership(info);
    } catch (error) { toast(error.message); }
    return;
  }
  if (action === "open" || action === "join") {
    starostaApply.role = action === "join" ? "student" : "starosta";
    starostaApply.open = true; starostaApply.error = ""; renderStarostaApply(); return;
  }
  if (action === "cancel") { starostaApply.open = false; renderStarostaApply(); return; }
  if (action !== "send" || starostaApply.busy) return;
  const value = id => (document.getElementById(id)?.value || "").trim();
  const names = { lastName: value("sa-last"), firstName: value("sa-first"), middleName: value("sa-middle") };   // до перерисовки формы
  const code = value("sa-code");
  starostaApply.busy = true; starostaApply.error = ""; renderStarostaApply();
  try {
    await api("roles/settings", { enabled: true, consent: true });
    const info = await api("roles/apply", { role: starostaApply.role, ...names, ...(code ? { code } : {}),
      group: state.group, institution: state.institution });
    starostaApply.open = false;
    applyRoles(info);
    toast(info.joined ? "Участие в группе подтверждено" : "Заявка отправлена");
  } catch (error) {
    starostaApply.error = error.message;
  } finally {
    starostaApply.busy = false; renderStarostaApply();
  }
});

function teacherLoginCard() {
  const name = [state.profile?.lastName || state.user?.lastName, state.profile?.firstName || state.user?.firstName,
    state.roles?.middleName].filter(Boolean).join(" ");
  return `<div class="card compact att-card">
    <div class="strong">Вы преподаватель СибГУТИ?</div>
    <div class="muted att-hint" style="margin-top:3.5px">Войдите в ЭИОС почтой @sibsutis.ru и укажите ФИО как в списке сотрудников. Пароль проверяется только в ЭИОС и не сохраняется. После проверки появится галочка, и староста сможет пригласить вас в свой предмет.</div>
    <div class="att-form">
      <div><label class="field" for="teacher-login">Почта @sibsutis.ru</label><input id="teacher-login" type="email" autocomplete="username" placeholder="name@sibsutis.ru"></div>
      <div><label class="field" for="teacher-pass">Пароль ЭИОС</label><input id="teacher-pass" type="password" autocomplete="current-password"></div>
      <div><label class="field" for="teacher-fio">ФИО</label><input id="teacher-fio" autocomplete="name" value="${esc(name)}"></div>
      <button type="button" data-tp="verify">Проверить и войти</button>
    </div>
  </div>`;
}

function teacherVerifiedCard() {
  const invites = teacherProfile.invites.map(i => `
    <div class="card compact cab-row">
      <div class="grow"><div class="strong" data-tr="s">${esc(i.discipline)}</div>
        <div class="muted">Группа ${esc(i.study_group)} · староста пригласил вас преподавателем</div></div>
      <button type="button" data-tp-answer="${Number(i.id)}" data-tp-accept="1">Принять</button>
      <button type="button" class="secondary" data-tp-answer="${Number(i.id)}" data-tp-accept="0">Отклонить</button>
    </div>`).join("");
  return `<div class="card compact att-card">
    <div class="att-status"><span class="verify-badge teacher">${badgeSvg("teacher")}</span><div class="grow">
      <div class="strong">Преподаватель СибГУТИ</div>
      <div class="muted">Почта @sibsutis.ru подтверждена входом в ЭИОС</div></div></div>
    ${invites ? `<h2 class="section" style="margin-top:9px">Приглашения</h2>${invites}` : ""}
    <div class="att-actions"><button type="button" class="secondary" data-tp="journals">📚 Журналы моих предметов</button></div>
  </div>`;
}

async function verifyTeacher() {
  if (teacherProfile.busy) return;
  const read = id => (document.getElementById(id)?.value || "").trim();
  const login = read("teacher-login"), password = document.getElementById("teacher-pass")?.value || "", fio = read("teacher-fio");
  if (!login || !password || !fio) { toast("Укажите почту, пароль ЭИОС и ФИО"); return; }
  teacherProfile.busy = true;
  try {
    setTeacherData(await api("teacher/verify", { login, password, fio }));
    haptic("medium");
    toast("Проверено: вы преподаватель СибГУТИ");
  } catch (e) {
    toast(e.message || "Не удалось проверить");
  } finally {
    teacherProfile.busy = false;
  }
}

async function answerTeacherInvite(id, accept) {
  if (teacherProfile.busy) return;
  teacherProfile.busy = true;
  try {
    setTeacherData(await api("teacher/answer", { id, accept }));
    toast(accept ? "Приглашение принято" : "Приглашение отклонено");
  } catch (e) {
    toast(e.message || "Не получилось ответить");
  } finally {
    teacherProfile.busy = false;
  }
}

document.getElementById("teacher-block")?.addEventListener("click", event => {
  const answer = event.target.closest?.("[data-tp-answer]");
  if (answer) { haptic(); answerTeacherInvite(Number(answer.dataset.tpAnswer), answer.dataset.tpAccept === "1"); return; }
  const action = event.target.closest?.("[data-tp]")?.dataset.tp;
  if (!action) return;
  haptic();
  if (action === "verify") verifyTeacher();
  else if (action === "journals") openTeacherJournals();
});

function applyRoles(data) {
  if (data && typeof data === "object" && data.number) state.roles = data;
  renderLessonsButton();
  renderStarostaApply();
  renderAttendance();
  openCabinetFromLink();
  openLessonsFromLink();
  openJoinFromLink();
  loadMyAttendance(true);
}

/** Открыли по ссылке старосты: сразу к анкете с уже вписанным кодом группы. */
function openJoinFromLink() {
  const r = state.roles;
  if (attendance.joinDone || JOIN_CODE.length !== 6 || !r || !attendanceAvailable() || r.verified) return;
  attendance.joinDone = true;
  attendance.role = "student";
  attendance.editing = true;
  showTab("profile");
  if (!r.enabled) {
    if (!r.consent) document.getElementById("attendance-sheet")?.classList.remove("hidden");
    else setAttendanceEnabled(true);
  }
  renderAttendance();
  setTimeout(() => document.getElementById("attendance-block")?.scrollIntoView?.({ behavior: "smooth", block: "center" }), 250);
}

function attendanceAvailable() {
  return state.institution === "sibsutis" && !!state.roles?.number;
}

function isLeader() {
  return state.roles?.badge === "gold";
}

function badgeSvg(kind) {
  const title = kind === "gold" ? "Староста, подтверждён" : kind === "teacher" ? "Преподаватель, подтверждён" : "Студент, подтверждён";
  return `<svg viewBox="0 0 24 24" role="img" aria-label="${title}"><title>${title}</title>`
    + `<path fill="currentColor" d="M12 1.8l2.5 1.9 3.1-.2 1 2.9 2.6 1.8-.9 3 .9 3-2.6 1.8-1 2.9-3.1-.2L12 22.2l-2.5-1.9-3.1.2-1-2.9-2.6-1.8.9-3-.9-3 2.6-1.8 1-2.9 3.1.2z"/>`
    + `<path d="M7.8 12.3l2.8 2.8 5.6-5.8" fill="none" stroke="#fff" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
}

function renderAttendance() {
  const r = state.roles || {};
  const available = attendanceAvailable();
  const row = document.getElementById("attendance-row");
  if (row) {
    row.hidden = !available;
    row.classList.toggle("on", !!r.enabled);
    row.classList.toggle("busy", attendance.busy);
    row.setAttribute("aria-checked", r.enabled ? "true" : "false");
  }
  document.getElementById("attendance-switch")?.classList.toggle("on", !!r.enabled);

  const badge = document.getElementById("profile-badge");
  if (badge) {
    const kind = available && (r.badge === "blue" || r.badge === "gold") ? r.badge : "";
    badge.hidden = !kind;
    badge.className = `verify-badge ${kind}`;
    setHTML(badge, kind ? badgeSvg(kind) : "");
  }
  const username = document.getElementById("profile-username");
  if (username) {
    const handle = state.user?.username ? "@" + state.user.username : "";
    username.textContent = [handle, available && r.number ? `ID ${r.number}` : ""].filter(Boolean).join(" · ");
  }

  const myRow = document.getElementById("myatt-row");
  if (myRow) myRow.hidden = !attendanceActive();

  const box = document.getElementById("attendance-block");
  if (!box) return;
  box.hidden = !(available && r.enabled);
  if (box.hidden) return;
  setHTML(box, attendance.editing || (!r.verified && !r.request) ? attendanceForm(r) : attendanceStatus(r));
}

function attendanceStatus(r) {
  const who = [r.lastName, r.firstName, r.middleName].filter(Boolean).join(" ");
  const actions = [];
  let head;
  if (r.blocked) {
    head = `<span class="glyph">⛔️</span><div class="grow"><div class="strong">Отметки отключены</div><div class="muted">Администратор запретил отмечаться. Вопросы — в поддержку.</div></div>`;
    actions.push(`<button class="secondary" data-att="support">Написать в поддержку</button>`);
  } else if (r.verified) {
    const role = ROLE_TITLES[r.role] || "студент";
    head = `<span class="verify-badge ${r.badge}">${badgeSvg(r.badge)}</span><div class="grow">`
      + `<div class="strong">${esc(r.badge === "gold" ? `${role[0].toUpperCase()}${role.slice(1)} группы ${r.group}` : `Студент группы ${r.group}`)}</div>`
      + `<div class="muted">${esc(who)} · подтверждено</div></div>`;
    if (isLeader()) actions.push(`<button data-att="cabinet">📋 Кабинет старосты</button>`);
    const why = ATT_STATE_TEXT[state.att?.state];
    if (why && state.att.state !== "not_verified") actions.push(`<div class="muted att-hint">${esc(why[1])}: ${esc(why[2])}</div>`);
    actions.push(`<button class="secondary" data-att="myatt">📊 Моя посещаемость</button>`);
    if (r.request === "starosta") {
      actions.push(`<div class="muted att-hint">⏳ Заявка на роль старосты ждёт администратора. Напишите в поддержку:</div><div class="att-copy">${esc(supportText(r))}</div>`);
      actions.push(`<button class="secondary" data-att="support">Написать в поддержку</button>`);
    } else if (r.role === "student") {
      actions.push(`<button class="secondary" data-att="become-starosta">Я староста группы</button>`);
    }
  } else if (r.request === "starosta") {
    head = `<span class="glyph">⏳</span><div class="grow"><div class="strong">Заявка на роль старосты</div>`
      + `<div class="muted">${esc(who)} · ${esc(r.group)}. Чтобы администратор подтвердил роль, напишите в поддержку:</div></div>`;
    actions.push(`<div class="att-copy">${esc(supportText(r))}</div>`);
    actions.push(`<button data-att="support">Написать в поддержку</button>`);
  } else {
    const waiting = r.approvers > 0
      ? "Заявку подтвердит староста вашей группы — ему уже пришло сообщение. Быстрее — попросите у него код группы и введите его в «Изменить данные»."
      : "В вашей группе пока нет старосты в Timora. Заявку подтвердит староста, когда подключится, или администратор.";
    head = `<span class="glyph">⏳</span><div class="grow"><div class="strong">Заявка в группу ${esc(r.group)}</div>`
      + `<div class="muted">${esc(who)}. ${esc(waiting)}</div></div>`;
  }
  actions.push(`<button class="secondary" data-att="edit">Изменить данные</button>`);
  return `<div class="card compact att-card"><div class="att-status">${head}</div><div class="att-actions">${actions.join("")}</div></div>`;
}

function supportText(r) {
  return `Я староста группы ${r.group}, мой ID в Timora ${r.number}`;
}

function attendanceForm(r) {
  const draft = id => document.getElementById(id)?.value;
  const value = (id, fallback) => esc(draft(id) ?? fallback ?? "");
  const role = attendance.role;
  const note = !r.verified && r.note ? `<div class="person-warn" style="margin-top:9px">${esc(r.note)}</div>` : "";
  const warn = r.verified ? `<div class="muted att-hint">Новые ФИО или группа снимут текущую галочку — их заново подтвердит староста.</div>` : "";
  const code = draft("att-code") ?? (JOIN_CODE || "");
  const codeField = role === "student" ? `
      <div><label class="field" for="att-code">Код группы от старосты</label>
        <input id="att-code" inputmode="numeric" autocomplete="one-time-code" maxlength="6" placeholder="6 цифр — если есть" value="${esc(code)}" data-had="${code ? 1 : 0}">
        <div class="tertiary att-code-hint">${code ? "С кодом вы подтверждены сразу — ждать старосту не нужно." : "Нет кода — заявку подтвердит староста. С кодом — сразу."}</div></div>` : "";
  return `<div class="card compact att-card">
    <div class="strong">Кто вы в группе?</div>
    <div class="muted att-hint" style="margin-top:3.5px">${role === "student"
      ? "Введите код группы от старосты — и вы подтверждены сразу. Без кода заявку подтвердит староста."
      : "Старосту подтверждает администратор после сообщения в поддержку."}</div>
    ${note}
    <div class="role-seg" role="radiogroup">
      <button type="button" data-att-role="student" class="${role === "student" ? "on" : ""}" aria-pressed="${role === "student"}">Студент</button>
      <button type="button" data-att-role="starosta" class="${role === "starosta" ? "on" : ""}" aria-pressed="${role === "starosta"}">Староста</button>
    </div>
    <div class="att-form">
      <div><label class="field" for="att-last">Фамилия</label><input id="att-last" autocomplete="family-name" value="${value("att-last", r.lastName || state.user?.lastName)}"></div>
      <div><label class="field" for="att-first">Имя</label><input id="att-first" autocomplete="given-name" value="${value("att-first", r.firstName || state.user?.firstName)}"></div>
      <div><label class="field" for="att-middle">Отчество (если есть)</label><input id="att-middle" autocomplete="additional-name" value="${value("att-middle", r.middleName)}"></div>
      <div><label class="field" for="att-group">Группа</label><input id="att-group" autocapitalize="characters" placeholder="${
        code && role === "student" ? "Подставится по коду" : "Например, ИП-514"}" value="${value("att-group", r.group || (code && role === "student" ? "" : state.group))}"></div>
      ${codeField}
      ${warn}
      <button type="button" data-att="send">${role === "starosta" ? "Отправить заявку старосты" : code ? "Вступить в группу" : "Отправить заявку"}</button>
      ${r.verified || r.request ? `<button type="button" class="secondary" data-att="cancel-edit">Отмена</button>` : ""}
    </div>
  </div>`;
}

async function sendAttendance() {
  if (attendance.busy) return;
  const read = id => (document.getElementById(id)?.value || "").trim();
  const code = attendance.role === "student" ? read("att-code").replace(/\D/g, "") : "";
  const body = { role: attendance.role, lastName: read("att-last"), firstName: read("att-first"),
    middleName: read("att-middle"), group: read("att-group"), code };
  if (!body.lastName || !body.firstName) { toast("Укажите фамилию и имя"); return; }
  if (code && code.length !== 6) { toast("Код группы — 6 цифр"); return; }
  if (!body.group && !code) { toast("Укажите группу"); return; }
  attendance.busy = true;
  try {
    const data = await api("roles/apply", body);
    attendance.editing = false;
    applyRoles(data);
    haptic("medium");
    toast(data.joined ? `Готово! Вы подтверждены в группе ${data.group}`
      : data.codeNote ? data.codeNote
      : body.role === "starosta" ? "Заявка отправлена — напишите в поддержку" : "Заявка отправлена старосте");
  } catch (e) {
    toast(e.message || "Не удалось отправить заявку");
  } finally {
    attendance.busy = false;
  }
}

async function setAttendanceEnabled(enabled, consent = false) {
  if (attendance.busy) return;
  attendance.busy = true; renderAttendance();
  try {
    applyRoles(await api("roles/settings", { enabled, consent }));
    toast(enabled ? "Посещаемость включена" : "Посещаемость выключена");
  } catch (e) {
    toast(e.message || "Не удалось сохранить настройку");
  } finally {
    attendance.busy = false; renderAttendance();
  }
}

document.getElementById("attendance-row")?.addEventListener("click", () => {
  const r = state.roles || {};
  haptic();
  if (r.enabled) { setAttendanceEnabled(false); return; }
  // Первое включение — только после согласия на обработку ФИО и группы.
  if (!r.consent) { document.getElementById("attendance-sheet")?.classList.remove("hidden"); return; }
  setAttendanceEnabled(true);
});
document.getElementById("attendance-agree")?.addEventListener("click", () => {
  document.getElementById("attendance-sheet")?.classList.add("hidden");
  setAttendanceEnabled(true, true);
});
document.getElementById("attendance-cancel")?.addEventListener("click", () => {
  document.getElementById("attendance-sheet")?.classList.add("hidden");
});
document.getElementById("attendance-sheet")?.addEventListener("click", event => {
  if (event.target.id === "attendance-sheet") event.target.classList.add("hidden");
});

document.getElementById("attendance-block")?.addEventListener("input", event => {
  if (event.target.id !== "att-code") return;
  const digits = event.target.value.replace(/\D/g, "").slice(0, 6);
  if (digits !== event.target.value) event.target.value = digits;
  // Кнопка и подсказки зависят от того, есть ли код, — перерисовываем по первой/последней цифре.
  const had = event.target.dataset.had === "1", has = digits.length > 0;
  event.target.dataset.had = has ? "1" : "0";
  if (had !== has) { renderAttendance(); const input = document.getElementById("att-code"); input?.focus?.(); input?.setSelectionRange?.(9, 9); }
});
document.getElementById("attendance-block")?.addEventListener("click", event => {
  const roleButton = event.target.closest?.("[data-att-role]");
  if (roleButton) { haptic(); attendance.role = roleButton.dataset.attRole; renderAttendance(); return; }
  const action = event.target.closest?.("[data-att]")?.dataset.att;
  if (!action) return;
  haptic();
  if (action === "send") sendAttendance();
  else if (action === "edit") { attendance.editing = true; attendance.role = state.roles?.request === "starosta" ? "starosta" : "student"; renderAttendance(); }
  else if (action === "cancel-edit") { attendance.editing = false; renderAttendance(); }
  else if (action === "become-starosta") { attendance.editing = true; attendance.role = "starosta"; renderAttendance(); }
  else if (action === "support") openExternal(state.roles?.supportUrl);
  else if (action === "cabinet") openStarosta();
  else if (action === "myatt") openMyAttendance();
});

// ── Кабинет старосты ───────────────────────────────────────────────────────
// Вкладки: журнал по предметам, список группы, заявки (и заместители), настройки.
// Отметка хранится как «был / не был / уважительная», а вид таблицы — только показ.
// role: «starosta» — свой кабинет; «teacher» — журналы открытых старостой предметов (тот же экран и таблица).
const cab = { tab: "journal", overview: null, error: "", subjectId: 0, journal: null, column: -1,
  importMode: "", preview: null, busy: false, armed: 0, role: "starosta", teacherGroup: "", teacherGroups: null,
  teacherError: "", teacherData: null, teacherDataError: "", inviteDiscipline: "", teacherDraft: null };
/** Группа для запросов журнала: у преподавателя её задаёт открытый предмет, у старосты — своя группа на сервере. */
function attGroup() {
  return cab.role === "teacher" ? cab.teacherGroup : "";
}
const SCHEME_SYMBOLS = {
  plus_minus: { present: "+", absent: "−", excused: "у" },
  n: { present: "", absent: "н", excused: "у" },
  check: { present: "✓", absent: "", excused: "у" },
};
// По нажатию клетка перебирает отметки выбранного вида и снова становится пустой.
const SCHEME_CYCLE = { plus_minus: ["", "present", "absent", "excused"], n: ["", "absent", "excused"], check: ["", "present", "excused"] };
const TYPE_SHORT = { "лекционные занятия": "Лекция", "практические занятия": "Практика", "лабораторные работы": "Лабораторная" };
const MODE_SHORT = { tap: "Кнопкой", code: "Код", geo: "Гео", geo_code: "Гео + код", starosta: "Староста" };
const MODE_HINT = {
  tap: "Кнопка «Отметиться» в карточке пары",
  code: "Студент вводит 4 цифры с вашего экрана",
  geo: "Кнопка сработает только у корпуса, где идёт пара",
  geo_code: "У корпуса и с кодом с вашего экрана — строже всего",
  starosta: "Студенты не отмечаются, журнал ведёте вы",
};
const MODE_ICON = { tap: "✋", code: "🔢", geo: "📍", geo_code: "🛡", starosta: "📋" };
const CODE_MODES = new Set(["code", "geo_code"]);
const GEO_MODES = new Set(["geo", "geo_code"]);
// Как студент отметился сам — подсказка на клетке журнала.
function viaTitle(via) {
  const [kind, meters] = String(via || "").split(":");
  const where = meters ? ` · ${meters} м от корпуса` : "";
  return { self: "Отметился сам", code: "Отметился по коду", geo: `По геолокации${where}`,
    geo_code: `Геолокация и код${where}` }[kind] || "";
}

function openStarosta() {
  showTab("starosta");
  cab.role = "starosta"; cab.teacherGroup = ""; cab.teacherGroups = null; cab.teacherError = "";
  cab.subjectId = 0; cab.journal = null; cab.column = -1; cab.preview = null;
  clearInterval(cab.codeTimer); cab.code = null;
  renderCabinet();
  loadStarosta();
  loadCabinet();
}

/** Журналы преподавателя: открытые старостой предметы по группам. Тот же экран, что у старосты, без его вкладок. */
function openTeacherJournals() {
  showTab("starosta");
  cab.role = "teacher"; cab.teacherGroup = ""; cab.teacherGroups = null; cab.teacherError = "";
  cab.subjectId = 0; cab.journal = null; cab.column = -1; cab.preview = null;
  renderCabinet();
  loadTeacherJournals();
}

async function loadTeacherJournals() {
  cab.teacherError = "";
  renderCabinet();
  try {
    cab.teacherGroups = (await api("att/teacher")).groups;
  } catch (e) {
    cab.teacherError = e.message || "Журналы не открылись";
  }
  renderCabinet();
}

async function loadCabinet() {
  cab.error = "";
  try {
    cab.overview = await api("att/overview");
  } catch (e) {
    cab.error = e.message || "Кабинет не открылся";
  }
  renderCabinet();
}

async function loadStarosta() {
  attendance.cabinetError = "";
  renderStarosta();
  try {
    attendance.cabinet = await api("roles/group");
  } catch (e) {
    attendance.cabinetError = e.message || "Не удалось загрузить заявки";
  }
  renderStarosta();
  renderCabinetTabs();
}

function subjectLabel(s) {
  return [TYPE_SHORT[(s.type || "").toLowerCase()] || s.type, s.subgroup].filter(Boolean).join(" · ");
}

function renderCabinetTabs() {
  const teacher = cab.role === "teacher";
  const o = cab.overview;
  const role = o?.role === "deputy" ? "заместитель старосты" : "староста";
  document.getElementById("starosta-title").textContent = teacher ? "Журналы преподавателя" : "Кабинет старосты";
  document.getElementById("cab-tabs").hidden = teacher;
  document.getElementById("starosta-subtitle").textContent = teacher ? "Предметы, которые открыл вам староста"
    : o?.group ? `Группа ${o.group} · ${role}` : "";
  document.querySelectorAll("#cab-tabs [data-cab]").forEach(b => b.classList.toggle("on", b.dataset.cab === cab.tab));
  for (const tab of ["journal", "roster", "requests", "settings", "teachers"]) {
    const pane = document.getElementById(`cab-${tab}`);
    if (pane) pane.hidden = teacher ? tab !== "journal" : tab !== cab.tab;
  }
  const count = attendance.cabinet?.requests?.length || 0;
  document.getElementById("cab-requests-count").textContent = count ? String(count) : "";
}

function renderCabinet() {
  renderCabinetTabs();
  if (cab.role === "teacher") { renderJournalPane(); return; }
  if (cab.tab === "journal") renderJournalPane();
  else if (cab.tab === "roster") renderRosterPane();
  else if (cab.tab === "requests") renderStarosta();
  else if (cab.tab === "settings") renderSettingsPane();
  else if (cab.tab === "teachers") renderTeacherGroup();
}

function cabinetState(box) {
  if (cab.error) { setHTML(box, stateCard("⚠️", "Кабинет не открылся", cab.error, "Повторить", loadCabinet)); return true; }
  if (!cab.overview) { setHTML(box, skeleton(3)); return true; }
  return false;
}

// ── Журнал ─────────────────────────────────────────────────────────────────

function renderJournalPane() {
  const box = document.getElementById("cab-journal");
  if (cab.role === "teacher") { renderTeacherJournals(box); return; }
  if (cabinetState(box)) return;
  if (cab.code) { renderCodeView(box); return; }
  if (cab.subjectId) { renderJournalTable(box); return; }
  const o = cab.overview;
  if (!o.roster.length) {
    setHTML(box, stateCard("📋", "Сначала загрузите список группы", "Журналы по предметам появятся, как только в кабинете будет список одногруппников.",
      "Открыть «Список»", () => { cab.tab = "roster"; renderCabinet(); }));
    return;
  }
  const tracked = o.subjects.filter(s => s.tracked);
  if (!tracked.length) {
    setHTML(box, stateCard("🗓", "Предметов нет", "В расписании группы на семестр нет пар или все предметы скрыты в «Настройках»."));
    return;
  }
  const today = (o.today || []).length ? `<h2 class="section">Сегодня</h2>` + o.today.map(t => `
    <div class="card compact cab-row today-row">
      <div class="grow"><div class="strong">${esc(t.start)} · <span data-tr="s">${esc(t.discipline)}</span></div>
        <div class="muted">${esc(subjectLabel(t))} · отметились ${t.present} из ${t.total}${t.open ? ""
          : nskStamp() < t.opens ? ` · с ${esc(t.opens.slice(11))}` : " · отметка закрыта"}</div></div>
      ${CODE_MODES.has(t.mode) ? `<button type="button" class="small" data-code="${t.subjectId}|${esc(t.date)}|${esc(t.start)}">Показать код</button>`
        : `<span class="tag">${esc(MODE_SHORT[t.mode] || "")}</span>`}
    </div>`).join("") : "";
  setHTML(box, today + `<h2 class="section">Предметы</h2>` + tracked.map(s => `
    <div class="card compact cab-row subject-row" data-subject="${s.id}" role="button">
      <div class="grow"><div class="strong" data-tr="s">${esc(s.discipline)}</div><div class="muted">${esc(subjectLabel(s))}</div></div>
      <span class="count">${s.held} из ${s.total}</span><span class="tertiary">›</span>
    </div>`).join("")
    + `<button type="button" class="secondary cab-block" data-cab-export="0">⬇️ Скачать все журналы (.xlsx)</button>`);
}

/** Список предметов преподавателя по группам; открытый предмет показывает ту же таблицу, что и старосте. */
function renderTeacherJournals(box) {
  if (cab.subjectId) { renderJournalTable(box); return; }
  if (cab.teacherError) { setHTML(box, stateCard("⚠️", "Журналы не открылись", cab.teacherError, "Повторить", loadTeacherJournals)); return; }
  if (!cab.teacherGroups) { setHTML(box, skeleton(3)); return; }
  if (!cab.teacherGroups.length) {
    setHTML(box, stateCard("🎓", "Пока нет открытых предметов", "Староста группы добавит вас преподавателем в свой предмет. Чтобы он вас нашёл, подтвердите ФИО и почту @sibsutis.ru в профиле."));
    return;
  }
  setHTML(box, cab.teacherGroups.map(g => `<h2 class="section">Группа ${esc(g.group)}</h2>` + (g.unavailable
    ? `<div class="card compact muted">Расписание группы сейчас не загружается. Попробуйте позже.</div>`
    : g.subjects.map(s => `
      <div class="card compact cab-row subject-row" data-tsubject="${esc(g.group)}|${s.id}" role="button">
        <div class="grow"><div class="strong" data-tr="s">${esc(s.discipline)}</div><div class="muted">${esc(subjectLabel(s))}</div></div>
        <span class="count">${s.held} из ${s.total}</span><span class="tertiary">›</span>
      </div>`).join(""))).join(""));
}

async function openSubject(id) {
  cab.subjectId = id; cab.journal = null; cab.column = -1;
  renderCabinet();
  try {
    cab.journal = await api("att/journal", { subjectId: id, group: attGroup() });
  } catch (e) {
    toast(e.message || "Журнал не открылся");
    cab.subjectId = 0;
  }
  renderCabinet();
}

function openTeacherSubject(group, id) {
  cab.teacherGroup = group;
  return openSubject(id);
}

function shortDate(iso) {
  const [, m, d] = String(iso).split("-");
  return `${d}.${m}`;
}

/** Перерисовка таблицы без сброса прокрутки: староста листает журнал вбок. */
function keepScroll(box, html) {
  const left = box.querySelector?.(".jr-wrap")?.scrollLeft || 0;
  setHTML(box, html);
  const wrap = box.querySelector?.(".jr-wrap");
  if (wrap) wrap.scrollLeft = left;
}

function renderJournalTable(box) {
  const j = cab.journal;
  const back = `<button type="button" class="cab-link" data-jr-back>‹ Все предметы</button>`;
  if (!j) { setHTML(box, back + skeleton(3)); return; }
  const s = j.subject;
  const symbols = SCHEME_SYMBOLS[j.scheme] || SCHEME_SYMBOLS.plus_minus;
  const groupMode = cab.overview?.mode || "tap";
  const modeButtons = [["", "Как у группы"], ...["tap", "code", "geo", "geo_code", "starosta"].map(key => [key, MODE_SHORT[key]])]
    .map(([value, title]) => `<button type="button" data-subject-mode="${value}" class="${(s.mode || "") === value ? "on" : ""}">${esc(title)}</button>`).join("");
  // Преподаватель отмечает студентов, но способ отметки и приглашения — дело старосты.
  const teacher = cab.role === "teacher";
  const settings = teacher ? "" : `<div class="muted att-hint" style="margin-top:9px">Как отмечаются студенты${s.mode ? "" : ` (у группы — ${esc((MODE_SHORT[groupMode] || "").toLowerCase())})`}:</div>
    <div class="mode-seg">${modeButtons}</div>
    <button type="button" class="secondary cab-block" data-add-teacher="${esc(s.discipline)}">＋ Добавить преподавателя</button>`;
  const head = `${back}<h2 class="section" style="margin-top:5px" data-tr="s">${esc(s.discipline)}</h2><div class="muted">${esc(subjectLabel(s))}</div>${settings}`;
  if (!j.students.length) {
    setHTML(box, head + stateCard("🧑‍🎓", "В журнале никого", teacher ? "Староста ещё не загрузил список группы." : s.subgroup
      ? `Назначьте студентам «${s.subgroup}» во вкладке «Список».` : "Загрузите список группы во вкладке «Список»."));
    return;
  }
  if (!j.columns.length) {
    setHTML(box, head + stateCard("🗓", "Пар ещё не было", "Столбцы появятся в день занятия."));
    return;
  }
  const selfMarked = j.students.some(student => (student.via || []).some(Boolean));
  const legend = [["present", "был"], ["absent", "не был"], ["excused", "уважительная"]]
    .map(([key, word]) => `<span>${esc(symbols[key] || "пусто")} — ${word}</span>`).join("")
    + (selfMarked ? `<span><i class="via-dot"></i> — отметился сам</span>` : "");
  const column = j.columns[cab.column];
  const bar = column ? `<div class="jr-bar"><div class="grow">Пара ${esc(shortDate(column.date))} в ${esc(column.start)}</div>
      <button type="button" data-jr-all>Отметить всех «был»</button><button type="button" class="secondary" data-jr-close>✕</button></div>` : "";
  const header = `<tr><th class="jr-name">Студент</th>${j.columns.map((c, i) =>
    `<th data-col="${i}" class="${i === cab.column ? "on" : ""}">${esc(shortDate(c.date))}<br>${esc(c.start)}</th>`).join("")}<th>%</th></tr>`;
  const rows = j.students.map((student, r) => `<tr><td class="jr-name" data-tr="p">${esc(student.fullName)}</td>${student.marks.map((mark, c) => {
    const via = student.via?.[c] || "";
    return `<td class="cell m-${mark || "none"}${via ? " via" : ""}" data-row="${r}" data-col="${c}"${via ? ` title="${esc(viaTitle(via))}"` : ""}>${esc(symbols[mark] || "")}</td>`;
  }).join("")}
    <td class="pct">${student.percent ?? "—"}</td></tr>`).join("");
  keepScroll(box, head + `<div class="jr-legend">${legend}</div>${bar}
    <div class="jr-wrap"><table class="jr"><thead>${header}</thead><tbody>${rows}</tbody></table></div>
    <div class="muted att-hint" style="margin-top:9px">Нажмите на клетку, чтобы поставить отметку; на дату — чтобы отметить всех.${
      j.upcoming ? ` Ещё ${j.upcoming} ${plural(j.upcoming, "пара появится", "пары появятся", "пар появятся")} в день занятия.` : ""}</div>
    <button type="button" class="secondary cab-block" data-cab-export="${s.id}">⬇️ Скачать журнал (.xlsx)</button>`);
}

// Код в аудитории: 4 цифры с сервера, меняются каждые 30 секунд. Экран обновляет код на
// границе периода и раз в 5 секунд — счётчик «отметились», пока староста держит его открытым.
function renderCodeView(box) {
  const c = cab.code, d = c.data;
  const back = `<button type="button" class="cab-link" data-code-close>‹ Журнал</button>`;
  if (!d) { setHTML(box, back + skeleton(2)); return; }
  setHTML(box, back + `<div class="card code-view">
      <div class="overline">${esc(c.title)}</div>
      <div class="code-digits" id="code-digits">${esc(d.code)}</div>
      <div class="code-timer"><i id="code-timer" style="width:${Math.round(d.secondsLeft / d.period * 100)}%"></i></div>
      <div class="muted" id="code-left">Сменится через ${d.secondsLeft} с</div>
      <div class="strong" style="margin-top:12.5px" id="code-count">Отметились ${d.present} из ${d.total}</div>
      <div class="muted att-hint">${d.open ? `Отметка открыта до ${esc(String(d.closes).slice(11))}` : "Сейчас отметка закрыта"}</div>
    </div>
    <div class="muted att-hint" style="margin-top:9px">Покажите экран в аудитории: одногруппники вводят код в Timora, в карточке пары на главной.</div>`);
}

async function openCode(subjectId, date, start) {
  const today = (cab.overview?.today || []).find(t => t.subjectId === subjectId && t.date === date && t.start === start);
  cab.code = { subjectId, date, start, data: null, fetchedAt: 0, loading: false,
    title: today ? `${today.start} · ${today.discipline}${today.subgroup ? " · " + today.subgroup : ""}` : "Код для пары" };
  renderCabinet();
  try { cab.code.lock = await navigator.wakeLock?.request?.("screen"); } catch (e) { /* экран может погаснуть — не критично */ }
  await refreshCode();
  clearInterval(cab.codeTimer);
  cab.codeTimer = setInterval(codeTick, 1000);
}

async function refreshCode() {
  const c = cab.code;
  if (!c || c.loading) return;
  c.loading = true;
  try {
    c.data = await api("att/code", { subjectId: c.subjectId, date: c.date, start: c.start });
    c.fetchedAt = Date.now();
  } catch (e) {
    toast(e.message || "Код не загрузился");
  } finally {
    c.loading = false;
  }
  if (cab.code === c) renderCabinet();
}

function codeTick() {
  const c = cab.code;
  const visible = document.getElementById("screen-starosta")?.classList.contains("active") && cab.tab === "journal";
  if (!c || !visible) { closeCode(); return; }
  if (!c.data) return;
  const left = Math.max(0, c.data.secondsLeft - Math.floor((Date.now() - c.fetchedAt) / 1000));
  const bar = document.getElementById("code-timer");
  if (bar) bar.style.width = `${Math.round(left / c.data.period * 100)}%`;
  const text = document.getElementById("code-left");
  if (text) text.textContent = `Сменится через ${left} с`;
  if (left <= 0 || Date.now() - c.fetchedAt > 5000) refreshCode();
}

function closeCode() {
  clearInterval(cab.codeTimer);
  try { cab.code?.lock?.release?.(); } catch (e) { /* уже отпущен */ }
  if (cab.code) { cab.code = null; loadCabinet(); }        // счётчики «отметились» в сводке — свежие
}

async function cycleCell(cell) {
  const j = cab.journal;
  const r = Number(cell.dataset.row), c = Number(cell.dataset.col);
  const student = j?.students[r], column = j?.columns[c];
  if (!student || !column) return;
  const cycle = SCHEME_CYCLE[j.scheme] || SCHEME_CYCLE.plus_minus;
  const previous = student.marks[c];
  const next = cycle[(cycle.indexOf(previous) + 1) % cycle.length];
  const symbols = SCHEME_SYMBOLS[j.scheme] || SCHEME_SYMBOLS.plus_minus;
  const paint = mark => { cell.className = `cell m-${mark || "none"}`; cell.textContent = symbols[mark] || ""; };
  student.marks[c] = next;
  paint(next);                                   // сразу, не дожидаясь сервера
  haptic();
  try {
    const answer = await api("att/mark", { subjectId: j.subject.id, group: attGroup(), date: column.date, start: column.start,
      studentId: student.id, status: next });
    student.percent = answer.percent;
    const pct = cell.parentElement?.lastElementChild;
    if (pct) pct.textContent = answer.percent ?? "—";
  } catch (e) {
    if (student.marks[c] === next) { student.marks[c] = previous; paint(previous); }
    toast(e.message || "Отметка не сохранилась");
  }
}

async function markColumn() {
  const j = cab.journal, column = j?.columns[cab.column];
  if (!column || cab.busy) return;
  cab.busy = true;
  try {
    cab.journal = await api("att/column", { subjectId: j.subject.id, group: attGroup(), date: column.date, start: column.start, status: "present" });
    cab.column = -1;
    haptic("medium");
    toast("Отмечены все, у кого было пусто");
  } catch (e) {
    toast(e.message || "Не получилось отметить");
  } finally {
    cab.busy = false;
    renderCabinet();
  }
}

async function exportJournal(subjectId) {
  if (cab.busy) return;
  cab.busy = true;
  toast("Готовим файл…");
  try {
    const data = await api("att/export", { subjectId: Number(subjectId) || 0, group: attGroup() });
    if (data.sent) {
      toast("Файл отправлен в чат с ботом Timora");
    } else {
      const url = new URL(data.url, location.origin).href;
      if (!IS_VK && tg?.downloadFile) {
        try { tg.downloadFile({ url, file_name: data.fileName }); } catch (e) { openExternal(url); }
      } else {
        openExternal(url);
      }
    }
  } catch (e) {
    toast(e.message || "Не получилось выгрузить журнал");
  } finally {
    cab.busy = false;
  }
}

// ── Список группы ──────────────────────────────────────────────────────────

function renderRosterPane() {
  const box = document.getElementById("cab-roster");
  if (cabinetState(box)) return;
  const o = cab.overview;
  if (cab.preview) { setHTML(box, rosterPreview(o)); return; }
  const mode = cab.importMode;
  const importer = `<div class="card compact cab-block">
      <div class="strong">${o.roster.length ? "Обновить список группы" : "Загрузите список группы"}</div>
      <div class="muted att-hint" style="margin-top:3.5px">ФИО и, если есть, подгруппа. Отметки уже внесённых студентов сохранятся.</div>
      <div class="cab-buttons">
        <button type="button" class="${mode === "google" ? "" : "secondary"}" data-import="google">Google Таблица</button>
        <button type="button" class="secondary" data-import="file">Файл Excel</button>
        <button type="button" class="${mode === "text" ? "" : "secondary"}" data-import="text">Текстом</button>
      </div>
      ${mode === "google" ? `<div class="att-form"><input id="cab-url" inputmode="url" placeholder="https://docs.google.com/spreadsheets/d/…" value="${esc(document.getElementById("cab-url")?.value || "")}">
        <div class="muted att-hint">Доступ к таблице: «Все, у кого есть ссылка» — просмотр.</div>
        <button type="button" data-preview="google">Загрузить</button></div>` : ""}
      ${mode === "text" ? `<div class="att-form"><textarea id="cab-text" class="cab-textarea" placeholder="Иванов Иван Иванович 1&#10;Петрова Анна Сергеевна 2">${esc(document.getElementById("cab-text")?.value || "")}</textarea>
        <div class="muted att-hint">По человеку в строке. Подгруппу можно указать цифрой в конце строки.</div>
        <button type="button" data-preview="text">Разобрать список</button></div>` : ""}
    </div>`;
  const options = ["", ...(o.subgroups.length ? o.subgroups : ["Подгруппа 1", "Подгруппа 2"])];
  const list = o.roster.length ? `<h2 class="section">В списке — ${o.roster.length}</h2>` + o.roster.map(p => `
    <div class="card compact cab-row">
      <div class="grow"><div class="profile-name-row"><span class="strong" data-tr="p">${esc(p.fullName)}</span>${
        p.linked && (p.badge === "blue" || p.badge === "gold") ? `<span class="verify-badge ${p.badge}">${badgeSvg(p.badge)}</span>` : ""}</div>
        <div class="tertiary">${p.linked ? "есть в Timora" : "ещё не в Timora"}</div></div>
      <button type="button" class="cab-chip ${p.subgroup ? "" : "empty"}" data-sub="${p.id}" data-options="${esc(options.join("|"))}">${esc(p.subgroup ? p.subgroup.replace("Подгруппа ", "П") : "Подгр.")}</button>
      <button type="button" class="cab-x ${cab.armed === p.id ? "armed" : ""}" data-rm="${p.id}" aria-label="Убрать из списка">${cab.armed === p.id ? "Убрать?" : "×"}</button>
    </div>`).join("") : "";
  setHTML(box, importer + list);
}

function rosterPreview(o) {
  const p = cab.preview;
  const groups = Object.entries(p.subgroups || {}).map(([name, count]) => `${name} — ${count}`).join(", ");
  const skipped = p.skipped?.length ? `<div class="person-warn" style="margin-top:7.5px">Не похоже на ФИО, пропущено: ${esc(p.skipped.slice(0, 5).join("; "))}${p.skipped.length > 5 ? "…" : ""}</div>` : "";
  const warn = o.roster.length ? `<div class="muted att-hint" style="margin-top:7.5px">Кого нет в новом списке, пропадут из журналов — их отметки сохранятся.</div>` : "";
  return `<div class="card compact cab-block">
    <div class="strong">Нашли ${p.rows.length} ${plural(p.rows.length, "человека", "человека", "человек")}</div>
    <div class="muted">${esc(groups)}</div>${skipped}${warn}
    <div class="cab-preview">${p.rows.map(r => `<div><span data-tr="p">${esc(r.fullName)}</span><span class="tertiary">${esc(r.subgroup)}</span></div>`).join("")}</div>
    <div class="cab-buttons"><button type="button" data-save-roster ${p.rows.length ? "" : "disabled"}>Сохранить список</button>
      <button type="button" class="secondary" data-cancel-preview>Отмена</button></div>
  </div>`;
}

async function previewRoster(source, extra) {
  if (cab.busy) return;
  cab.busy = true;
  toast("Разбираем список…");
  try {
    cab.preview = await api("att/roster/preview", { source, ...extra });
    if (!cab.preview.rows.length) toast("В списке не нашлось ни одного ФИО");
  } catch (e) {
    toast(e.message || "Не получилось разобрать список");
  } finally {
    cab.busy = false;
    renderCabinet();
  }
}

async function saveRoster() {
  if (cab.busy || !cab.preview) return;
  cab.busy = true;
  try {
    const data = await api("att/roster/save", { rows: cab.preview.rows });
    cab.overview = data;
    cab.preview = null; cab.importMode = "";
    const c = data.counts || {};
    toast(`Список сохранён: новых ${c.added || 0}, обновлено ${c.updated || 0}${c.removed ? `, убрано ${c.removed}` : ""}`);
    haptic("medium");
  } catch (e) {
    toast(e.message || "Список не сохранился");
  } finally {
    cab.busy = false;
    renderCabinet();
  }
}

async function updateStudent(body) {
  if (cab.busy) return;
  cab.busy = true;
  try {
    cab.overview = await api("att/roster/student", body);
  } catch (e) {
    toast(e.message || "Не получилось сохранить");
  } finally {
    cab.busy = false; cab.armed = 0;
    renderCabinet();
  }
}

document.getElementById("cab-file")?.addEventListener("change", event => {
  const file = event.target.files?.[0];
  event.target.value = "";
  if (!file) return;
  if (file.size > 2 * 1024 * 1024) { toast("Файл больше 2 МБ"); return; }
  const reader = new FileReader();
  reader.onload = () => previewRoster("file", { fileName: file.name, fileBase64: String(reader.result).split(",")[1] || "" });
  reader.onerror = () => toast("Не получилось прочитать файл");
  reader.readAsDataURL(file);
});

// ── Настройки ──────────────────────────────────────────────────────────────

function renderSettingsPane() {
  const box = document.getElementById("cab-settings");
  if (cabinetState(box)) return;
  const o = cab.overview;
  const samples = { plus_minus: "+ − у", n: "н у", check: "✓ у" };
  const schemes = Object.entries(o.schemes).map(([key, title]) => `
    <div class="card compact scheme-option ${o.scheme === key ? "on" : ""}" data-scheme="${key}" role="radio" aria-checked="${o.scheme === key}">
      <span class="sample">${esc(samples[key] || "")}</span><div class="grow"><div class="strong">${esc(title)}</div></div>
      ${o.scheme === key ? `<span class="badge ink">Выбрано</span>` : ""}
    </div>`).join("");
  const subjects = o.subjects.map(s => `
    <div class="card compact row between switchrow ${s.tracked ? "on" : ""}" data-track="${s.id}" role="switch" aria-checked="${s.tracked}">
      <div class="grow"><div class="strong" data-tr="s">${esc(s.discipline)}</div><div class="muted">${esc(subjectLabel(s))}</div></div>
      <span class="switch ${s.tracked ? "on" : ""}"><i></i></span>
    </div>`).join("");
  const custom = (o.points || []).length > 0;
  const hintFor = key => custom && GEO_MODES.has(key)
    ? (key === "geo" ? "Кнопка сработает только у мест, которые вы выбрали на карте" : "У выбранных вами мест и с кодом с вашего экрана")
    : MODE_HINT[key] || "";
  const modes = Object.entries(o.modes || {}).map(([key, title]) => `
    <div class="card compact scheme-option mode-option ${o.mode === key ? "on" : ""}" data-mode="${key}" role="radio" aria-checked="${o.mode === key}">
      <span class="sample">${esc(MODE_ICON[key] || "")}</span><div class="grow"><div class="strong">${esc(title)}</div>
        <div class="muted">${esc(hintFor(key))}</div></div>
      ${o.mode === key ? `<span class="badge ink">Выбрано</span>` : ""}
    </div>`).join("");
  const radius = (o.radii || []).length ? `<h2 class="section">Радиус геолокации</h2>
    <div class="muted att-hint">Для способов «По геолокации» и «Геолокация и код». Считаем от ${custom
      ? "ближайшего из выбранных вами мест" : "корпуса, где идёт пара (по номеру аудитории)"}.
      У студентов сохраняется только расстояние, координаты — нет.</div>
    <div class="mode-seg radius-seg">${o.radii.map(value =>
      `<button type="button" data-radius="${value}" class="${o.radius === value ? "on" : ""}">${value} м</button>`).join("")}</div>` : "";
  setHTML(box, `<h2 class="section">Как отмечаются студенты</h2>
    <div class="muted att-hint">Для всех предметов; у отдельного предмета можно выбрать своё — в его журнале. Отметка открыта от 10 минут до начала пары до 20 минут после.</div>${modes}${radius}${pointsSection(o)}
    <h2 class="section">Вид таблицы</h2>
    <div class="muted att-hint">Отметки не теряются: при смене вида меняются только значки.</div>${schemes}
    <h2 class="section">Предметы в журнале</h2>${subjects || `<div class="muted">В расписании группы пока нет пар.</div>`}`);
}

// ── Свои места отметки по геолокации ───────────────────────────────────────

const pointsEditor = { map: null, list: [], busy: false };

function pointsSection(o) {
  const points = o.points || [];
  const list = points.length
    ? points.map((p, i) => `<div class="point-row"><span class="point-num">${i + 1}</span><div class="grow">
        <div class="strong">${esc(p.title)}</div><div class="tertiary">${Number(p.lat).toFixed(5)}, ${Number(p.lon).toFixed(5)}</div></div></div>`).join("")
    : `<div class="muted">Сейчас — у корпуса, где идёт пара (по номеру аудитории).</div>`;
  return `<h2 class="section">Где можно отметиться</h2>
    <div class="muted att-hint">До ${o.maxPoints || 3} мест на карте для всех пар группы — например, ваш корпус и соседний.
      Удобно, если пары проходят не в главных корпусах. Проще всего — нажать «Где я сейчас», стоя в аудитории.</div>
    <div class="card compact points-card">${list}
      <button type="button" data-points-edit style="margin-top:10.5px">${points.length ? "Изменить на карте" : "Выбрать места на карте"}</button></div>`;
}

function renderPointsList() {
  const box = document.getElementById("points-list");
  if (!box) return;
  setHTML(box, pointsEditor.list.length ? pointsEditor.list.map((p, i) => `
    <div class="point-row">
      <span class="point-num">${i + 1}</span>
      <input data-point-title="${i}" maxlength="40" placeholder="Название, например «Корпус 1»" value="${esc(p.title || "")}">
      <button type="button" class="secondary small" data-point-rm="${i}" aria-label="Убрать точку ${i + 1}">✕</button>
    </div>`).join("")
    : `<div class="muted points-empty">Точек нет — студенты отмечаются у корпусов вуза, как раньше.</div>`);
  const save = document.getElementById("points-save");
  if (save) save.disabled = pointsEditor.busy;
}

function syncPoints() {
  pointsEditor.map?.setPins(pointsEditor.list, cab.overview?.radius || 75);
  renderPointsList();
}

function addPoint(lat, lon) {
  if (pointsEditor.list.length >= (cab.overview?.maxPoints || 3)) {
    toast("Не больше трёх мест — уберите одно, нажав на него");
    return false;
  }
  pointsEditor.list.push({ lat, lon, title: "" });
  syncPoints();
  return true;
}

async function openPointsEditor() {
  const o = cab.overview;
  if (!o) return;
  pointsEditor.list = (o.points || []).map(p => ({ ...p }));
  document.getElementById("points-sheet")?.classList.remove("hidden");
  renderPointsList();
  const [loaded] = await Promise.all([ensureMapModule(), loadMapData()]);
  if (!loaded || !window.createTimoraMap) { toast("Карта не загрузилась — попробуйте ещё раз"); return; }
  if (!pointsEditor.map) {
    pointsEditor.map = window.createTimoraMap();
    pointsEditor.map.attach(document.getElementById("points-canvas"));
    pointsEditor.map.onTap = ({ lat, lon, index }) => {
      haptic();
      if (index >= 0) { pointsEditor.list.splice(index, 1); syncPoints(); return; }
      addPoint(lat, lon);
    };
  }
  pointsEditor.map.setData({ features: state.cityFeatures || [],
    places: (state.places || []).filter(p => p.type === "building" || p.type === "dormitory") });
  syncPoints();
  const focus = pointsEditor.list.length ? pointsEditor.list.map(p => [p.lat, p.lon])
    : campusCluster(state.places || []).map(p => [p.lat, p.lon]);
  if (focus.length > 1) pointsEditor.map.fit(focus, 90);
  else if (focus.length === 1) pointsEditor.map.focus(focus[0][0], focus[0][1], 17);
}

function closePointsEditor() {
  document.getElementById("points-sheet")?.classList.add("hidden");
}

async function savePoints(list = pointsEditor.list) {
  if (pointsEditor.busy) return;
  pointsEditor.busy = true;
  renderPointsList();
  try {
    cab.overview = await api("att/points", { points: list.map(p => ({ lat: p.lat, lon: p.lon, title: (p.title || "").trim() })) });
    closePointsEditor();
    haptic("medium");
    toast(list.length ? "Места сохранены — отмечаться можно рядом с ними" : "Снова отмечаются у корпусов вуза");
  } catch (e) {
    toast(e.message || "Места не сохранились");
  } finally {
    pointsEditor.busy = false;
    renderPointsList();
    renderCabinet();
  }
}

document.getElementById("points-here")?.addEventListener("click", async () => {
  haptic();
  try {
    const here = await getLocation();
    if (here.accuracy && here.accuracy > 100) toast(`Геолокация неточная (±${Math.round(here.accuracy)} м) — проверьте точку на карте`);
    if (addPoint(here.lat, here.lon)) pointsEditor.map?.focus(here.lat, here.lon, 17);
  } catch (e) {
    toast(e.message || "Не получилось определить местоположение");
  }
});
document.getElementById("points-list")?.addEventListener("input", event => {
  const index = event.target.dataset?.pointTitle;
  if (index === undefined || !pointsEditor.list[index]) return;
  pointsEditor.list[index].title = event.target.value;
});
document.getElementById("points-list")?.addEventListener("click", event => {
  const index = event.target.closest?.("[data-point-rm]")?.dataset.pointRm;
  if (index === undefined) return;
  haptic();
  pointsEditor.list.splice(Number(index), 1);
  syncPoints();
});
document.getElementById("points-save")?.addEventListener("click", () => { haptic(); savePoints(); });
document.getElementById("points-clear")?.addEventListener("click", () => { haptic(); savePoints([]); });
document.getElementById("points-cancel")?.addEventListener("click", closePointsEditor);
document.getElementById("points-sheet")?.addEventListener("click", event => {
  if (event.target.id === "points-sheet") closePointsEditor();
});

async function saveCabinetSettings(body) {
  if (cab.busy) return;
  cab.busy = true;
  try {
    cab.overview = await api("att/settings", body);
    if (cab.journal && body.scheme) cab.journal.scheme = body.scheme;
    haptic();
  } catch (e) {
    toast(e.message || "Настройка не сохранилась");
  } finally {
    cab.busy = false;
    renderCabinet();
  }
}

// ── Заявки и заместители ───────────────────────────────────────────────────

// ── Код группы и ссылки-приглашения ───────────────────────────────────────

async function copyText(text) {
  try {
    if (IS_VK && vkBridge?.send) { await vkBridge.send("VKWebAppCopyText", { text }); return true; }
    await navigator.clipboard.writeText(text);
    return true;
  } catch (e) {
    return false;
  }
}

function inviteText(invite) {
  return tr(`Вступайте в группу ${invite.group} в Timora: отмечаться на парах и видеть заметки старосты. `
    + `Профиль → Посещаемость → код группы: ${invite.code}`);
}

function shareInvite(invite) {
  const text = inviteText(invite);
  if (IS_VK && vkBridge?.send && invite.vkLink) {
    vkBridge.send("VKWebAppShare", { link: invite.vkLink }).catch(() => copyInvite(invite));
    return;
  }
  if (tg?.openTelegramLink && invite.telegramLink) {
    tg.openTelegramLink(`https://t.me/share/url?url=${encodeURIComponent(invite.telegramLink)}&text=${encodeURIComponent(text)}`);
    return;
  }
  if (navigator.share) { navigator.share({ text, url: invite.telegramLink || invite.vkLink || undefined }).catch(() => {}); return; }
  copyInvite(invite);
}

async function copyInvite(invite) {
  const link = IS_VK ? invite.vkLink : invite.telegramLink;
  toast(await copyText(link ? `${inviteText(invite)}\n${link}` : inviteText(invite))
    ? "Приглашение скопировано — отправьте его в чат группы" : "Не получилось скопировать — перепишите код вручную");
}

function inviteCard(invite) {
  if (!invite?.code) return "";
  const pretty = `${invite.code.slice(0, 3)} ${invite.code.slice(3)}`;
  return `<div class="card compact invite-card">
    <div class="overline">Код группы</div>
    <div class="invite-code" aria-label="Код группы ${esc(invite.code)}">${esc(pretty)}</div>
    <div class="muted att-hint">Одногруппник вводит код в «Профиль → Посещаемость» и подтверждается сразу — без заявки.
      Если загружен список группы, по коду проходят только те, кто в нём есть; остальные попадут в заявки.</div>
    <div class="invite-actions">
      <button type="button" data-invite="share">Поделиться</button>
      <button type="button" class="secondary" data-invite="copy">Скопировать</button>
    </div>
    <button type="button" class="secondary small invite-reset${attendance.armedReset ? " confirm" : ""}" data-invite="reset">${
      attendance.armedReset ? "Точно сменить? Старый код перестанет работать" : "Сменить код"}</button>
  </div>`;
}

async function resetInvite() {
  if (attendance.busy) return;
  if (!attendance.armedReset) { attendance.armedReset = true; renderStarosta(); return; }
  attendance.busy = true;
  try {
    attendance.cabinet = await api("roles/invite", { reset: true });
    toast("Новый код готов — старый больше не работает");
  } catch (e) {
    toast(e.message || "Не получилось сменить код");
  } finally {
    attendance.busy = false; attendance.armedReset = false;
    renderStarosta();
  }
}

async function approveRoster() {
  if (attendance.busy) return;
  attendance.busy = true;
  try {
    const data = await api("roles/approve_roster");
    attendance.cabinet = data;
    haptic("medium");
    toast(data.approved ? `Подтверждено: ${data.approved}` : "Некого подтверждать");
    loadCabinet();
  } catch (e) {
    toast(e.message || "Не получилось");
  } finally {
    attendance.busy = false;
    renderStarosta(); renderCabinetTabs();
  }
}

async function revokeMember(userId) {
  if (attendance.busy) return;
  if (attendance.armedRevoke !== userId) { attendance.armedRevoke = userId; renderStarosta(); return; }
  attendance.busy = true;
  try {
    attendance.cabinet = await api("roles/revoke", { userId });
    toast("Убран из группы");
    loadCabinet();
  } catch (e) {
    toast(e.message || "Не получилось");
  } finally {
    attendance.busy = false; attendance.armedRevoke = "";
    renderStarosta();
  }
}

function personRow(person, buttons) {
  const badge = person.badge === "blue" || person.badge === "gold"
    ? `<span class="verify-badge ${person.badge}">${badgeSvg(person.badge)}</span>` : "";
  const role = person.role !== "student" ? ` · ${ROLE_TITLES[person.role] || person.role}` : "";
  const roster = person.request === "student" && typeof person.inRoster === "boolean"
    ? `<div class="${person.inRoster ? "tertiary" : "person-warn"}">${person.inRoster ? "✓ есть в списке группы" : "нет в списке группы"}</div>` : "";
  return `<div class="card compact person-row">
    <div class="grow">
      <div class="profile-name-row"><span class="strong" data-tr="p">${esc(person.fullName)}</span>${badge}</div>
      <div class="tertiary">ID ${esc(person.number)}${esc(role)}${person.self ? " · это вы" : ""}</div>
      ${roster}
      ${person.duplicate ? `<div class="person-warn">⚠️ Такое ФИО уже подтверждено у другого аккаунта</div>` : ""}
      ${person.method === "code" ? `<div class="tertiary">вступил по коду группы</div>` : ""}
    </div>
    ${buttons ? `<div class="actions">${buttons}</div>` : ""}
  </div>`;
}

function renderStarosta() {
  const data = attendance.cabinet;
  const requestsBox = document.getElementById("starosta-requests");
  const membersBox = document.getElementById("starosta-members");
  if (attendance.cabinetError) {
    setHTML(requestsBox, stateCard("⚠️", "Заявки не загрузились", attendance.cabinetError, "Повторить", loadStarosta));
    setHTML(membersBox, "");
    return;
  }
  if (!data) { setHTML(requestsBox, skeleton(2)); setHTML(membersBox, ""); return; }
  const isStarosta = cab.overview ? cab.overview.isStarosta : data.role === "starosta";
  const hint = document.getElementById("cab-deputy-hint");
  if (hint) hint.hidden = !isStarosta;
  setHTML(document.getElementById("starosta-invite"), inviteCard(data.invite));
  const listed = data.requests.filter(p => p.inRoster === true && !p.duplicate && !p.self).length;
  const bulk = listed > 1 ? `<button type="button" class="approve-all" data-approve-all>✅ Подтвердить всех из списка группы (${listed})</button>` : "";
  setHTML(requestsBox, data.requests.length
    ? bulk + data.requests.map(p => personRow(p,
        `<button type="button" data-decide="${esc(p.userId)}" data-approve="1">Подтвердить</button>`
        + `<button type="button" class="secondary" data-decide="${esc(p.userId)}" data-approve="0">Нет</button>`)).join("")
    : stateCard("🌿", "Новых заявок нет", "Проще всего — поделиться кодом группы выше: одногруппники вступят сами, без заявок."));
  setHTML(membersBox, data.members.length
    ? data.members.map(p => {
        const buttons = [];
        if (isStarosta && !p.self && p.role !== "starosta") {
          buttons.push(`<button type="button" class="secondary" data-deputy="${esc(p.userId)}" data-on="${p.role === "deputy" ? "0" : "1"}">${p.role === "deputy" ? "Снять" : "Заместитель"}</button>`);
        }
        if (!p.self && p.role === "student") {
          const armed = attendance.armedRevoke === p.userId;
          buttons.push(`<button type="button" class="secondary${armed ? " danger-armed" : ""}" data-revoke="${esc(p.userId)}">${armed ? "Точно убрать?" : "Убрать"}</button>`);
        }
        return personRow(p, buttons.join(""));
      }).join("")
    : stateCard("🧑‍🎓", "Пока никого", "Подтверждённые одногруппники появятся здесь."));
}

async function decideRequest(userId, approve) {
  if (attendance.busy) return;
  attendance.busy = true;
  try {
    attendance.cabinet = await api("roles/decide", { userId, approve });
    haptic("medium");
    toast(approve ? "Подтверждено" : "Заявка отклонена");
    loadCabinet();                 // подтверждённый мог найтись в списке группы
  } catch (e) {
    toast(e.message || "Не удалось сохранить решение");
  } finally {
    attendance.busy = false;
    renderStarosta();
    renderCabinetTabs();
  }
}

async function setDeputy(userId, on) {
  if (attendance.busy) return;
  attendance.busy = true;
  try {
    cab.overview = await api("att/deputy", { userId, on });
    toast(on ? "Назначен заместитель" : "Заместитель снят");
    haptic("medium");
    await loadStarosta();
  } catch (e) {
    toast(e.message || "Не получилось");
  } finally {
    attendance.busy = false;
    renderStarosta();
  }
}

// ── Преподаватели в кабинете старосты: приглашения и открытый журнал ─────────

const TEACHER_STATUS = { pending: "ждёт входа в ЭИОС", accepted: "принял", declined: "отклонил" };

async function loadTeacherGroup() {
  cab.teacherDataError = "";
  renderTeacherGroup();
  try {
    cab.teacherData = await api("teacher/group");
  } catch (e) {
    cab.teacherDataError = e.message || "Не удалось загрузить преподавателей";
  }
  renderTeacherGroup();
}

function renderTeacherGroup() {
  const box = document.getElementById("cab-teachers");
  if (!box) return;
  if (cab.teacherDataError) { setHTML(box, stateCard("⚠️", "Не открылось", cab.teacherDataError, "Повторить", loadTeacherGroup)); return; }
  const o = cab.overview;
  if (!cab.teacherData || !o) { setHTML(box, skeleton(3)); return; }
  const starosta = o.role === "starosta";
  const disciplines = [...new Set((o.subjects || []).map(s => s.discipline))];
  const draft = cab.teacherDraft || {};
  const chosen = disciplines.includes(cab.inviteDiscipline) ? cab.inviteDiscipline : disciplines[0] || "";
  const form = starosta ? `<h2 class="section">Добавить преподавателя</h2>
    <div class="card compact">
      <label class="field" for="tg-discipline">Предмет</label>
      <select id="tg-discipline">${disciplines.map(d => `<option data-tr="s" value="${esc(d)}"${d === chosen ? " selected" : ""}>${esc(d)}</option>`).join("")}</select>
      <label class="field" for="tg-fio" style="margin-top:9px">ФИО, как в списке сотрудников СибГУТИ</label>
      <input id="tg-fio" autocomplete="off" placeholder="Фамилия Имя Отчество" value="${esc(draft.fio || "")}">
      <label class="field" for="tg-email" style="margin-top:9px">Почта @sibsutis.ru</label>
      <input id="tg-email" type="email" autocomplete="off" placeholder="name@sibsutis.ru" value="${esc(draft.email || "")}">
      <div class="muted att-hint">Преподаватель войдёт в ЭИОС этой почтой. Приглашение появится у него в профиле и в боте.</div>
      <button type="button" data-tg="invite">Пригласить</button>
    </div>`
    : `<div class="muted att-hint">Приглашать преподавателей может староста группы.</div>`;
  const invites = cab.teacherData.invites || [];
  const access = cab.teacherData.access || [];
  setHTML(box, form
    + `<h2 class="section">Приглашения</h2>`
    + (invites.length ? invites.map(i => `
      <div class="card compact cab-row">
        <div class="grow"><div class="strong">${esc(i.fio)}</div><div class="muted" data-tr="s">${esc(i.discipline)} · ${esc(i.email)}</div></div>
        <span class="tag">${esc(TEACHER_STATUS[i.status] || i.status)}</span>
      </div>`).join("") : `<div class="muted att-hint">Приглашений пока нет.</div>`)
    + `<h2 class="section">Журнал открыт</h2>`
    + (access.length ? access.map(a => `
      <div class="card compact cab-row">
        <div class="grow"><div class="strong">${esc(a.fio || a.email)}</div><div class="muted" data-tr="s">${esc(a.discipline)} · ${esc(a.email)}</div></div>
        ${starosta ? `<button type="button" class="secondary" data-tg-revoke="${esc(a.user_id)}" data-discipline="${esc(a.discipline)}">Снять доступ</button>` : ""}
      </div>`).join("") : `<div class="muted att-hint">Пока никому не открыт журнал.</div>`));
}

async function inviteTeacher() {
  if (cab.busy) return;
  const read = id => (document.getElementById(id)?.value || "").trim();
  const discipline = read("tg-discipline"), fio = read("tg-fio"), email = read("tg-email");
  if (!discipline) { toast("Выберите предмет"); return; }
  if (!fio) { toast("Укажите ФИО преподавателя"); return; }
  if (!email) { toast("Укажите почту @sibsutis.ru"); return; }
  cab.busy = true;
  try {
    await api("teacher/invite", { group: cab.overview.group, discipline, fio, email });
    cab.teacherDraft = null;
    haptic("medium");
    toast("Приглашение отправлено");
  } catch (e) {
    cab.teacherDraft = { fio, email };
    toast(e.message || "Приглашение не отправилось");
  } finally {
    cab.busy = false;
  }
  await loadTeacherGroup();
}

async function revokeTeacher(userId, discipline) {
  if (cab.busy) return;
  cab.busy = true;
  try {
    await api("teacher/revoke", { userId, discipline });
    toast("Доступ снят. Преподаватель получил уведомление");
  } catch (e) {
    toast(e.message || "Не получилось снять доступ");
  } finally {
    cab.busy = false;
  }
  await loadTeacherGroup();
}

// Черновик полей приглашения — переживает перерисовку вкладки.
document.getElementById("cab-teachers")?.addEventListener("input", event => {
  const id = event.target.id;
  if (id !== "tg-fio" && id !== "tg-email") return;
  cab.teacherDraft = { ...(cab.teacherDraft || {}), [id === "tg-fio" ? "fio" : "email"]: event.target.value };
});
document.getElementById("cab-teachers")?.addEventListener("change", event => {
  if (event.target.id === "tg-discipline") cab.inviteDiscipline = event.target.value;
});

// ── Нажатия внутри кабинета ────────────────────────────────────────────────

document.getElementById("cab-tabs")?.addEventListener("click", event => {
  const tab = event.target.closest?.("[data-cab]")?.dataset.cab;
  if (!tab || tab === cab.tab) return;
  haptic();
  cab.tab = tab; cab.armed = 0;
  renderCabinet();
  if (tab === "teachers") loadTeacherGroup();
});

document.getElementById("screen-starosta")?.addEventListener("click", event => {
  const target = event.target;
  const on = selector => target.closest?.(selector);
  let el;
  if ((el = on("td.cell"))) { cycleCell(el); return; }
  if ((el = on("[data-code]"))) {
    haptic();
    const [subjectId, date, start] = el.dataset.code.split("|");
    openCode(Number(subjectId), date, start);
    return;
  }
  if (on("[data-code-close]")) { haptic(); closeCode(); renderCabinet(); return; }
  if ((el = on("[data-mode]"))) { saveCabinetSettings({ mode: el.dataset.mode }); return; }
  if ((el = on("[data-radius]"))) { saveCabinetSettings({ radius: Number(el.dataset.radius) }); return; }
  if (on("[data-points-edit]")) { haptic(); openPointsEditor(); return; }
  if ((el = on("[data-subject-mode]"))) {
    if (!cab.journal) return;
    haptic();
    cab.journal.subject.mode = el.dataset.subjectMode;
    saveCabinetSettings({ subjectId: cab.journal.subject.id, subjectMode: el.dataset.subjectMode });
    return;
  }
  if ((el = on(".jr th[data-col]"))) { haptic(); cab.column = Number(el.dataset.col) === cab.column ? -1 : Number(el.dataset.col); renderCabinet(); return; }
  if (on("[data-jr-all]")) { markColumn(); return; }
  if (on("[data-jr-close]")) { cab.column = -1; renderCabinet(); return; }
  if (on("[data-jr-back]")) { haptic(); cab.subjectId = 0; cab.journal = null; renderCabinet(); return; }
  if ((el = on("[data-subject]"))) { haptic(); openSubject(Number(el.dataset.subject)); return; }
  if ((el = on("[data-tsubject]"))) {
    haptic();
    const [group, id] = el.dataset.tsubject.split("|");
    openTeacherSubject(group, Number(id));
    return;
  }
  if ((el = on("[data-add-teacher]"))) {
    haptic();
    cab.inviteDiscipline = el.dataset.addTeacher; cab.teacherDraft = null;
    cab.tab = "teachers"; cab.armed = 0;
    renderCabinet();
    loadTeacherGroup();
    return;
  }
  if (on("[data-tg='invite']")) { haptic(); inviteTeacher(); return; }
  if ((el = on("[data-tg-revoke]"))) { haptic(); revokeTeacher(el.dataset.tgRevoke, el.dataset.discipline); return; }
  if ((el = on("[data-cab-export]"))) { haptic(); exportJournal(el.dataset.cabExport); return; }
  if ((el = on("[data-import]"))) {
    haptic();
    if (el.dataset.import === "file") { document.getElementById("cab-file")?.click(); return; }
    cab.importMode = cab.importMode === el.dataset.import ? "" : el.dataset.import;
    renderCabinet();
    return;
  }
  if ((el = on("[data-preview]"))) {
    haptic();
    if (el.dataset.preview === "google") previewRoster("google", { url: (document.getElementById("cab-url")?.value || "").trim() });
    else previewRoster("text", { text: document.getElementById("cab-text")?.value || "" });
    return;
  }
  if (on("[data-save-roster]")) { haptic(); saveRoster(); return; }
  if (on("[data-cancel-preview]")) { cab.preview = null; renderCabinet(); return; }
  if ((el = on("[data-sub]"))) {
    haptic();
    const options = el.dataset.options.split("|");
    const current = cab.overview.roster.find(p => String(p.id) === el.dataset.sub)?.subgroup || "";
    updateStudent({ studentId: Number(el.dataset.sub), subgroup: options[(options.indexOf(current) + 1) % options.length] });
    return;
  }
  if ((el = on("[data-rm]"))) {
    haptic();
    const id = Number(el.dataset.rm);
    if (cab.armed === id) updateStudent({ studentId: id, remove: true });
    else { cab.armed = id; renderCabinet(); }
    return;
  }
  if ((el = on("[data-scheme]"))) { saveCabinetSettings({ scheme: el.dataset.scheme }); return; }
  if ((el = on("[data-track]"))) {
    const subject = cab.overview.subjects.find(s => String(s.id) === el.dataset.track);
    if (subject) saveCabinetSettings({ subjectId: subject.id, tracked: !subject.tracked });
    return;
  }
  if ((el = on("[data-decide]"))) { haptic(); decideRequest(el.dataset.decide, el.dataset.approve === "1"); return; }
  if ((el = on("[data-invite]"))) {
    haptic();
    const invite = attendance.cabinet?.invite;
    if (!invite) return;
    if (el.dataset.invite === "share") shareInvite(invite);
    else if (el.dataset.invite === "copy") copyInvite(invite);
    else resetInvite();
    return;
  }
  if (on("[data-approve-all]")) { haptic(); approveRoster(); return; }
  if ((el = on("[data-revoke]"))) { haptic(); revokeMember(el.dataset.revoke); return; }
  if ((el = on("[data-deputy]"))) { haptic(); setDeputy(el.dataset.deputy, el.dataset.on === "1"); return; }
});
document.getElementById("starosta-back")?.addEventListener("click", () => { haptic(); showTab("profile"); });
NESTED_SCREENS.starosta = {
  parent: "profile",
  // «Назад» из журнала предмета — к списку предметов, из кабинета — в профиль.
  back: () => {
    if (cab.subjectId) { cab.subjectId = 0; cab.journal = null; renderCabinet(); return; }
    showTab("profile");
  },
};

/** Кнопка «Кабинет старосты» в меню бота открывает мини-апп с ?screen=starosta (ВК — #starosta). */
function openCabinetFromLink() {
  if (attendance.deepLinkDone || !isLeader()) return;
  const wanted = new URLSearchParams(location.search).get("screen") === "starosta"
    || /starosta/.test(location.hash || "") || tg?.initDataUnsafe?.start_param === "starosta";
  if (!wanted) return;
  attendance.deepLinkDone = true;
  openStarosta();
}

// ── Отметка на паре (студент) и «Моя посещаемость» ─────────────────────────
// Кнопка появляется в карточке «Идёт сейчас / Следующая пара», если староста ведёт этот
// предмет, студент подтверждён и есть в списке группы. Окно отметки — от 10 минут до
// начала до 20 минут после; время сравниваем по Новосибирску, сервер проверяет ещё раз.
const MARK_WORDS = { present: "был", absent: "не был", excused: "уважительная причина" };
const checkin = { loading: null, loadedAt: 0, loadedScope: null, busy: false, target: null, location: null, errors: {}, settings: false,
  my: null, myError: "", open: new Set() };
const two = n => String(n).padStart(2, "0");
const CHECKIN_LABELS = { code: "🔢 Ввести код старосты", geo: "📍 Отметиться", geo_code: "📍 Отметиться с кодом" };

function attendanceActive() {
  const r = state.roles || {};
  return attendanceAvailable() && !!r.enabled && !!r.verified && !r.blocked;
}

function attendanceScope() {
  return JSON.stringify([state.user?.id, state.institution, state.group, state.roles?.group, key(startOfToday())]);
}

function loadMyAttendance(force = false) {
  if (!attendanceActive()) { state.att = null; return Promise.resolve(); }
  const scope = attendanceScope();
  if (!force && checkin.loadedScope === scope && Date.now() - checkin.loadedAt < 120000) return Promise.resolve();
  if (checkin.loading?.scope === scope) return checkin.loading.promise;
  const request = { scope, promise: null };
  request.promise = api("att/me")
    .then(data => {
      if (checkin.loading !== request || !attendanceActive() || scope !== attendanceScope()) return;
      state.att = data;
      checkin.loadedAt = Date.now();
      checkin.loadedScope = scope;
      if (document.getElementById("screen-home")?.classList.contains("active")) renderHome();
      renderAttendance();
    })
    .catch(() => { /* Home remains usable while attendance is unavailable. */ })
    .finally(() => { if (checkin.loading === request) checkin.loading = null; });
  checkin.loading = request;
  return request.promise;
}

function nskStamp() {
  const p = nskParts();
  return `${p.year}-${two(p.month)}-${two(p.day)}T${two(p.hour)}:${two(p.minute)}`;
}

function attEntry(lesson) {
  if (state.att?.state !== "ok" || !lesson) return null;
  const date = key(startOfToday());
  return state.att.classes.find(c => c.date === date && c.start === lesson.start && c.name === lesson.name) || null;
}

const entryKey = entry => `${entry.subjectId}|${entry.date}|${entry.start}`;

/** «Карта»: план этажа СибГУТИ с аудиторией (floorplan.js). Только у студентов СибГУТИ и у пар с аудиторией. */
function heroActionsHtml(lesson) {
  const rooms = lessonParts(lesson).length ? lessonParts(lesson).map(p => p.room) : [lesson.room];
  const map = (!state.institution || state.institution === "sibsutis") && rooms.some(Boolean)
    ? `<button type="button" class="hero-action" data-plan-open>${window.TimoraIcon ? window.TimoraIcon("map") : ""}Карта</button>` : "";
  const practice = INIT
    ? '<button type="button" class="hero-action practice-plus" data-practice-home aria-label="Карточки и пробный тест">+</button>' : "";
  return map || practice ? `<div class="hero-actions">${map}${practice}</div>` : "";
}

function attActionHtml(lesson) {
  const entry = attEntry(lesson);
  if (!entry) return "";
  if (entry.status === "present") return `<div class="att-inline ok">✓ Вы отмечены на этой паре</div>`;
  if (entry.status) return `<div class="att-inline muted">Староста отметил: ${esc(MARK_WORDS[entry.status] || entry.status)}</div>`;
  if (entry.mode === "starosta") return `<div class="att-inline muted">На этой паре посещаемость отмечает староста</div>`;
  const now = nskStamp();
  if (now < entry.opens) return `<div class="att-inline muted">Отметиться можно с ${esc(entry.opens.slice(11))}</div>`;
  if (now > entry.closes) return `<div class="att-inline muted">Отметка закрыта — если вы были, скажите старосте</div>`;
  const key = entryKey(entry);
  const error = checkin.errors[key];
  const note = error
    ? `<div class="att-inline warn">${esc(error)}${checkin.settings
      ? ` <button type="button" class="att-link" data-att-geo-settings>Открыть настройки</button>` : ""}</div>`
    : GEO_MODES.has(entry.mode)
      ? `<div class="att-inline muted">Нужно быть у ${esc(entry.place || "корпуса")}, не дальше ${entry.radius || 75} м. Сохраним только расстояние, не координаты.</div>`
      : "";
  return `<button type="button" class="att-checkin" data-checkin="${esc(key)}">${CHECKIN_LABELS[entry.mode] || "✋ Отметиться"}</button>${note}`;
}

// ── Геолокация ─────────────────────────────────────────────────────────────
// Telegram — LocationManager (Bot API 8.0+), ВКонтакте — VKWebAppGetGeodata, иначе — браузер.
// Координаты уходят на сервер только в запросе отметки; сервер считает расстояние и их не хранит.
function locationError(message, needsSettings = false) {
  const error = new Error(message);
  error.needsSettings = needsSettings;
  return error;
}

function tgLocation(tg) {
  const lm = tg.LocationManager;
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(locationError("Telegram не ответил. Попробуйте ещё раз.")), 20000);
    const done = (fn, value) => { clearTimeout(timer); fn(value); };
    const ask = () => {
      if (!lm.isLocationAvailable) {
        done(reject, locationError("На этом устройстве Telegram не даёт геолокацию. Откройте Timora на телефоне."));
        return;
      }
      lm.getLocation(data => {
        if (data) done(resolve, { lat: data.latitude, lon: data.longitude, accuracy: data.horizontal_accuracy });
        else if (lm.isAccessRequested && !lm.isAccessGranted) {
          done(reject, locationError("Нет доступа к геолокации. Разрешите его в настройках и нажмите ещё раз.", true));
        } else done(reject, locationError("Не получилось определить местоположение. Включите геолокацию на телефоне."));
      });
    };
    if (lm.isInited) ask(); else lm.init(ask);       // init не зовёт колбэк повторно, поэтому проверяем сами
  });
}

function browserLocation() {
  return new Promise((resolve, reject) => {
    if (!navigator.geolocation?.getCurrentPosition) {
      reject(locationError("Здесь геолокация недоступна — обновите приложение или откройте Timora на телефоне."));
      return;
    }
    navigator.geolocation.getCurrentPosition(
      pos => resolve({ lat: pos.coords.latitude, lon: pos.coords.longitude, accuracy: pos.coords.accuracy }),
      error => reject(locationError(error?.code === 1
        ? "Доступ к геолокации запрещён — разрешите его и нажмите ещё раз."
        : "Не получилось определить местоположение. Включите геолокацию и попробуйте ещё раз.")),
      { enableHighAccuracy: true, timeout: 15000, maximumAge: 0 });
  });
}

async function getLocation() {
  if (IS_VK) {
    try {
      const data = await vkBridge?.send?.("VKWebAppGetGeodata");
      if (data?.available && Number.isFinite(Number(data.lat))) {
        return { lat: Number(data.lat), lon: Number(data.long), accuracy: data.accuracy ?? null };
      }
    } catch (e) { /* ниже — понятная ошибка */ }
    throw locationError("ВКонтакте не передал геолокацию. Разрешите доступ к местоположению и нажмите ещё раз.");
  }
  const tg = window.Telegram?.WebApp;
  if (tg?.LocationManager && tg.isVersionAtLeast?.("8.0")) return tgLocation(tg);
  return browserLocation();
}

async function submitCheckin(entry, code = "", location = null) {
  if (checkin.busy || !entry) return false;
  checkin.busy = true;
  const key = entryKey(entry);
  const where = location || (entry.mode === "geo_code" ? checkin.location : null);
  try {
    await api("att/checkin", { subjectId: entry.subjectId, date: entry.date, start: entry.start, code,
      ...(where ? { lat: where.lat, lon: where.lon, accuracy: where.accuracy } : {}) });
    entry.status = "present";
    delete checkin.errors[key];
    checkin.location = null;
    closeCodeSheet();
    haptic("medium");
    toast("Вы отмечены ✓");
    renderHome();
    return true;
  } catch (e) {
    const message = e.message || "Не получилось отметиться";
    const note = document.getElementById("att-code-note");
    if (code && note) note.textContent = message;
    else { checkin.errors[key] = message; checkin.settings = false; }
    toast(message);
    return false;
  } finally {
    checkin.busy = false;
  }
}

async function geoCheckin(entry, button) {
  const key = entryKey(entry);
  delete checkin.errors[key];
  button.disabled = true;
  button.textContent = "Определяем, где вы…";
  let location;
  try {
    location = await getLocation();
  } catch (e) {
    checkin.errors[key] = e.message;
    checkin.settings = !!e.needsSettings;
    haptic("heavy");
    renderHome();
    return;
  }
  if (entry.mode === "geo_code") {
    checkin.location = location;
    renderHome();
    openCodeSheet(entry);
    return;
  }
  button.textContent = "Отмечаем…";
  if (!(await submitCheckin(entry, "", location))) renderHome();
}

function openCodeSheet(entry) {
  checkin.target = entry;
  const input = document.getElementById("att-code-input");
  if (input) input.value = "";
  const note = document.getElementById("att-code-note");
  if (note) note.textContent = `${entry.name} · ${entry.start}. Четыре цифры с экрана старосты, код меняется каждые 30 секунд.`;
  document.getElementById("att-code-sheet")?.classList.remove("hidden");
  setTimeout(() => input?.focus?.(), 50);
}

function closeCodeSheet() {
  document.getElementById("att-code-sheet")?.classList.add("hidden");
}

document.getElementById("home-next")?.addEventListener("click", event => {
  if (event.target.closest?.("[data-practice-home]")) {
    if (state.heroLesson) openStudyTool("practice", key(startOfToday()), state.heroLesson);
    return;
  }
  if (event.target.closest?.("[data-plan-open]")) {
    haptic();
    if (state.heroLesson) window.TimoraPlan?.open(state.heroLesson);
    return;
  }
  const note = event.target.closest?.("[data-note-id]");            // заметка к паре — открыть правку
  if (note) { haptic(); openNoteById(Number(note.dataset.noteId)); return; }
  const groupNote = event.target.closest?.("button[data-group-note-id]");
  if (groupNote) { haptic(); openNoteById(Number(groupNote.dataset.groupNoteId), true); return; }
  if (event.target.closest?.("[data-att-geo-settings]")) {
    window.Telegram?.WebApp?.LocationManager?.openSettings?.();
    return;
  }
  const button = event.target.closest?.("[data-checkin]");
  if (!button) return;
  const [subjectId, date, start] = button.dataset.checkin.split("|");
  const entry = state.att?.classes?.find(c => String(c.subjectId) === subjectId && c.date === date && c.start === start);
  if (!entry || checkin.busy) return;
  haptic();
  if (GEO_MODES.has(entry.mode)) { geoCheckin(entry, button); return; }
  if (entry.mode === "code") { openCodeSheet(entry); return; }
  button.disabled = true;
  button.textContent = "Отмечаем…";
  submitCheckin(entry).then(ok => { if (!ok) renderHome(); });
});
document.getElementById("att-code-input")?.addEventListener("input", event => {
  const digits = event.target.value.replace(/\D/g, "").slice(0, 4);
  event.target.value = digits;
  if (digits.length === 4) submitCheckin(checkin.target, digits);      // четыре цифры — отправляем сразу
});
document.getElementById("att-code-ok")?.addEventListener("click", () => {
  submitCheckin(checkin.target, (document.getElementById("att-code-input")?.value || "").trim());
});
document.getElementById("att-code-cancel")?.addEventListener("click", closeCodeSheet);
document.getElementById("att-code-sheet")?.addEventListener("click", event => {
  if (event.target.id === "att-code-sheet") closeCodeSheet();
});

// ── «Войти через Timora» ─────────────────────────────────────────────────────
// Стороннее приложение показывает код и ссылку: ?connect=ABCD-EFGH или #connect=… (ВКонтакте),
// startapp=connect_ABCDEFGH (Telegram). Студент уже вошёл в мини-апп — он и решает, дать ли доступ.

function cleanConnectCode(raw) {
  const letters = String(raw || "").toUpperCase().replace(/[^A-Z0-9]/g, "");
  return letters.length === 8 ? `${letters.slice(0, 4)}-${letters.slice(4)}` : "";
}

const CONNECT_CODE = cleanConnectCode(new URLSearchParams(location.search).get("connect")
  || new URLSearchParams(location.hash.replace(/^#/, "")).get("connect")
  || (String(tg?.initDataUnsafe?.start_param || "").startsWith("connect_") ? tg.initDataUnsafe.start_param.slice(8) : ""));
const connect = { done: false, code: "", busy: false };

async function openConnectFromLink(code = CONNECT_CODE) {
  if (!code || connect.done) return;
  connect.done = true;
  connect.code = code;
  try {
    const info = await api("connect/info", { code });
    document.getElementById("connect-heading").textContent = `«${info.app}» просит доступ к вашему аккаунту Timora`;
    setHTML(document.getElementById("connect-scopes"), (info.scopeTitles || []).map(t => `<li>${esc(t)}</li>`).join(""));
    document.getElementById("connect-note").textContent = "Только чтение. Пароли приложению не передаются. " +
      `Подтверждайте, только если сами начали вход в этом приложении — код ${info.code}. ` +
      "Отозвать доступ: Профиль → Подключённые приложения.";
    document.getElementById("connect-sheet")?.classList.remove("hidden");
  } catch (error) {
    toast(error.message || "Код не найден или уже истёк");
  }
}

async function decideConnect(allow) {
  if (connect.busy || !connect.code) return;
  connect.busy = true;
  try {
    const result = await api("connect/decide", { code: connect.code, allow });
    toast(allow ? `Готово: вернитесь в «${result.app}»` : "Вход отклонён");
    document.getElementById("connect-sheet")?.classList.add("hidden");
  } catch (error) {
    toast(error.message || "Не удалось ответить — попробуйте ещё раз");
  } finally {
    connect.busy = false;
  }
}

function renderConnections(items) {
  const list = document.getElementById("connections-list");
  if (!list) return;
  setHTML(list, items.length ? items.map(item => `
    <div class="card compact row between">
      <div class="grow"><div class="strong">${esc(item.app)}</div>
        <div class="muted">${esc((item.scopeTitles || []).join(", "))}</div></div>
      <button type="button" class="secondary small" data-connection="${esc(item.id)}" style="width:auto">Отключить</button>
    </div>`).join("") : '<div class="muted">Вы не давали доступ сторонним приложениям.</div>');
}

async function openConnections() {
  document.getElementById("connections-sheet")?.classList.remove("hidden");
  setHTML(document.getElementById("connections-list"), skeleton(1));
  try { renderConnections((await api("connections")).items || []); }
  catch (error) { setHTML(document.getElementById("connections-list"), `<div class="muted">${esc(error.message)}</div>`); }
}

document.getElementById("connect-allow")?.addEventListener("click", () => decideConnect(true));
document.getElementById("connect-deny")?.addEventListener("click", () => decideConnect(false));
document.getElementById("connections-row")?.addEventListener("click", () => { haptic(); openConnections(); });
document.getElementById("connections-close")?.addEventListener("click", () =>
  document.getElementById("connections-sheet")?.classList.add("hidden"));
document.getElementById("connections-list")?.addEventListener("click", async event => {
  const button = event.target.closest?.("[data-connection]");
  if (!button) return;
  button.disabled = true;
  try {
    renderConnections((await api("connections/revoke", { id: button.dataset.connection })).items || []);
    toast("Доступ отозван");
  } catch (error) {
    button.disabled = false;
    toast(error.message || "Не удалось отключить");
  }
});

// «Моя посещаемость»
function openMyAttendance() {
  showTab("myatt");
  loadMyStats();
}

async function loadMyStats() {
  checkin.myError = "";
  renderMyAttendance();
  try {
    checkin.my = await api("att/my");
  } catch (e) {
    checkin.myError = e.message || "Не получилось загрузить";
  }
  renderMyAttendance();
}

const ATT_STATE_TEXT = {
  not_verified: ["🔵", "Нужно подтверждение", "Посещаемость видят подтверждённые студенты: отправьте заявку в профиле."],
  blocked: ["⛔️", "Отметки отключены", "Администратор отключил вам посещаемость. Вопросы — в поддержку."],
  no_roster: ["📋", "Журнала пока нет", "Староста ещё не загрузил список группы в Timora."],
  not_in_roster: ["🔎", "Вас нет в списке группы", "У старосты в списке нет вашего ФИО — проверьте, как вы его указали, или скажите старосте."],
};

function renderMyAttendance() {
  const box = document.getElementById("myatt-list");
  const data = checkin.my;
  document.getElementById("myatt-subtitle").textContent = data?.group ? `Группа ${data.group}` : "";
  if (checkin.myError) { setHTML(box, stateCard("⚠️", "Не загрузилось", checkin.myError, "Повторить", loadMyStats)); return; }
  if (!data) { setHTML(box, skeleton(3)); return; }
  if (data.state !== "ok") {
    const [glyph, head, note] = ATT_STATE_TEXT[data.state] || ["⚠️", "Недоступно", ""];
    setHTML(box, stateCard(glyph, head, note));
    return;
  }
  if (!data.subjects.length) { setHTML(box, stateCard("🗓", "Журналов пока нет", "Староста ещё не выбрал предметы.")); return; }
  const symbols = SCHEME_SYMBOLS[data.scheme] || SCHEME_SYMBOLS.plus_minus;
  setHTML(box, data.subjects.map(s => {
    const pct = s.percent;
    const open = checkin.open.has(s.subjectId);
    const counts = [`был ${s.present}`, `не был ${s.absent}`, s.excused ? `уважительная ${s.excused}` : ""].filter(Boolean).join(" · ");
    return `<div class="card compact myatt-card" data-myatt="${s.subjectId}" role="button">
      <div class="myatt-head">
        <div class="grow"><div class="strong" data-tr="s">${esc(s.discipline)}</div><div class="muted">${esc(subjectLabel(s))}</div></div>
        <div class="myatt-pct ${pct !== null && pct < 70 ? "low" : ""}">${pct === null ? "—" : pct + "%"}</div>
      </div>
      <div class="myatt-bar"><i style="width:${pct ?? 0}%"></i></div>
      <div class="tertiary" style="margin-top:7.5px">${esc(counts)} · прошло ${s.held} из ${s.total}</div>
      ${open ? `<div class="myatt-dates">${s.classes.length ? s.classes.map(c =>
        `<span class="${esc(c.status)}">${esc(shortDate(c.date))} ${esc(symbols[c.status] || (c.status ? MARK_WORDS[c.status] : "·"))}</span>`).join("")
        : `<span>Пар ещё не было</span>`}</div>` : ""}
    </div>`;
  }).join(""));
}

document.getElementById("myatt-list")?.addEventListener("click", event => {
  const card = event.target.closest?.("[data-myatt]");
  if (!card) return;
  haptic();
  const id = Number(card.dataset.myatt);
  if (checkin.open.has(id)) checkin.open.delete(id); else checkin.open.add(id);
  renderMyAttendance();
});
document.getElementById("myatt-row")?.addEventListener("click", () => { haptic(); openMyAttendance(); });
document.getElementById("myatt-back")?.addEventListener("click", () => { haptic(); showTab("study"); });
NESTED_SCREENS.myatt = { parent: "study", back: () => showTab("study") };

// ── Настройка «Показывать рекламу» ─────────────────────────────────────────
function renderAdsSetting() {
  const row = document.getElementById("ads-row");
  if (!row) return;
  row.classList.toggle("on", !ads.off);
  row.classList.toggle("busy", ads.busy);
  row.setAttribute("aria-checked", ads.off ? "false" : "true");
  document.getElementById("ads-switch")?.classList.toggle("on", !ads.off);
}

async function saveAdsOff(off) {
  if (ads.busy) return;
  ads.busy = true; renderAdsSetting();
  const previous = ads.off;
  setAdsOffLocal(off);                         // интерфейс меняем сразу
  renderPromo(off ? [] : readJSON(PROMO_KEY, []));
  try {
    const data = await api("ads", { off });
    applyBanners(data.banners, !!data.adsOff, data.rotateSeconds);
    toast(off ? "Реклама отключена" : "Спасибо! Реклама помогает Timora развиваться");
  } catch (e) {
    setAdsOffLocal(previous);
    renderPromo();
    toast(e.message || "Не удалось сохранить настройку");
  } finally {
    ads.busy = false; renderAdsSetting();
  }
}

function openAdsSheet() {
  document.getElementById("ads-sheet").classList.remove("hidden");
  haptic();
}
function closeAdsSheet() { document.getElementById("ads-sheet").classList.add("hidden"); }

document.getElementById("ads-row")?.addEventListener("click", () => {
  if (ads.busy) return;
  // Отключение — только после предупреждения; включение — сразу.
  if (!ads.off) openAdsSheet(); else { haptic(); saveAdsOff(false); }
});
document.getElementById("ads-keep")?.addEventListener("click", closeAdsSheet);
document.getElementById("ads-disable")?.addEventListener("click", () => { closeAdsSheet(); saveAdsOff(true); });
document.getElementById("ads-sheet")?.addEventListener("click", event => {
  if (event.target.id === "ads-sheet") closeAdsSheet();
});

function countdown(start) {
  const diff = (minutesOf(start) || 0) - nowMinutes();
  if (diff <= 0) return "";
  if (diff < 60) return `через ${diff} мин`;
  const h = Math.floor(diff / 60), m = diff % 60;
  return m ? `через ${h} ч ${m} мин` : `через ${h} ч`;
}

/**
 * Подгруппы пары: один предмет в одно время, но у каждой подгруппы свой преподаватель
 * и кабинет (ИП-514: Подгруппа 1 — а.422 (К.5), Подгруппа 2 — а.419 (К.1)).
 */
function lessonParts(l) {
  return Array.isArray(l?.subgroups) ? l.subgroups.filter(p => p && (p.subgroup || p.room || p.teachers?.length)) : [];
}

/** Смысл типа пары (с сервера, одинаково для всех вузов) → цвет точки у типа. Неизвестное — без цвета. */
const LESSON_KINDS = new Set(["lecture", "practice", "seminar", "lab", "exam", "credit", "consultation",
  "coursework", "selfstudy", "internship", "event"]);
const LESSON_STATUS = { canceled: "Отменена", replaced: "Замена", moved: "Перенесена" };
const NGMU_MISSING_CLINICAL_LOCATION = "Место уточните у старосты своей группы.";

function ngmuClinicalLocationButton(lesson, index) {
  return state.institution === "ngmu" && lesson.note === NGMU_MISSING_CLINICAL_LOCATION &&
    lesson.status !== "canceled" && lesson.start && lesson.end && canEditLessons()
    ? `<button type="button" class="note-add" data-ngmu-location="${index}">Указать место</button>` : "";
}

function kindClass(l) {
  return LESSON_KINDS.has(l?.kind) ? ` kind-${l.kind}` : "";
}

/** «Практика · ауд. 218». У пары по подгруппам кабинеты — в строках подгрупп. */
function lessonMeta(l) {
  const type = l.type ? `<span class="kind-dot${kindClass(l)}" data-tr="s">${esc(l.type)}</span>` : "";
  const room = l.room && !lessonParts(l).length ? esc(lessonRoom(l)) : "";
  return [type, room].filter(Boolean).join(" · ");
}

function lessonRoom(lesson) {
  return state.institution === "ngmu" ? lesson.room : "ауд. " + lesson.room;
}

/** Бейдж «Отменена» / «Замена» — только когда вуз сам это пишет. */
function lessonStatusHtml(l) {
  const label = LESSON_STATUS[l?.status];
  return label ? ` <span class="badge ${l.status === "canceled" ? "crit" : "warn"}">${label}</span>` : "";
}

/** Пояснение вуза к паре («с 12.45», «онлайн: https://…»). Ссылки https — кликабельны. */
function lessonNoteHtml(l) {
  if (!l?.note) return "";
  const parts = String(l.note).split(/(https:\/\/[^\s,;]+)/g);
  const html = parts.map(part => /^https:\/\/[^\s,;]+$/.test(part)
    ? `<a href="#" data-external="${esc(part)}">${esc(part.replace(/^https:\/\//, "").slice(0, 40))}</a>`
    : esc(part)).join("");
  return `<div class="tertiary lesson-note">${html}</div>`;
}
document.addEventListener("click", event => {
  const link = event.target.closest?.("[data-external]");
  if (!link) return;
  event.preventDefault();
  openExternal(link.dataset.external);
});

function subgroupsHtml(l, withTeachers = true) {
  const parts = lessonParts(l);
  if (!parts.length) return "";
  return `<div class="subgroups${withTeachers ? "" : " compact"}">${parts.map(p => `
    <div class="subgroup">
      <div class="subgroup-line">${[
        p.subgroup ? `<span class="subgroup-name">${esc(p.subgroup)}</span>` : "",
        p.room ? `ауд. ${esc(p.room)}` : "",
      ].filter(Boolean).join(" · ")}</div>
      ${withTeachers && p.teachers?.length ? `<div class="tertiary" data-tr="p">${esc(p.teachers.join(", "))}</div>` : ""}
    </div>`).join("")}</div>`;
}

function lessonRow(l, isNow, session = false) {
  return `<div class="card compact row${session ? " session-entry" : ""}${l.status === "canceled" ? " canceled" : ""}">
    <div class="time" style="width:41px;flex:none"><div class="strong" style="font-size:12px">${esc(l.start)}</div></div>
    <div class="grow">
      <div class="strong nowrap"><span data-tr="s">${esc(l.name)}</span>${lessonStatusHtml(l)}</div>
      <div class="muted nowrap">${lessonMeta(l)}</div>
      ${l.custom ? `<div class="tertiary">✏️ Добавил староста</div>` : ""}
      ${subgroupsHtml(l, false)}
    </div>
    ${isNow ? '<span class="badge ink">Сейчас</span>' : ""}
  </div>`;
}

// ── Расписание ─────────────────────────────────────────────────────────────

let scheduleWeekBoard = false;
function renderSchedule() {
  renderLessonsButton();
  const week = Array.from({ length: 7 }, (_, i) => addDays(state.weekStart, i));
  // «21–27 сентября»; неделя на стыке месяцев — «29 сентября – 5 октября».
  const dayMonth = d => d.toLocaleDateString(LOCALE, { day: "numeric", month: "long" });
  document.getElementById("week-title").textContent = week[0].getMonth() === week[6].getMonth()
    ? `${week[0].getDate()}–${dayMonth(week[6])}` : `${dayMonth(week[0])} – ${dayMonth(week[6])}`;

  const strip = document.getElementById("weekstrip");
  const focusedDay = document.activeElement?.parentElement === strip ? document.activeElement.dataset.date : null;
  const stripChanged = setHTML(strip, week.map(d => {
    const date = key(d);
    const active = sameDay(d, state.selectedDate);
    const label = d.toLocaleDateString(LOCALE, { weekday: "long", day: "numeric", month: "long" });
    return `<button type="button" class="day ${active ? "selected" : ""}${dayHasNotes(date) ? " has-note" : ""}" data-date="${date}"
      aria-pressed="${active}" aria-label="${esc(label)}">
      <span class="dow">${d.toLocaleDateString(LOCALE, { weekday: "short" }).replace(".", "")}</span>
      <span class="num">${d.getDate()}</span>
    </button>`;
  }).join(""));
  if (stripChanged && focusedDay) strip.querySelector(`[data-date="${focusedDay}"]`)?.focus({ preventScroll: true });

  const box = document.getElementById("schedule-list");
  const selected = key(state.selectedDate);
  const session = winterSessionOn(selected);
  const caption = document.getElementById("schedule-session-caption");
  if (caption) caption.hidden = !state.group || !(scheduleWeekBoard ? week.some(day => winterSessionOn(key(day))) : session);
  const lessons = state.lessonsByDay[selected];
  const exportButton = document.getElementById("schedule-export");
  if (exportButton) exportButton.disabled = !lessons?.some(lesson => lesson.status !== "canceled");
  if (!state.group) {
    setHTML(box, stateCard("🎓", "Выберите группу", "Профиль → Учебная группа.", "Открыть профиль", () => showTab("profile")));
  } else if (scheduleWeekBoard) {
    setHTML(box, week.map(day => {
      const date = key(day);
      const isSession = winterSessionOn(date);
      const items = state.lessonsByDay[date];
      const heading = day.toLocaleDateString(LOCALE, { weekday: "long", day: "numeric", month: "long" });
      return `<section class="week-board-day card compact">
        <button type="button" class="lesson-detail-trigger" data-schedule-day="${date}">${esc(heading)}</button>
        ${items?.length ? items.map(lesson => lessonRow(lesson, false, isSession)).join("")
          : `<div class="muted">${state.scheduleErrors[date] ? "Не удалось обновить" : items ? (isSession ? "Событий сессии пока нет" : "Пар нет") : "Загрузка…"}</div>`}
      </section>`;
    }).join(""));
  } else if (lessons === undefined && state.scheduleErrors[key(state.selectedDate)]) {
    setHTML(box, stateCard("⚠️", "Расписание не загрузилось", state.scheduleErrors[key(state.selectedDate)], "Повторить", () => loadDay(state.selectedDate, true)));
  } else if (lessons === undefined) {
    setHTML(box, skeleton(3));
  } else if (!lessons.length) {
    // Пару отменили, а заметка к ней осталась — показываем её над «Пар нет».
    setHTML(box, orphanNotesHtml(notesByLesson(selected, lessons).orphans)
      + stateCard("📭", session ? "Событий сессии пока нет" : "Пар нет",
          session ? "Экзамены и предэкзаменационные занятия появятся после публикации расписания вузом."
            : "На этот день занятий не найдено.", "Обновить", () => loadDay(state.selectedDate, true)));
  } else {
    const { byLesson, orphans } = notesByLesson(key(state.selectedDate), lessons);
    setHTML(box, orphanNotesHtml(orphans) + withWindows(lessons, l => `
      <div class="card shadow lesson${l.status === "canceled" ? " canceled" : ""}${kindClass(l)}${session ? " session-entry" : ""}">
        <div class="time"><div class="start">${esc(l.start)}</div><div class="end">${esc(l.end)}</div></div>
        <div class="grow">
          <div class="name">${INIT
            ? `<button type="button" class="lesson-detail-trigger" data-practice-detail="${lessons.indexOf(l)}" data-tr="s">${esc(l.name)}</button>`
            : `<span data-tr="s">${esc(l.name)}</span>`}${lessonStatusHtml(l)}</div>
          <div class="muted" style="margin-top:5px">${lessonMeta(l)}</div>
          ${lessonParts(l).length ? subgroupsHtml(l) : l.teachers?.length ? `<div class="tertiary" style="margin-top:5px" data-tr="p">${esc(l.teachers.join(", "))}</div>` : ""}
          ${lessonNoteHtml(l)}
          ${ngmuClinicalLocationButton(l, lessons.indexOf(l))}
          ${lessonCustomHtml(l)}
          ${lessonNotesHtml(l, byLesson.get(l), lessons.indexOf(l))}
        </div>
      </div>`, session));
  }
}

function setWeekBoard(enabled) {
  scheduleWeekBoard = enabled;
  const button = document.getElementById("schedule-week-board");
  button?.setAttribute("aria-pressed", String(enabled));
  if (button) button.textContent = enabled ? "По дням" : "Вся неделя";
}

// Клик по дню недели — один обработчик на всю полосу, а не новый на каждую перерисовку.
document.getElementById("weekstrip")?.addEventListener("click", event => {
  const el = event.target.closest(".day");
  if (!el) return;
  setWeekBoard(false);
  state.selectedDate = dateOfKey(el.dataset.date);
  renderSchedule();
  loadDay(state.selectedDate);
});

document.getElementById("week-prev").addEventListener("click", () => shiftWeek(-1));
document.getElementById("week-next").addEventListener("click", () => shiftWeek(1));
document.getElementById("week-today").addEventListener("click", () => {
  setWeekBoard(false);
  state.selectedDate = startOfToday();
  state.weekStart = mondayOf(state.selectedDate);
  renderSchedule();
  loadDay(state.selectedDate);
});
document.getElementById("schedule-week-board")?.addEventListener("click", () => {
  setWeekBoard(!scheduleWeekBoard);
  renderSchedule();
  if (scheduleWeekBoard) loadWeek();
  else loadDay(state.selectedDate);
});
document.getElementById("schedule-favorites")?.addEventListener("click", () => openStudyTool("favorites"));
document.getElementById("schedule-export")?.addEventListener("click", () => openStudyTool(
  "calendar", key(state.selectedDate), state.lessonsByDay[key(state.selectedDate)] || []
));

function shiftWeek(delta) {
  state.weekStart = addDays(state.weekStart, delta * 7);
  state.selectedDate = addDays(state.selectedDate, delta * 7);
  renderSchedule();
  loadWeek();
}

/** Соседний день. С воскресенья вперёд — понедельник следующей недели, с понедельника назад — прошлой. */
function stepDay(delta) {
  const next = addDays(state.selectedDate, delta);
  const weekChanged = !sameDay(mondayOf(next), state.weekStart);
  state.selectedDate = next;
  if (weekChanged) state.weekStart = mondayOf(next);
  renderSchedule();
  if (weekChanged) loadWeek();
  loadDay(state.selectedDate);
}

// ── Свайпы по расписанию ───────────────────────────────────────────────────
// По списку пар: влево — следующий день, вправо — предыдущий; на краю недели листается неделя.
// По полосе дней — сразу неделя. Вертикальную прокрутку не перехватываем: жест засчитывается, только если
// палец ушёл в сторону заметно дальше, чем вверх-вниз. Края экрана оставляем системе (назад в iOS и т. п.).
const SWIPE_MIN = 56, SWIPE_EDGE = 24, SWIPE_SLOW_MS = 900;
const swipe = { active: false, x: 0, y: 0, dx: 0, dy: 0, at: 0, horizontal: null, week: false };

function swipeList() { return document.getElementById("schedule-list"); }

function insideHorizontalScroller(target) {
  for (let el = target; el && el.id !== "screen-schedule"; el = el.parentElement) {
    if (el.scrollWidth > el.clientWidth + 2 && /auto|scroll/.test(getComputedStyle(el).overflowX)) return true;
  }
  return false;
}

function resetSwipeOffset() {
  const list = swipeList();
  if (list?.style.transform) { list.style.transition = "transform .18s ease"; list.style.transform = ""; }
}

function playSwipeIn(delta) {
  const list = swipeList();
  if (!list) return;
  list.style.transition = "";
  list.style.transform = "";
  list.classList.remove("swipe-in-next", "swipe-in-prev");
  void list.offsetWidth;                                  // перезапуск анимации при быстрых свайпах подряд
  list.classList.add(delta > 0 ? "swipe-in-next" : "swipe-in-prev");
}

function onScheduleTouchStart(event) {
  swipe.active = false;
  if (event.touches?.length !== 1) return;
  const t = event.touches[0];
  const width = window.innerWidth || 400;
  if (t.clientX < SWIPE_EDGE || t.clientX > width - SWIPE_EDGE) return;
  if (insideHorizontalScroller(event.target)) return;
  Object.assign(swipe, { active: true, x: t.clientX, y: t.clientY, dx: 0, dy: 0, at: Date.now(), horizontal: null,
                         week: scheduleWeekBoard || !!event.target?.closest?.("#weekstrip, .weeknav") });
}

function onScheduleTouchMove(event) {
  if (!swipe.active || event.touches?.length !== 1) return;
  const t = event.touches[0];
  swipe.dx = t.clientX - swipe.x;
  swipe.dy = t.clientY - swipe.y;
  if (swipe.horizontal === null && (Math.abs(swipe.dx) > 10 || Math.abs(swipe.dy) > 10)) {
    swipe.horizontal = Math.abs(swipe.dx) > Math.abs(swipe.dy) * 1.3;
  }
  // Список чуть едет за пальцем — видно, что жест понят. На слабых устройствах без этого.
  if (swipe.horizontal && !swipe.week && !document.documentElement.classList.contains("lowfx")) {
    const list = swipeList();
    if (list) { list.style.transition = "none"; list.style.transform = `translateX(${Math.round(swipe.dx * 0.3)}px)`; }
  }
}

function onScheduleTouchEnd(event) {
  if (!swipe.active) return;
  swipe.active = false;
  const t = event.changedTouches?.[0];
  if (t) { swipe.dx = t.clientX - swipe.x; swipe.dy = t.clientY - swipe.y; }
  const enough = swipe.horizontal && Math.abs(swipe.dx) >= SWIPE_MIN && Math.abs(swipe.dx) > Math.abs(swipe.dy) * 1.5
    && Date.now() - swipe.at < SWIPE_SLOW_MS;
  if (!enough) { resetSwipeOffset(); return; }
  const delta = swipe.dx < 0 ? 1 : -1;
  haptic("light");
  if (swipe.week) shiftWeek(delta); else stepDay(delta);
  playSwipeIn(delta);
  rememberSwipeHint();                         // уже умеет — подсказка не нужна
}

// Трекпад и мышь с горизонтальной прокруткой (Telegram и ВКонтакте на компьютере): двумя пальцами влево —
// следующий день. Инерция трекпада шлёт события ещё полсекунды — пока они идут, второй раз не листаем.
const WHEEL_STEP = 80;
const wheel = { sum: 0, at: 0, lockedUntil: 0 };

function onScheduleWheel(event) {
  if (event.ctrlKey || Math.abs(event.deltaX) <= Math.abs(event.deltaY)) return;   // вертикаль и масштаб — не наши
  event.preventDefault?.();                    // иначе браузер на Mac листает историю «назад-вперёд»
  const now = Date.now();
  if (now < wheel.lockedUntil) { wheel.lockedUntil = now + 200; return; }
  if (now - wheel.at > 250) wheel.sum = 0;
  wheel.at = now;
  wheel.sum += event.deltaX;
  if (Math.abs(wheel.sum) < WHEEL_STEP) return;
  const delta = wheel.sum > 0 ? 1 : -1;
  wheel.sum = 0;
  wheel.lockedUntil = now + 300;
  if (event.target?.closest?.("#weekstrip, .weeknav")) shiftWeek(delta); else stepDay(delta);
  playSwipeIn(delta);
  rememberSwipeHint();
}

// Подсказка один раз: свайп сам себя не показывает.
const SWIPE_HINT_KEY = "timora.swipeHint";
function rememberSwipeHint() {
  try { localStorage.setItem(SWIPE_HINT_KEY, "1"); } catch (e) { /* приватный режим */ }
}
function showSwipeHint() {
  let seen = false;
  try { seen = localStorage.getItem(SWIPE_HINT_KEY) === "1"; } catch (e) { seen = true; }
  if (seen) return;
  rememberSwipeHint();
  toast("Дни можно листать свайпом влево и вправо");
}

const scheduleScreen = document.getElementById("screen-schedule");
scheduleScreen?.addEventListener("touchstart", onScheduleTouchStart, { passive: true });
scheduleScreen?.addEventListener("touchmove", onScheduleTouchMove, { passive: true });
scheduleScreen?.addEventListener("touchend", onScheduleTouchEnd, { passive: true });
scheduleScreen?.addEventListener("touchcancel", () => { swipe.active = false; resetSwipeOffset(); }, { passive: true });
scheduleScreen?.addEventListener("wheel", onScheduleWheel, { passive: false });
swipeList()?.addEventListener("animationend", () => swipeList()?.classList.remove("swipe-in-next", "swipe-in-prev"));

const scheduleRequests = new Map();
let weekLoading = null;

function scheduleContext() {
  return JSON.stringify([state.institution, state.group, state.scheduleVersion]);
}

function cancelWeek() {
  weekLoading?.controller.abort();
  weekLoading = null;
  for (const request of scheduleRequests.values()) {
    if (request.background || (request.day !== key(state.selectedDate) && request.day !== key(startOfToday()))) {
      request.controller.abort();
    }
  }
}

function resetSchedule() {
  state.scheduleVersion += 1;
  cancelWeek();
  for (const request of scheduleRequests.values()) request.controller.abort();
  scheduleRequests.clear();
  examsLoading?.controller.abort();
  examsLoading = null;
  examsFetchedAt = 0;
  examsLoadError = "";
  clearTimeout(scheduleSaveTimer);
  scheduleSaveTimer = null;
  state.lessonsByDay = {};
  state.scheduleUpdatedAt = {};
  state.scheduleErrors = {};
  state.exams = [];
}

async function loadDay(date, force = false, background = false) {
  if (!state.group) return;
  const day = key(date), group = state.group, institution = state.institution, context = scheduleContext();
  if (!force && state.lessonsByDay[day] !== undefined && !state.scheduleErrors[day] &&
      Date.now() - state.scheduleUpdatedAt[day] < SCHEDULE_FRESH_TTL) return;
  // День уже едет в пакетном запросе недели — ждём его, а не шлём второй запрос.
  if (!force && weekLoading?.days.has(day) && weekLoading.context === context) return weekLoading.promise;
  const requestKey = `${context}:${day}`;
  if (!background) {
    for (const pending of scheduleRequests.values()) {
      if (!pending.background && pending.day !== day && pending.day !== key(startOfToday())) pending.controller.abort();
    }
  }
  const existing = scheduleRequests.get(requestKey);
  if (existing && !existing.controller.signal.aborted) {
    if (!background) existing.background = false;
    return existing.promise;
  }
  delete state.scheduleErrors[day];
  const request = { day, controller: new AbortController(), background, promise: null };
  request.promise = (async () => {
    try {
      const data = await api("schedule", { group, date: ddmmyyyy(date), institution }, request.controller.signal);
      if (scheduleContext() !== context || request.controller.signal.aborted) return;
      if (!Array.isArray(data.lessons)) throw new Error("Сервер вернул неполное расписание. Попробуйте ещё раз.");
      state.lessonsByDay[day] = scheduleEntries(data.lessons, day);
      state.scheduleUpdatedAt[day] = Date.now();
      saveScheduleCache();
    } catch (e) {
      if (scheduleContext() !== context || request.controller.signal.aborted) return;
      state.scheduleErrors[day] = e.message || "Проверьте подключение к интернету.";
    } finally {
      if (scheduleRequests.get(requestKey) === request) scheduleRequests.delete(requestKey);
    }
    // Фоновый вторник не меняет выбранную пятницу и карточки сегодняшнего дня.
    if (day === key(state.selectedDate)) renderSchedule();
    if (day === key(startOfToday())) renderHome();
  })();
  scheduleRequests.set(requestKey, request);
  return request.promise;
}

/** Неделя одним запросом /schedule/range вместо семи отдельных: из России каждый
 *  запрос — это ещё 0,3–0,5 с сети. Дни, которых нет в ответе, догружаются по одному. */
function loadWeek(force = false) {
  if (!state.group) return Promise.resolve();
  const context = scheduleContext();
  const week = Array.from({ length: 7 }, (_, i) => addDays(state.weekStart, i));
  const weekKey = `${context}:${key(state.weekStart)}`;
  if (!force && weekLoading?.key === weekKey) return weekLoading.promise;
  cancelWeek();
  const stale = d => force || state.lessonsByDay[key(d)] === undefined || !!state.scheduleErrors[key(d)] ||
    Date.now() - (state.scheduleUpdatedAt[key(d)] || 0) >= SCHEDULE_FRESH_TTL;
  const today = startOfToday();
  const job = { key: weekKey, context, days: new Set(week.map(key)), controller: new AbortController(), promise: null };
  weekLoading = job;
  job.promise = (async () => {
    const tasks = [];
    if (week.some(stale)) tasks.push(loadRange(week, job));
    // «Сегодня» нужно главной, даже когда открыта другая неделя.
    if (!job.days.has(key(today)) && stale(today)) tasks.push(loadDay(today, force, true));
    await Promise.all(tasks);
  })().finally(() => { if (weekLoading === job) weekLoading = null; });
  return job.promise;
}

async function loadRange(days, job) {
  const { context, controller } = job;
  const group = state.group, institution = state.institution;
  let data = null;
  try {
    data = await api("schedule/range", {
      group, institution, start: ddmmyyyy(days[0]), end: ddmmyyyy(days[days.length - 1]),
    }, controller.signal);
  } catch (e) { /* упадём на загрузку по дням ниже */ }
  if (controller.signal.aborted || scheduleContext() !== context) return;
  const received = data && data.days && typeof data.days === "object" ? data.days : {};
  const unavailable = new Set(Array.isArray(data?.sessionUnavailable) ? data.sessionUnavailable : []);
  const missing = [];
  const now = Date.now();
  let savedDay = false;
  for (const d of days) {
    const date = key(d);
    const serverDate = ddmmyyyy(d);
    if (unavailable.has(serverDate)) {
      state.scheduleErrors[date] = "Расписание сессии временно недоступно.";
      continue;
    }
    const lessons = received[serverDate];
    if (!Array.isArray(lessons)) { missing.push(d); continue; }
    state.lessonsByDay[date] = scheduleEntries(lessons, date);
    state.scheduleUpdatedAt[date] = now;
    delete state.scheduleErrors[date];
    savedDay = true;
  }
  if (savedDay) saveScheduleCache();
  if (missing.length < days.length) {
    renderSchedule(); renderHome();
  }
  // Дни, которых нет в пакетном ответе, — по одному (так же, как было раньше).
  job.days = new Set(missing.map(key));
  let next = 0;
  const worker = async () => {
    while (!controller.signal.aborted && scheduleContext() === context && next < missing.length) {
      await loadDay(missing[next++], true, true);
    }
  };
  await Promise.all([worker(), worker()]);
  if (scheduleWeekBoard && missing.length && weekLoading === job && !controller.signal.aborted) renderSchedule();
}

// ── Личные заметки к парам ─────────────────────────────────────────────────
// Профиль → Настройки → «Заметки к парам». Заметка привязана к одной паре (дата, время,
// предмет, тип), хранится в аккаунте Timora зашифрованной и видна только владельцу.
// «Следующая» и «Через одну» — ближайшие дни, когда снова есть этот предмет того же типа
// (вторая пара того же предмета в тот же день — это то же занятие, её пропускаем).
const NOTE_MAX = 500;
const NOTE_LOOKAHEAD_DAYS = 56;          // ищем следующие пары на 8 недель вперёд (пары раз в две недели тоже найдутся)
const NOTE_TARGET_TITLES = ["Эта пара", "Следующая", "Через одну"];
// list — личные заметки, shared — заметки старосты для группы (если включены «Заметки старосты»).
const notesState = { list: [], shared: [], canShare: false, context: "", loading: null, ranges: new Map() };
const noteSheet = { date: "", lesson: null, note: null, targets: [], choice: 0, busy: false, confirmDelete: false,
  shared: false };

const notesContext = () => JSON.stringify([state.institution, state.group, !!settings.groupNotes]);
const sameText = (a, b) => String(a || "").trim().toLowerCase() === String(b || "").trim().toLowerCase();

function privateNotesOn() {
  return !!settings.notes && !!state.group;
}

function groupNotesOn() {
  return !!settings.groupNotes && !!state.group;
}

function notesOn() {
  return privateNotesOn() || groupNotesOn();
}

/** Что показываем у пар: сначала заметки старосты, потом свои. */
function visibleNotes() {
  return [...(groupNotesOn() ? notesState.shared : []), ...(privateNotesOn() ? notesState.list : [])];
}

/** Писать заметку к паре: свою — если включены личные, для группы — если вы староста. */
function canWriteNotes() {
  return privateNotesOn() || (groupNotesOn() && notesState.canShare);
}

function loadNotes(force = false) {
  if (!notesOn()) return Promise.resolve();
  const context = notesContext();
  if (!force && notesState.context === context) return notesState.loading || Promise.resolve();
  if (notesState.context !== context) { notesState.list = []; notesState.shared = []; notesState.canShare = false; }
  notesState.context = context;
  // Ошибку сети не повторяем сами (иначе перерисовка звала бы загрузку снова и снова):
  // заметки подтянутся при следующем открытии мини-аппа или переключении настройки.
  notesState.loading = api("notes/list", { institution: state.institution, group: state.group, withGroup: !!settings.groupNotes })
    .then(data => {
      if (notesContext() !== context) return;
      notesState.list = Array.isArray(data.notes) ? data.notes : [];
      notesState.shared = Array.isArray(data.groupNotes) ? data.groupNotes : [];
      notesState.canShare = data.canShare === true;
      notesState.groupMember = data.groupMember === true;
      renderSettings();
    })
    .catch(() => {})
    .finally(() => { notesState.loading = null; renderSchedule(); renderHome(); });
  return notesState.loading;
}

/** Заметки дня по парам. Пару перенесли на другое время — найдём её по названию;
 *  пары в этот день больше нет — заметка «без пары», её можно перенести или удалить. */
function notesByLesson(dateKey, lessons) {
  const byLesson = new Map(), orphans = [];
  if (!notesOn()) return { byLesson, orphans };
  for (const note of visibleNotes()) {
    if (note.date !== dateKey) continue;
    const lesson = lessons.find(l => l.start === note.start && sameText(l.name, note.name))
      || lessons.find(l => sameText(l.name, note.name));
    if (!lesson) { orphans.push(note); continue; }
    if (!byLesson.has(lesson)) byLesson.set(lesson, []);
    byLesson.get(lesson).push(note);
  }
  return { byLesson, orphans };
}

function noteBlocks(list, lesson = null, withLesson = false) {
  return list.map(note => {
    const where = withLesson ? `${esc(note.start)} · ${esc(note.name)}: ` : "";
    const moved = lesson && lesson.start !== note.start
      ? `<span class="note-moved">Писали к паре в ${esc(note.start)}, её перенесли</span>` : "";
    if (note.shared) {
      // Заметку старосты правит только староста; остальным — просто текст.
      const tag = notesState.canShare ? "button" : "div";
      return `<${tag}${tag === "button" ? ' type="button"' : ""} class="note-block shared" data-group-note-id="${note.id}">`
        + `<span class="note-author">📌 ${esc(note.author || "Староста")}</span>${where}${esc(note.text)}${moved}</${tag}>`;
    }
    return `<button type="button" class="note-block" data-note-id="${note.id}">📝 ${where}${esc(note.text)}${moved}</button>`;
  }).join("");
}

function lessonNotesHtml(lesson, list, index) {
  if (!notesOn()) return "";
  const add = canWriteNotes()
    ? `<button type="button" class="note-add" data-note-add="${index}">📝 ${list?.some(n => !n.shared) ? "Ещё заметка" : "Заметка"}</button>` : "";
  return (list?.length ? `<div class="lesson-notes">${noteBlocks(list, lesson)}</div>` : "") + add;
}

function orphanNotesHtml(orphans) {
  if (!orphans.length) return "";
  return `<div class="card compact note-orphans">
    <div class="overline">Заметки к парам, которых в этот день уже нет</div>
    <div class="lesson-notes">${noteBlocks(orphans, null, true)}</div>
  </div>`;
}

/** Заметки к паре на главной: только показываем, нажатие открывает правку. */
function homeNotesHtml(lesson) {
  const { byLesson } = notesByLesson(key(startOfToday()), state.lessonsByDay[key(startOfToday())] || []);
  const list = byLesson.get(lesson);
  return list?.length ? `<div class="lesson-notes">${noteBlocks(list, lesson)}</div>` : "";
}

const dayHasNotes = dateKey => notesOn() && visibleNotes().some(note => note.date === dateKey);

function dateOfKey(dateKey) {
  const [y, m, d] = dateKey.split("-").map(Number);
  return new Date(y, m - 1, d);
}

function noteDateLabel(dateKey, start = "") {
  const day = dateOfKey(dateKey).toLocaleDateString(LOCALE, { weekday: "short", day: "2-digit", month: "2-digit" });
  return `${day}${start ? " · " + start : ""}`;
}

/** Расписание на несколько недель после даты: одним запросом, уже загруженные дни — из памяти. */
async function scheduleAfter(dateKey, days) {
  const from = addDays(dateOfKey(dateKey), 1), to = addDays(from, days - 1);
  const cacheKey = `${scheduleContext()}|${dateKey}`;
  if (!notesState.ranges.has(cacheKey)) {
    notesState.ranges.set(cacheKey, api("schedule/range", {
      group: state.group, institution: state.institution, start: ddmmyyyy(from), end: ddmmyyyy(to),
    }).then(data => (data && typeof data.days === "object" && data.days) || {})
      .catch(() => { notesState.ranges.delete(cacheKey); return {}; }));
  }
  const received = await notesState.ranges.get(cacheKey);
  return Array.from({ length: days }, (_, i) => addDays(from, i))
    .map(day => [key(day), received[ddmmyyyy(day)] ?? state.lessonsByDay[key(day)]]);
}

async function nextOccurrences(lesson, dateKey, count) {
  const found = [];
  for (const [day, lessons] of await scheduleAfter(dateKey, NOTE_LOOKAHEAD_DAYS)) {
    const match = Array.isArray(lessons) && lessons.find(l => sameText(l.name, lesson.name) && sameText(l.type, lesson.type));
    if (match) found.push({ date: day, start: match.start, name: match.name, type: match.type || "" });
    if (found.length >= count) break;
  }
  return found;
}

function renderNoteTargets() {
  setHTML(document.getElementById("note-targets"), noteSheet.targets.map((target, i) => {
    const ready = target && target !== "loading";
    const hint = target === "loading" ? "ищем…" : ready ? noteDateLabel(target.date, target.start) : "нет в расписании";
    const on = noteSheet.choice === i;
    return `<button type="button" data-note-target="${i}" role="radio" aria-checked="${on}" class="${on ? "on" : ""}"${
      ready ? "" : " disabled"}>${NOTE_TARGET_TITLES[i]}<small>${esc(hint)}</small></button>`;
  }).join(""));
}

function updateNoteCount() {
  const length = (document.getElementById("note-text")?.value || "").length;
  const counter = document.getElementById("note-count");
  if (counter) counter.textContent = `${length} / ${NOTE_MAX}`;
}

function renderNoteShare() {
  const row = document.getElementById("note-share");
  const canShare = groupNotesOn() && notesState.canShare;
  if (row) {
    row.hidden = !canShare;
    row.classList.toggle("on", noteSheet.shared);
    // Правка: заметку нельзя перевести из личной в групповую и обратно — это разные списки.
    row.classList.toggle("locked", !!noteSheet.note || !privateNotesOn());
    row.setAttribute("aria-checked", String(noteSheet.shared));
  }
  document.getElementById("note-share-switch")?.classList.toggle("on", noteSheet.shared);
  const privacy = document.getElementById("note-private");
  if (privacy) {
    privacy.textContent = noteSheet.shared
      ? "👥 Заметку увидят подтверждённые студенты группы, у которых включены «Заметки старосты»."
      : "🔒 Заметки видите только вы — ни староста, ни одногруппники их не видят.";
  }
}

function openNoteSheet(dateKey, lesson, note = null) {
  const target = { date: dateKey, start: lesson.start, name: lesson.name, type: lesson.type || "" };
  Object.assign(noteSheet, { date: dateKey, lesson, note, choice: 0, busy: false, confirmDelete: false,
    targets: [target, "loading", "loading"],
    shared: note ? !!note.shared : (!privateNotesOn() && groupNotesOn() && notesState.canShare) });
  renderNoteShare();
  document.getElementById("note-heading").textContent = note?.shared ? "Заметка для группы" : note ? "Заметка" : "Новая заметка";
  document.getElementById("note-subtitle").textContent = [lesson.name, lesson.type].filter(Boolean).join(" · ");
  const text = document.getElementById("note-text");
  text.value = note?.text || "";
  updateNoteCount();
  const remove = document.getElementById("note-delete");
  remove.hidden = !note;
  remove.textContent = "Удалить";
  remove.classList.remove("confirm");
  renderNoteTargets();
  document.getElementById("note-sheet").classList.remove("hidden");
  if (!note) setTimeout(() => text.focus?.(), 50);
  const opened = lesson;
  return nextOccurrences(lesson, dateKey, 2).then(found => {
    if (noteSheet.lesson !== opened) return;
    noteSheet.targets = [target, found[0] || null, found[1] || null];
    renderNoteTargets();
  });
}

function closeNoteSheet() {
  document.getElementById("note-sheet")?.classList.add("hidden");
  noteSheet.lesson = null;
}

function openNoteById(id, shared = false) {
  const note = (shared ? notesState.shared : notesState.list).find(n => n.id === id);
  if (!note || (shared && !notesState.canShare)) return;
  const lessons = state.lessonsByDay[note.date] || [];
  const lesson = lessons.find(l => l.start === note.start && sameText(l.name, note.name))
    || lessons.find(l => sameText(l.name, note.name))
    || { start: note.start, name: note.name, type: note.type };
  openNoteSheet(note.date, lesson, note);
}

function sortNotes(list) {
  return list.sort((a, b) => `${a.date} ${a.start}`.localeCompare(`${b.date} ${b.start}`) || a.id - b.id);
}

async function saveNote() {
  if (noteSheet.busy) return;
  const text = (document.getElementById("note-text")?.value || "").trim();
  if (!text) { toast("Напишите текст заметки"); return; }
  const target = noteSheet.targets[noteSheet.choice];
  if (!target || target === "loading") return;
  noteSheet.busy = true;
  const moved = noteSheet.choice > 0;
  const shared = noteSheet.shared;
  try {
    const { note } = await api("notes/save", { id: noteSheet.note?.id || 0, institution: state.institution,
      group: state.group, date: target.date, start: target.start, name: target.name, type: target.type, text,
      shared });
    if (shared) notesState.shared = sortNotes(notesState.shared.filter(n => n.id !== note.id).concat(note));
    else notesState.list = sortNotes(notesState.list.filter(n => n.id !== note.id).concat(note));
    closeNoteSheet();
    haptic("medium");
    toast((shared ? "Заметка для группы сохранена" : "Заметка сохранена")
      + (moved ? ` · ${noteDateLabel(note.date, note.start)}` : ""));
    renderSchedule(); renderHome();
  } catch (e) {
    toast(e.message || "Заметка не сохранилась");
  } finally {
    noteSheet.busy = false;
  }
}

async function deleteNote() {
  const note = noteSheet.note;
  if (!note || noteSheet.busy) return;
  const button = document.getElementById("note-delete");
  if (!noteSheet.confirmDelete) {                 // первое нажатие — переспрашиваем
    noteSheet.confirmDelete = true;
    button.textContent = "Точно удалить?";
    button.classList.add("confirm");
    haptic();
    return;
  }
  noteSheet.busy = true;
  try {
    await api("notes/delete", note.shared
      ? { id: note.id, shared: true, institution: state.institution, group: state.group } : { id: note.id });
  } catch (e) {
    if (e.status !== 404) { toast(e.message || "Не получилось удалить"); noteSheet.busy = false; return; }
  }
  noteSheet.busy = false;
  if (note.shared) notesState.shared = notesState.shared.filter(n => n.id !== note.id);
  else notesState.list = notesState.list.filter(n => n.id !== note.id);
  closeNoteSheet();
  toast("Заметка удалена");
  renderSchedule(); renderHome();
}

function setNotes(on, fromSync = false) {
  settings.notes = on;
  try { localStorage.setItem("timora.notes", on ? "1" : "0"); } catch (e) { /* приватный режим */ }
  if (!fromSync) pushSetting("notes", on);
  renderSettings();
  if (on) loadNotes(true);
  renderSchedule(); renderHome();
}

function setGroupNotes(on, fromSync = false) {
  settings.groupNotes = on;
  try { localStorage.setItem("timora.groupNotes", on ? "1" : "0"); } catch (e) { /* приватный режим */ }
  if (!fromSync) pushSetting("groupNotes", on);
  renderSettings();
  loadNotes(true);
  renderSchedule(); renderHome();
}

document.getElementById("groupnotes-row")?.addEventListener("click", () => {
  haptic();
  setGroupNotes(!settings.groupNotes);
  if (settings.groupNotes) toast("Заметки старосты появятся у пар в расписании");
});
document.getElementById("note-share")?.addEventListener("click", () => {
  if (noteSheet.note || !privateNotesOn()) return;        // см. renderNoteShare
  haptic();
  noteSheet.shared = !noteSheet.shared;
  renderNoteShare();
});

/** Из сессии: заметки уже есть (писали на другом устройстве) — включаем, если человек сам не выключал. */
function applyNotesCount(count) {
  if (count > 0 && safeRead("timora.notes") === null) settings.notes = true;
  renderSettings();
  loadNotes(true);
}

document.getElementById("notes-row")?.addEventListener("click", () => {
  haptic();
  setNotes(!settings.notes);
  if (settings.notes) toast("Готово: у каждой пары в расписании появилась кнопка «Заметка»");
});
document.getElementById("schedule-list")?.addEventListener("click", event => {
  const day = event.target.closest?.("[data-schedule-day]");
  if (day) {
    setWeekBoard(false);
    state.selectedDate = dateOfKey(day.dataset.scheduleDay);
    renderSchedule();
    loadDay(state.selectedDate);
    return;
  }
  const detail = event.target.closest?.("[data-practice-detail]");
  if (detail) {
    const lesson = state.lessonsByDay[key(state.selectedDate)]?.[Number(detail.dataset.practiceDetail)];
    if (lesson) openStudyTool("lesson", key(state.selectedDate), lesson);
    return;
  }
  // «Изменить» у пары, добавленной старостой — открывает редактор на ней.
  const edit = event.target.closest?.("[data-lesson-edit]");
  if (edit) { haptic(); openLessonsSheet(edit.dataset.lessonEdit); return; }
  const location = event.target.closest?.("[data-ngmu-location]");
  if (location) {
    const lesson = state.lessonsByDay[key(state.selectedDate)]?.[Number(location.dataset.ngmuLocation)];
    if (lesson && state.institution === "ngmu" && lesson.note === NGMU_MISSING_CLINICAL_LOCATION && canEditLessons()) {
      haptic();
      openLessonsSheet(0, { id: 0, name: lesson.name, type: lesson.type, teacher: "", room: "",
        start: lesson.start, end: lesson.end, repeat: "once", date: key(state.selectedDate), until: "", locationOnly: true });
    }
    return;
  }
  const add = event.target.closest?.("[data-note-add]");
  if (add) {
    const lessons = state.lessonsByDay[key(state.selectedDate)] || [];
    const lesson = lessons[Number(add.dataset.noteAdd)];
    if (lesson) { haptic(); openNoteSheet(key(state.selectedDate), lesson); }
    return;
  }
  const block = event.target.closest?.("[data-note-id]");
  if (block) { haptic(); openNoteById(Number(block.dataset.noteId)); return; }
  const groupBlock = event.target.closest?.("button[data-group-note-id]");
  if (groupBlock) { haptic(); openNoteById(Number(groupBlock.dataset.groupNoteId), true); }
});
document.getElementById("note-targets")?.addEventListener("click", event => {
  const button = event.target.closest?.("[data-note-target]");
  if (!button || button.disabled) return;
  haptic();
  noteSheet.choice = Number(button.dataset.noteTarget);
  renderNoteTargets();
});
document.getElementById("note-text")?.addEventListener("input", updateNoteCount);
document.getElementById("note-save")?.addEventListener("click", saveNote);
document.getElementById("note-delete")?.addEventListener("click", deleteNote);
document.getElementById("note-cancel")?.addEventListener("click", closeNoteSheet);
document.getElementById("note-sheet")?.addEventListener("click", event => {
  if (event.target.id === "note-sheet") closeNoteSheet();
});
document.getElementById("study-period-filter")?.addEventListener("click", event => {
  const button = event.target.closest?.("[data-filter-kind]");
  if (!button) return;
  haptic();
  const kind = button.dataset.filterKind;
  studyFilter = kind === "all" ? { kind: "all", value: null } : { kind, value: button.dataset.filterValue };
  renderStudy();
  // Выбранный фильтр — в видимую часть ленты, только по горизонтали: страницу не дёргаем.
  const row = document.getElementById("study-period-filter");
  const chosen = row?.querySelector?.(".chip.on");
  if (row && chosen && row.scrollWidth > row.clientWidth) {
    const left = chosen.offsetLeft - row.offsetLeft;
    if (left < row.scrollLeft || left + chosen.offsetWidth > row.scrollLeft + row.clientWidth) {
      row.scrollTo?.({ left: Math.max(0, left - 18), behavior: "smooth" });
    }
  }
});

// ── Учёба ──────────────────────────────────────────────────────────────────

function examDateKey(exam) {
  const day = String(exam.date || "");
  return /^\d{2}\.\d{2}\.\d{4}$/.test(day) ? day.split(".").reverse().join("-") : "";
}

function upcomingExams() {
  const today = key(startOfToday());
  return state.exams.filter(e => examDateKey(e) ? examDateKey(e) >= today : e.status !== "past");
}

function examCard(exam) {
  const type = exam.type || (exam.kind === "preexam" ? "Предэкзаменационная консультация" : "Экзамен");
  const when = [exam.date, exam.time && (exam.end ? `${exam.time}–${exam.end}` : exam.time)].filter(Boolean).join(" · ");
  const details = [exam.room && "ауд. " + exam.room, exam.teacher].filter(Boolean).join(" · ");
  return `<article class="card compact session-exam-card">
    <div class="retake-when">${esc(when || "Дата уточняется")}</div>
    <div class="strong"><span data-tr="s">${esc(exam.discipline)}</span>${lessonStatusHtml({ status: exam.changeStatus })}</div>
    <div class="muted" data-tr="s">${esc(type)}</div>
    ${details ? `<div class="tertiary retake-details">${esc(details)}</div>` : ""}
  </article>`;
}

function renderSessionExams() {
  const section = document.getElementById("session-exams-block");
  if (!section) return;
  section.hidden = state.institution !== "sibsutis" || !state.group;
  if (section.hidden) { setHTML(section, ""); return; }
  const upcoming = upcomingExams();
  const upcomingSet = new Set(upcoming);
  const past = state.exams.filter(e => !upcomingSet.has(e)).reverse();
  const retry = examsLoadError ? `<div class="muted retakes-empty">${esc(examsLoadError)}
    <button type="button" class="secondary" data-refresh-exams>Обновить</button></div>` : "";
  const summary = upcoming.length ? `<div class="retakes-list">${upcoming.map(examCard).join("")}</div>`
    : examsLoadError ? "" : !examsFetchedAt ? skeleton(1)
      : '<div class="muted retakes-empty">Предстоящих экзаменов и консультаций пока нет.</div>';
  setHTML(section, `<h2 class="section">Экзамены и консультации</h2>${retry}${summary}
    ${past.length ? `<details class="session-past"><summary>Прошедшие · ${past.length}</summary><div class="retakes-list">${past.map(examCard).join("")}</div></details>` : ""}`);
}
document.getElementById("session-exams-block")?.addEventListener("click", event => {
  if (event.target.closest?.("[data-refresh-exams]")) loadExams(true);
});

// СибГУТИ ставит по трёхбалльной шкале (0/1/2, где 2 — «отлично»), но старые
// ведомости и часть дисциплин — по пятибалльной. Шкалу берём из набора оценок:
// если хоть одна выше 2, значит пятибалльная (иначе «2» из СибГУТИ, отлично,
// прочиталась бы как «неуд» пятибалльной).
function rawGradeNumber(g) {
  const raw = String(g.value || "").trim().replace(",", ".");
  if (!raw) return null;
  const n = Number(raw);
  return Number.isNaN(n) ? null : n;
}

function detectGradeScaleMax(grades) {
  // В СибГУТИ шкала 0–2 всегда: одна случайная «3» не должна превращать «2 — отлично» в неуд.
  if (!state.institution || state.institution === "sibsutis") return 2;
  if (state.institution === "ngmu") return 5;
  const numbers = grades.map(rawGradeNumber).filter(v => v !== null && v >= 0 && v <= 5);
  return numbers.some(n => n > 2) ? 5 : 2;
}

// Зачёты, незачёты, пересдачи и неявки — это отметки, а не число.
function isGradeMark(raw) {
  const text = raw.toLowerCase().replace(/ё/g, "е");
  return text.includes("зач") || text.includes("пересд") || text.includes("неявк") || text.includes("не явил");
}

// Признак провала в тексте отметки: незачёт, неявка (и «н/я»), «не допущен», «не сдал». Это долг,
// а не балл — в среднее не входит. Пересдача — отдельно: сама по себе она тоже не балл (см. gradeValue),
// но «зачтено (пересдача)» — сданный зачёт.
function isFailMark(raw) {
  const text = String(raw || "").toLowerCase().trim().replace(/ё/g, "е");
  return /не\s*зач|неявк|не\s*явил|н\/я|не\s*(сдал|сдан|принят|допущ)/.test(text);
}

// Зачёт — положительная отметка: начинается словом «зач» («зачёт», «зачтено», «зач.», «зачт.») и без
// признаков провала. «Неявка на зачёт», «пересдача зачёта», «зачёт не сдан» — не зачёт.
// Та же проверка — в iOS (GradeMark.detect).
function isPassMark(raw) {
  const text = String(raw || "").toLowerCase().trim().replace(/ё/g, "е");
  return /^[^а-яa-z]*зач/.test(text) && !isFailMark(text);
}

function gradeValue(g, scaleMax) {
  const value = String(g.value || "").trim();
  if (!value) return null;
  // Зачёт — сдано: в среднем это высший балл выявленной шкалы (5 из 5, в СибГУТИ — 2 из 2),
  // поэтому зачёты поднимают средний балл, а не выпадают из него. Зачёт с оценкой («4»,
  // «хорошо») распознаётся ниже — числом или словом — и сохраняет свою оценку.
  if (isPassMark(value)) return scaleMax;
  // Незачёт, пересдача, неявка — долг, а не балл.
  if (isGradeMark(value)) return null;
  const raw = rawGradeNumber(g);
  if (raw !== null) return raw <= scaleMax ? raw : null;
  const low = value.toLowerCase();
  if (scaleMax === 2) {
    if (low.startsWith("отл")) return 2;
    if (low.startsWith("хор") || low.startsWith("удов")) return 1;
    if (low.startsWith("неуд")) return 0;
  } else {
    if (low.startsWith("отл")) return 5;
    if (low.startsWith("хор")) return 4;
    if (low.startsWith("удов")) return 3;
    if (low.startsWith("неуд")) return 2;
  }
  return null;
}

// «Контрольная точка» — промежуточный балл в течение семестра. Если по предмету
// уже есть итоговая оценка (экзамен/зачёт), точки в средний балл входить не должны.
// «Контрольный срок N» (КС) — то же самое: ноль за него не долг, а «пока не сдано». Так же — рубежный и текущий
// контроль. Та же проверка — в Android (GradeRules.isCheckpointType) и iOS (Grade.isCheckpointType).
function isCheckpointGrade(g) {
  const t = String(g.controlType || "").toLowerCase().replace(/ё/g, "е").trim();
  if (t.includes("контрольн") && (t.includes("точ") || t.includes("срок"))) return true;
  if (t.includes("рубежн") || t.includes("текущ")) return true;
  return /^(кт|кс)\s*\d*$|(^|\s)(кт|кс)\s*\d+/.test(t);
}

function groupGradesByDiscipline(grades) {
  const grouped = {};
  grades.forEach(g => { (grouped[g.discipline] ||= []).push(g); });
  return grouped;
}

// Итоговые баллы предмета для среднего: если есть хоть одна не-точка — считаем
// только по ним, иначе берём все (это и есть точки).
function effectiveGrades(items) {
  const finals = items.filter(g => !isCheckpointGrade(g));
  return finals.length ? finals : items;
}

function subjectAverages(grades, scaleMax) {
  const grouped = groupGradesByDiscipline(grades);
  return Object.entries(grouped).map(([name, items]) => {
    const values = effectiveGrades(items).map(g => gradeValue(g, scaleMax)).filter(v => v !== null);
    return { name, items, values, average: values.length ? values.reduce((a, b) => a + b, 0) / values.length : null };
  });
}

function averageGrade(grades = state.grades) {
  const scaleMax = detectGradeScaleMax(state.grades);
  const values = subjectAverages(grades, scaleMax).flatMap(s => s.values);
  if (!values.length) return null;
  return values.reduce((a, b) => a + b, 0) / values.length;
}

// Периоды контроля ЭИОС («1 семестр 2025/2026» и т. п.) — для фильтра по семестрам.
function gradePeriods() {
  const periods = new Set(
    state.grades.filter(g => !g.isPrivate && g.sourceTitle && g.sourceTitle !== "ЭИОС").map(g => g.sourceTitle)
  );
  // Сначала новые учебные годы, внутри года — старший семестр первым.
  return [...periods].sort((a, b) => (academicYear(b) || "").localeCompare(academicYear(a) || "")
    || b.localeCompare(a, "ru", { numeric: true }));
}

// Учебный год из подписи периода, если ЭИОС его туда пишет («2025/2026», «2025-2026»).
function academicYear(period) {
  const m = String(period || "").match(/20\d{2}([-/]20\d{2})?/);
  return m ? m[0].replace("-", "/") : null;
}

function gradeYears() {
  return [...new Set(gradePeriods().map(academicYear).filter(Boolean))].sort((a, b) => b.localeCompare(a));
}

let studyFilter = { kind: "all", value: null };

function gradesForFilter(filter) {
  if (filter.kind === "period") return state.grades.filter(g => g.sourceTitle === filter.value);
  if (filter.kind === "year") return state.grades.filter(g => academicYear(g.sourceTitle) === filter.value);
  return state.grades;
}

function renderStudy() {
  renderTeachersRow();
  const examPreview = document.getElementById("study-exam-preview");
  const showExams = state.institution === "sibsutis" && !!state.group;
  examPreview.hidden = !showExams;
  if (showExams) {
    const exams = upcomingExams();
    const retakesCount = document.getElementById("retakes-count");
    if (retakesCount) retakesCount.textContent = exams.length ? String(exams.length) : "";
    const preview = exams.length ? exams.slice(0, 3).map(examCard).join("")
      : examsLoadError ? stateCard("🎯", examsLoadError, "Повторить загрузку можно в разделе «Пересдачи и экзамены».")
      : !examsFetchedAt ? skeleton(1)
        : stateCard("🎯", "Событий сессии нет", "Экзамены и консультации появятся здесь после публикации вузом.");
    setHTML(document.getElementById("study-exams"), preview);
  }
  // У вузов без подключённого ЭИОС оценок взять неоткуда: вместо пустых нулей
  // показываем, что раздел появится позже, и прячем форму входа в ЭИОС.
  const soon = document.getElementById("study-soon");
  const eiosReady = institutionHas("grades");
  if (soon) {
    soon.innerHTML = eiosReady ? "" : stateCard(
      "🕓",
      "Учёба будет доступна скоро",
      `Для ${currentInstitution()?.short || "вашего вуза"} уже работает расписание. Оценки, сессия и справки появятся в одном из ближайших обновлений.`
    );
  }
  // Все блоки, требующие ЭИОС, помечены в разметке — прячем их одним проходом,
  // включая заголовки: иначе на экране остаются пустые подписи.
  document.querySelectorAll("[data-eios-only]").forEach(el => el.toggleAttribute("hidden", !eiosReady));
  if (!eiosReady) return;

  const filteredGrades = gradesForFilter(studyFilter);
  // Спокойная подпись строки «ЭИОС»: сбой сервера вуза — не «отключено», а «не отвечает»;
  // если при этом показаны сохранённые оценки, говорим и об этом.
  const savedShown = state.grades.some(g => g.status === "cached");
  const eiosNote = document.getElementById("gradesauth-note");
  if (eiosNote) {
    eiosNote.textContent = !state.eios?.connected ? (gradesError?.kind === "auth" ? "нужен пароль" : "")
      : gradesError?.kind === "unavailable" || gradesError?.kind === "network"
        ? `не отвечает${savedShown ? " · сохранённые оценки" : ""}`
        : "подключён";
  }
  renderAverageCard();
  renderGradesScreen(filteredGrades);

  const eios = document.getElementById("eios-block");
  // Спокойное объяснение последней неудачи — прямо в карточке ЭИОС, там же кнопка повтора.
  const failureLine = gradesError?.text
    ? `<div class="muted" style="margin-top:8.5px">${esc(gradesError.text)}${savedShown ? " Показаны сохранённые оценки." : ""}</div>`
    : "";
  if (state.eios?.connected && !state.eios.editing) {
    const note = state.eios.saved
      ? "Пароль сохранён — оценки обновляются без ввода"
      : "Пароль не сохранён — для обновления введите его ещё раз и отметьте «Запомнить пароль».";
    eios.innerHTML = `<div class="card compact"><div class="strong">ЭИОС подключён · ${esc(state.eios.login || "")}</div><div class="muted">${esc(note)}</div>${failureLine}<div class="row" style="margin-top:10.5px"><button class="secondary small" id="eios-refresh">Обновить оценки</button><button class="danger small" id="eios-forget">Забыть</button></div></div>`;
    document.getElementById("eios-refresh").addEventListener("click", refreshGrades);
    document.getElementById("eios-forget").addEventListener("click", forgetGrades);
  } else {
    const draftLogin = document.getElementById("eios-login")?.value || state.eios?.login || "";
    const draftPassword = document.getElementById("eios-pass")?.value || "";
    const draftRemember = document.getElementById("eios-remember")?.checked !== false;
    eios.innerHTML = `
      <div class="card compact">
        <div class="strong">Оценки из ЭИОС</div>
        <div class="muted" style="margin:5px 0 10.5px">Логин и пароль как на сайте вуза.</div>
        ${failureLine}
        <label class="field" for="eios-login">Логин</label>
        <input id="eios-login" autocomplete="username" placeholder="Логин ЭИОС">
        <label class="field" for="eios-pass" style="margin-top:9px">Пароль</label>
        <input id="eios-pass" type="password" autocomplete="current-password" placeholder="••••••••">
        <label class="remember-row" for="eios-remember">
          <input id="eios-remember" type="checkbox">
          <span><span class="strong">Запомнить пароль</span><span class="tertiary">Оценки будут обновляться без ввода. Пароль хранится на сервере Timora в зашифрованном виде; удалить его — кнопка «Забыть».</span></span>
        </label>
        <button id="eios-load" style="margin-top:12.5px">Загрузить оценки</button>
      </div>`;
    document.getElementById("eios-login").value = draftLogin;
    document.getElementById("eios-pass").value = draftPassword;
    document.getElementById("eios-remember").checked = draftRemember;
    const button = document.getElementById("eios-load");
    button.disabled = state.gradesLoading;
    button.textContent = state.gradesLoading ? "Загружаем…" : "Загрузить оценки";
    button.addEventListener("click", () => loadGrades(false));
    document.getElementById("eios-login").addEventListener("input", event => {
      if (gradesRequest && !gradesRequest.useSaved && event.target.value.trim() !== gradesRequest.login) cancelGrades();
    });
    document.getElementById("eios-pass").addEventListener("keydown", event => {
      if (event.key === "Enter") loadGrades(false);
    });
  }

}

/** Зоны шкалы среднего балла, как в приложении для iOS: у СибГУТИ (0–2) свои границы. */
function gradeZones() {
  return state.institution === "sibsutis" || !state.institution
    ? { low: 1.25 / 2, good: 1.7 / 2, excellent: 1.95 / 2 }
    : { low: 0.6, good: 0.8, excellent: 0.95 };
}

/** Крупная карточка среднего балла: число, уровень, шкала с маркером и плашки «N оценок · M предметов». Нажатие — «Оценки». */
function renderAverageCard() {
  const max = detectGradeScaleMax(state.grades);
  const avg = averageGrade(state.grades);
  document.getElementById("study-average").textContent = avg !== null ? avg.toFixed(2) : "—";
  document.getElementById("study-average-note").textContent = avg !== null ? `из ${max}` : "нет данных";
  const level = document.getElementById("study-level");
  const bar = document.getElementById("study-level-bar");
  const pills = document.getElementById("study-avg-pills");
  if (avg === null) { level.hidden = true; bar.hidden = true; pills.innerHTML = ""; return; }
  const zones = gradeZones(), ratio = avg / Math.max(max, 0.01);
  const kind = ratio < zones.low ? "low" : ratio < zones.good ? "mid" : "high";
  level.hidden = false;
  level.className = `level-pill ${kind}`;
  level.textContent = ratio < zones.low ? "Низкий" : ratio < zones.good ? "Средний" : ratio < zones.excellent ? "Хороший" : "Отличный";
  bar.hidden = false;
  const grow = (id, value) => { const node = document.getElementById(id); if (node) node.style.flexGrow = value; };
  grow("study-zone-low", zones.low); grow("study-zone-mid", zones.good - zones.low); grow("study-zone-high", 1 - zones.good);
  const dot = document.getElementById("study-level-dot");
  dot.className = kind;
  dot.style.left = `${Math.min(1, Math.max(0, ratio)) * 100}%`;
  const subjects = subjectAverages(state.grades, max).filter(s => s.values.length).length;
  pills.innerHTML = `<span>${state.grades.length} ${plural(state.grades.length, "оценка", "оценки", "оценок")}</span>`
    + `<span>${subjects} ${plural(subjects, "предмет", "предмета", "предметов")}</span>`;
}

/** Экран «Оценки»: период сверху, предметы с оценками. Открывается по карточке среднего балла. */
function renderGradesScreen(filtered) {
  renderStudyPeriodFilter();
  const max = detectGradeScaleMax(state.grades);
  const avg = averageGrade(filtered);
  const subjects = subjectAverages(filtered, max);
  const sub = document.getElementById("grades-subtitle");
  if (sub) {
    const average = avg !== null ? `Средний балл ${avg.toFixed(2)} из ${max}` : "Оценок пока нет";
    sub.textContent = state.grades.some(g => g.status === "cached") ? `${average} · Сохранённые оценки` : average;
  }
  const list = document.getElementById("study-subjects");
  if (!list) return;
  list.innerHTML = subjects.length
    ? subjects.map(s => {
        const a = s.average !== null ? s.average.toFixed(1) : "—";
        return `<div class="card compact row between">
          <div class="grow"><div class="strong" data-tr="s">${esc(s.name)}</div><div class="muted">${s.items.length} ${plural(s.items.length, "оценка", "оценки", "оценок")}</div></div>
          <div style="font-size:19.5px;font-weight:700">${a}</div>
        </div>`;
      }).join("")
    : stateCard("📖", studyFilter.kind === "all" ? "Предметов пока нет" : "За этот период пусто",
        studyFilter.kind === "all" ? "Загрузите оценки из ЭИОС на экране «Учёба»." : "Попробуйте другой период.");
}

// Оценок ещё нет — карточка ведёт к входу в ЭИОС, иначе — к оценкам по предметам.
document.getElementById("study-avg-card")?.addEventListener("click", () => { haptic(); showTab(state.grades.length ? "grades" : "gradesauth"); });
document.getElementById("retakes-row")?.addEventListener("click", () => { haptic(); showTab("retakes"); });
document.getElementById("gradesauth-row")?.addEventListener("click", () => { haptic(); showTab("gradesauth"); });
document.getElementById("retakes-back")?.addEventListener("click", () => { haptic(); showTab("study"); });
document.getElementById("gradesauth-back")?.addEventListener("click", () => { haptic(); showTab("study"); });
NESTED_SCREENS.retakes = { parent: "study", back: () => showTab("study") };
NESTED_SCREENS.gradesauth = { parent: "study", back: () => showTab("study") };
document.getElementById("grades-back")?.addEventListener("click", () => { haptic(); showTab("study"); });
NESTED_SCREENS.grades = { parent: "study", back: () => showTab("study") };

function renderStudyPeriodFilter() {
  const el = document.getElementById("study-period-filter");
  if (!el) return;
  const periods = gradePeriods();
  if (!periods.length) { el.innerHTML = ""; el.hidden = true; return; }
  el.hidden = false;
  const years = gradeYears();
  const chip = (label, kind, value) => {
    const active = kind === "all" ? studyFilter.kind === "all" : studyFilter.kind === kind && studyFilter.value === value;
    return `<button type="button" class="chip${active ? " on" : ""}" data-filter-kind="${kind}" data-filter-value="${esc(value ?? "")}">${esc(label)}</button>`;
  };
  el.innerHTML = [chip("Всё время", "all", null), ...years.map(y => chip(y, "year", y)), ...periods.map(p => chip(p, "period", p))].join("");
}

let gradesRequest = null;

// Последняя неудача ЭИОС (оценки): видна на «Учёбе», пока студент не повторит загрузку.
let gradesError = null;

/** Что сказать студенту о неудаче оценок: по машинному коду ответа (EIOS-BE), без разбора текста.
 *  401 без кода — старый сервер: считаем неверным паролем, сервер и сам так отвечает. */
function gradesFailure(error) {
  const code = error?.code || (error?.status === 401 ? "eios_auth" : "");
  if (code === "eios_auth") return { kind: "auth", text: error.message || "Неверный логин или пароль ЭИОС." };
  if (code === "eios_throttled") return { kind: "throttled", text: error.message };
  // ЭИОС не отвечает — это не «неверный пароль»: подключение остаётся, показываем сохранённые оценки.
  if (code === "eios_unavailable") return { kind: "unavailable", text: "ЭИОС сейчас не отвечает. Попробуйте позже" };
  // Вуз закрыл мобильный API — оценки работают тихо, никаких ошибок и «войдите заново».
  if (code === "eios_mobile_api_closed" || code === "eios_no_access") return { kind: "noaccess", text: "" };
  if (error?.status) return { kind: "unavailable", text: "Не удалось получить оценки. Попробуйте ещё раз." };
  return { kind: "network", text: "Нет связи с сервером Timora. Проверьте интернет и попробуйте ещё раз." };
}

function cancelGrades() {
  const request = gradesRequest;
  gradesRequest = null;
  state.gradesLoading = false;
  if (request?.button) { request.button.disabled = false; request.button.textContent = "Загрузить оценки"; }
  request?.controller.abort();
}

async function loadGrades(useSaved = false, silent = false) {
  if (state.gradesLoading) return;
  useSaved = useSaved === true;
  silent = silent === true;
  const login = useSaved ? (state.eios?.login || "") : (document.getElementById("eios-login")?.value || "").trim();
  const password = useSaved ? "" : (document.getElementById("eios-pass")?.value || "");
  // Галочка «Запомнить пароль» стоит по умолчанию: вводить пароль при каждом обновлении неудобно.
  const remember = !useSaved && document.getElementById("eios-remember")?.checked !== false;
  if (!useSaved && (!login || !password)) { toast("Заполните логин и пароль"); return; }
  const button = document.getElementById("eios-load");
  const request = { institution: state.institution, login, useSaved, button,
    accountLogin: state.eios?.login || "", controller: new AbortController() };
  gradesRequest = request;
  const current = () => gradesRequest === request && !request.controller.signal.aborted &&
    state.institution === request.institution && (state.eios?.login || "") === request.accountLogin;
  let completed = false;
  state.gradesLoading = true;
  if (button) { button.disabled = true; button.textContent = "Загружаем…"; }
  try {
    const data = await api("grades", { login, password, institution: request.institution, remember, force: !silent }, request.controller.signal);
    if (!current()) return;
    if (!Array.isArray(data.grades)) throw new Error("Сервер вернул неполные данные оценок.");
    completed = true;
    gradesError = null;
    state.grades = data.grades;
    state.eios = { login, institution: request.institution, connected: true,
      saved: useSaved || data.saved === true || (state.eios?.login === login && !!state.eios.saved) };
    const passwordInput = document.getElementById("eios-pass");
    if (passwordInput) passwordInput.value = "";
    if (!silent) toast(state.grades.some(g => g.status === "cached") ? "Показаны сохранённые оценки"
      : state.grades.length ? "Оценки загружены" : "ЭИОС не вернул оценок");
  } catch (e) {
    if (!current()) return;
    completed = true;
    const failure = gradesFailure(e);
    gradesError = failure;
    // Тихая загрузка при старте молчала совсем: студент видел «подключён» без оценок и без объяснения.
    // Вслух говорим только о том, что студент исправляет сам (пароль), остальное спокойно ждёт на карточке.
    if (failure.text && (!silent || failure.kind === "auth")) toast(failure.text);
    // Неверный пароль: ЭИОС честно отключаем и возвращаем форму с тем же логином.
    if (failure.kind === "auth") {
      state.eios = { ...(state.eios || {}), login: state.eios?.login || login,
        institution: request.institution, connected: false, editing: true, saved: !!state.eios?.saved };
    }
  } finally {
    // A response from before A → B → A cannot release a newer request's form.
    if (gradesRequest === request) {
      gradesRequest = null;
      state.gradesLoading = false;
      if (completed && button) { button.disabled = false; button.textContent = "Загрузить оценки"; }
    }
  }
  renderStudy(); renderHome(); renderAuthBlock();
}

function refreshGrades() {
  if (state.eios?.saved) {
    // Запрос — до перехода на вкладку: иначе «Учёба» запустила бы свою тихую загрузку раньше кнопки.
    const loading = loadGrades(true);
    showTab("study");
    return loading;
  }
  showTab("study");
  if (state.eios) state.eios.editing = true;
  renderStudy();
  document.getElementById("eios-login")?.focus();
}

async function forgetGrades() {
  if (state.gradesLoading) return;
  try {
    if (state.eios?.saved) await api("profile", { forgetEiosPassword: true });
    state.eios = null;
    gradesError = null;
    state.grades = [];
    renderStudy(); renderHome(); renderAuthBlock();
    toast("Оценки очищены, сохранённый пароль удалён");
  } catch (e) {
    toast("Не удалось удалить сохранённый пароль. Попробуйте ещё раз.");
  }
}

let examsLoading = null;
const EXAMS_CACHE_KEY = "timora.exams.v2";
const EXAMS_FRESH_TTL = 15 * 60 * 1000;
let examsFetchedAt = 0;
let examsLoadError = "";

/** Экзамены из прошлого открытия — чтобы карточки главной не «доезжали» после загрузки. */
function loadExamsCache() {
  const cached = readJSON(EXAMS_CACHE_KEY, null);
  if (!cached || cached.group !== state.group || cached.institution !== state.institution || !Array.isArray(cached.exams)) return;
  state.exams = cached.exams;
  examsFetchedAt = Number(cached.at) || 0;
}

function loadExams(force = false) {
  if (!state.group || state.institution !== "sibsutis") return;
  const group = state.group, institution = state.institution, context = scheduleContext();
  if (examsLoading?.context === context) return examsLoading.promise;
  if (!force && examsFetchedAt && Date.now() - examsFetchedAt < EXAMS_FRESH_TTL) return Promise.resolve();
  examsLoading?.controller.abort();
  const request = { context, controller: new AbortController(), promise: null };
  examsLoading = request;
  examsLoadError = "";
  renderSessionExams();
  request.promise = (async () => {
    try {
      const data = await api("exams", { group, institution, history: true }, request.controller.signal);
      if (scheduleContext() !== context || request.controller.signal.aborted) return;
      if (!Array.isArray(data.exams)) throw new Error("Не удалось обновить экзамены.");
      state.exams = data.exams.slice().sort((a, b) =>
        `${examDateKey(a)} ${a.time || ""}`.localeCompare(`${examDateKey(b)} ${b.time || ""}`));
      examsFetchedAt = Date.now();
      try {
        localStorage.setItem(EXAMS_CACHE_KEY, JSON.stringify({ group, institution, at: examsFetchedAt, exams: state.exams }));
      } catch (e) { /* не критично */ }
    } catch (e) {
      if (scheduleContext() !== context || request.controller.signal.aborted) return;
      examsLoadError = "Не удалось обновить экзамены.";
    }
    renderStudy(); renderSessionExams();
  })().finally(() => { if (examsLoading === request) examsLoading = null; });
  return request.promise;
}

// ── Профиль: группа, привязка, карта ───────────────────────────────────────

// Один блок «Аккаунты»: мессенджер, через который открыт мини-апп, ВКонтакте
// (привязывается из Telegram) и ЭИОС. Раньше вход и привязка шли тремя
// разделами и повторяли друг друга.
const ACCOUNT_ICON = {
  telegram: '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M21.4 4.3 18.3 19c-.2 1-.8 1.3-1.7.8l-4.6-3.4-2.2 2.1c-.3.3-.5.5-1 .5l.3-4.8 8.8-7.9c.4-.3-.1-.5-.6-.2L6.4 13 1.8 11.6c-1-.3-1-1 .2-1.5L20.1 3c.8-.3 1.6.2 1.3 1.3z"/></svg>',
  vk: '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M12.8 17.5C6.9 17.5 3.5 13.5 3.4 6.8h3c.1 4.9 2.3 7 4 7.4V6.8H13v4.2c1.7-.2 3.4-2.1 4-4.2h2.8c-.5 2.6-2.4 4.5-3.8 5.3 1.4.6 3.6 2.4 4.4 5.4h-3.1c-.7-2.1-2.3-3.7-4.3-3.9v3.9h-.2z"/></svg>',
  eios: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 9.5 12 5l9 4.5-9 4.5z"/><path d="M7 11.5V16c0 1.1 2.2 2.5 5 2.5s5-1.4 5-2.5v-4.5"/></svg>',
  app: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="6.5" y="2.5" width="11" height="19" rx="2.5"/><path d="M10.5 18.5h3"/></svg>',
};

function accountRow({ icon, title, note, badge = "", ok = false, body = "" }) {
  return `<div class="acc-row">
    <div class="acc-head">
      <div class="acc-icon acc-${icon}">${ACCOUNT_ICON[icon] || ""}</div>
      <div class="grow"><div class="strong">${esc(title)}</div><div class="muted">${note}</div></div>
      ${badge ? `<span class="badge ${ok ? "ok" : ""}">${esc(badge)}</span>` : ""}
    </div>${body ? `<div class="acc-body">${body}</div>` : ""}
  </div>`;
}

/** Вход в приложение Timora на телефоне: группа, заметки, настройки и фото общие. */
function appRow() {
  if (!state.connected?.app) return "";
  return accountRow({ icon: "app", title: "Приложение Timora", note: "Группа, заметки, настройки и фото — общие с приложением",
    badge: "Подключено", ok: true });
}

function messengerRow() {
  const network = IS_VK ? "ВКонтакте" : "Telegram";
  const target = IS_VK ? "сообщество Timora" : "канал Timora";
  const link = state.link;
  const icon = IS_VK ? "vk" : "telegram";
  if (!link) return accountRow({ icon, title: network, note: "Подключаем…" });
  const who = esc(link.username ? "@" + link.username : (link.name || "Вход подтверждён этим аккаунтом"));
  const unlinkButton = `<button class="danger" id="unlink">Удалить привязку</button>`;
  switch (link.state) {
    case "linked":
      return accountRow({ icon, title: network, note: who, badge: "Активно", ok: true, body: unlinkButton });
    case "awaitingSubscription":
      return accountRow({ icon, title: network, note: `Без подписки на ${esc(target)} привязка не активируется`, badge: "Ожидает",
        body: `<button id="subscribe">Подписаться</button><button class="secondary" id="recheck" style="margin-top:7.5px">Я подписался — проверить</button>` });
    case "checkingSubscription":
      // Личность уже подтверждена подписью мессенджера — идёт только проверка подписки.
      clearTimeout(linkRecheckTimer);
      linkRecheckTimer = setTimeout(recheckSubscription, 2500);
      return accountRow({ icon, title: network, note: `Проверяем подписку на ${esc(target)}…`, badge: "Активно", ok: true });
    case "unverifiable":
      return accountRow({ icon, title: network, note: esc(link.detail || "Подписку проверить не удалось"), badge: "Активно", ok: true });
    default:
      return accountRow({ icon, title: network, note: "Привязка недоступна — откройте мини-апп ещё раз", badge: "Ошибка",
        body: `<button class="secondary" id="relink">Обновить</button>` });
  }
}

function vkRow() {
  if (vkLink.linked) return accountRow({ icon: "vk", title: "ВКонтакте", note: "Аккаунт связан с этим профилем", badge: "Активно", ok: true });
  if (!vkLink.code) {
    return accountRow({ icon: "vk", title: "ВКонтакте", note: "Получите код и отправьте его боту сообщества",
      badge: "Не подключён", body: `<button class="secondary" id="vk-start">${vkLink.loading ? "Получаем код…" : "Подключить ВКонтакте"}</button>` });
  }
  return accountRow({ icon: "vk", title: "ВКонтакте", note: "Отправьте код в чат сообщества, затем нажмите «Проверить»", badge: "Ожидает",
    body: `<div class="acc-code">${esc(vkLink.code)}</div>
      <button id="vk-open">Открыть бота ВКонтакте</button>
      <button class="secondary" id="vk-check" style="margin-top:7.5px">Проверить привязку</button>` });
}

// Во ВКонтакте можно войти через Telegram: после подтверждения в боте оба аккаунта
// указывают на один профиль — группа, ЭИОС и настройки становятся общими.
const tgLink = { code: "", deepLink: "", channelUrl: "", loading: false, checking: false, linked: false, username: "", state: "" };

function tgRow() {
  if (tgLink.linked) {
    return accountRow({ icon: "telegram", title: "Telegram",
      note: esc(tgLink.username ? `@${tgLink.username} · аккаунты объединены` : "Аккаунты объединены"), badge: "Активно", ok: true });
  }
  if (tgLink.state === "awaitingSubscription") {
    return accountRow({ icon: "telegram", title: "Telegram", note: "Остался шаг: подпишитесь на канал Timora", badge: "Ожидает",
      body: `<button id="tg-subscribe">Подписаться на канал</button><button class="secondary" id="tg-check" style="margin-top:7.5px">${tgLink.checking ? "Проверяем…" : "Я подписался — проверить"}</button>` });
  }
  if (!tgLink.code) {
    return accountRow({ icon: "telegram", title: "Telegram", note: "Войдите через Telegram — профиль станет общим с мини-аппом там",
      badge: "Не подключён", body: `<button class="secondary" id="tg-start">${tgLink.loading ? "Открываем бота…" : "Войти через Telegram"}</button>` });
  }
  return accountRow({ icon: "telegram", title: "Telegram", note: "В боте Timora нажмите «Запустить», затем вернитесь сюда", badge: "Ожидает",
    body: `<button id="tg-open">Открыть бота в Telegram</button><button class="secondary" id="tg-check" style="margin-top:7.5px">${tgLink.checking ? "Проверяем…" : "Я подтвердил — проверить"}</button>` });
}

async function tgLinkStart() {
  if (tgLink.loading) return;
  tgLink.loading = true; renderAuthBlock();
  try {
    const data = await api("tg/link", {});
    tgLink.code = data.code || "";
    tgLink.deepLink = data.deepLink || "";
    tgLink.channelUrl = data.channelUrl || "";
    if (tgLink.deepLink) openExternal(tgLink.deepLink);
  } catch (e) {
    toast(e.message || "Не удалось открыть бота Telegram");
  }
  tgLink.loading = false; renderAuthBlock();
}

async function tgLinkCheck(quiet = false) {
  if (tgLink.checking) return;
  tgLink.checking = true; if (!quiet) renderAuthBlock();
  try {
    const status = await api("tg/status", {});
    tgLink.linked = !!status.linked;
    tgLink.state = status.state || "";
    tgLink.username = status.username || "";
    tgLink.channelUrl = status.channelUrl || tgLink.channelUrl;
    if (tgLink.linked) {
      if (!quiet) toast("Telegram подключён — профили объединены");
      tgLink.code = "";
      refreshSession();                // подтянуть общий профиль: группу, ЭИОС, имя
    } else if (!quiet) {
      toast(tgLink.state === "awaitingSubscription" ? "Подпишитесь на канал Timora, чтобы завершить вход" : "Пока не подтверждено — нажмите «Запустить» в боте");
    }
  } catch (e) {
    if (!quiet) toast(e.message || "Не удалось проверить привязку");
  }
  tgLink.checking = false; renderAuthBlock();
}

let tgStatusChecked = false;
function ensureTGStatus() {
  if (!IS_VK || tgStatusChecked || !state.link) return;
  tgStatusChecked = true;
  tgLinkCheck(true);
}

function eiosRow() {
  const connected = !!state.eios?.connected;
  return accountRow({ icon: "eios", title: "ЭИОС", note: connected ? "Оценки загружены" : "Логин и пароль от сайта вуза",
    badge: connected ? "Подключён" : "Не подключён", ok: connected,
    body: `<button class="secondary" id="auth-eios">${connected ? "Обновить оценки" : "Подключить ЭИОС"}</button>` });
}

function renderAuthBlock() {
  const box = document.getElementById("auth-block");
  if (!box) return;
  box.innerHTML = messengerRow() + (IS_VK ? tgRow() : vkRow()) + (institutionHas("grades") ? eiosRow() : "") + appRow();
  const link = state.link || {};
  const targetUrl = link.channelUrl || link.groupUrl || (IS_VK ? "https://vk.com" : "https://t.me/TimoraTable");
  document.getElementById("unlink")?.addEventListener("click", unlink);
  document.getElementById("subscribe")?.addEventListener("click", () => openExternal(targetUrl));
  document.getElementById("recheck")?.addEventListener("click", refreshSession);
  document.getElementById("relink")?.addEventListener("click", refreshSession);
  document.getElementById("vk-start")?.addEventListener("click", vkLinkStart);
  document.getElementById("vk-open")?.addEventListener("click", () => openExternal(vkLink.botUrl));
  document.getElementById("vk-check")?.addEventListener("click", vkLinkCheck);
  document.getElementById("auth-eios")?.addEventListener("click", refreshGrades);
  document.getElementById("tg-start")?.addEventListener("click", tgLinkStart);
  document.getElementById("tg-open")?.addEventListener("click", () => openExternal(tgLink.deepLink));
  document.getElementById("tg-check")?.addEventListener("click", () => tgLinkCheck());
  document.getElementById("tg-subscribe")?.addEventListener("click", () => openExternal(tgLink.channelUrl || "https://t.me/TimoraTable"));
  if (document.getElementById("screen-profile")?.classList.contains("active")) { ensureVKStatus(); ensureTGStatus(); }
}

// Привязан ли ВКонтакте, сервер знает сразу — спрашиваем один раз за сеанс,
// иначе уже подключённый аккаунт выглядел бы как «Не подключён».
let vkStatusChecked = false;
let vkStatusFailedAt = 0;
function ensureVKStatus() {
  // После ошибки пробуем снова не раньше чем через минуту — а не на каждой перерисовке профиля.
  if (IS_VK || vkStatusChecked || !state.link || Date.now() - vkStatusFailedAt < 60000) return;
  vkStatusChecked = true;
  api("vk/status", {}).then(status => {
    if (status?.linked && !vkLink.linked) { vkLink.linked = true; renderAuthBlock(); }
  }).catch(() => { vkStatusChecked = false; vkStatusFailedAt = Date.now(); });
}


// ── Синхронизация с приложением Timora ──────────────────────────────────────
// Общие настройки, вуз и фото профиля живут на сервере в аккаунте. У каждой настройки своё
// время изменения: побеждает последнее изменение, с какого бы устройства оно ни пришло.
const SYNC_SETTERS = {
  windows: value => setWindows(value, true),
  lessonCountdown: value => setLessonCountdown(value, true),
  notes: value => setNotes(value, true),
  groupNotes: value => setGroupNotes(value, true),
  certNotify: value => setCertNotify(value, true),
  gradeNotify: value => setGradeNotify(value, true),
  gradePush: value => setGradePush(value, true),
  teacherMode: value => setTeacherMode(value, true),
};
const SYNC_LOCAL_KEYS = { windows: "timora.windows", lessonCountdown: "timora.lessonCountdown", notes: "timora.notes",
  groupNotes: "timora.groupNotes", certNotify: "timora.certNotify", gradeNotify: "timora.gradeNotify",
  gradePush: "timora.gradePush", teacherMode: "timora.teacherMode" };
const AVATAR_CACHE_KEY = "timora.avatar.v1";

const syncStamp = key => Number(safeRead(`timora.sync.at.${key}`) || 0);

function rememberSyncStamp(key, at) {
  try { localStorage.setItem(`timora.sync.at.${key}`, String(at)); } catch (e) { /* приватный режим */ }
}

function pushSetting(key, value) {
  const at = Date.now() / 1000;
  rememberSyncStamp(key, at);
  api("sync/settings", { changes: { [key]: value }, at }).catch(() => { /* пришлём при следующем изменении */ });
}

/** Настройки из аккаунта: новее местных — применяем; в аккаунте нет, а здесь выбрана своя — отправляем. */
function applySync(sync) {
  if (!sync || typeof sync !== "object") return;
  state.sync = sync;
  const remote = sync.settings || {};
  for (const key of Object.keys(SYNC_SETTERS)) {
    const entry = remote[key];
    if (entry && typeof entry.value === "boolean") {
      if (Number(entry.at || 0) > syncStamp(key)) {
        rememberSyncStamp(key, entry.at);
        if (settings[key] !== entry.value) SYNC_SETTERS[key](entry.value);
      } else if (Number(entry.at || 0) < syncStamp(key) && settings[key] !== entry.value) {
        pushSetting(key, settings[key]);      // здесь поменяли позже, чем в аккаунте, — отправляем своё
      }
    } else if (safeRead(SYNC_LOCAL_KEYS[key]) !== null) {
      pushSetting(key, settings[key]);
    }
  }
  loadAvatar();
  syncVKPhoto();
}

function adoptInstitution(id) {
  if (state.institution !== id) resetCertificateContext(id);
  state.institution = id;
  try { localStorage.setItem(INSTITUTION_KEY, id); } catch (e) { /* приватный режим */ }
  renderPromo();                       // у вуза может быть своя реклама
  document.body.classList.remove("choosing-institution");
  if (document.getElementById("screen-institution")?.classList.contains("active")) showTab("home");
}

function resetCertificateContext(institution) {
  certificatesContext++;
  Object.assign(certs, { items: [], types: [], loaded: false, loading: null, error: "", selected: "",
    amount: 1, busy: false, open: "", settled: false });
  gradesError = null;                  // неудача ЭИОС прошлого вуза к новому вузу не относится
  if (state.eios && (state.eios.institution || "sibsutis") !== institution) state.eios = null;
}

// Фото профиля: выбранное в приложении → из Telegram или ВК → первая буква имени.
// Удалили фото в приложении — фото из мессенджера не подставляем, пока его там не сменят.
async function loadAvatar() {
  const info = state.sync?.avatar || {};
  const version = Number(info.version || 0);
  if (!version || info.source === "removed") { state.avatarUrl = ""; renderAvatar(); return; }
  try {
    const cached = JSON.parse(safeRead(AVATAR_CACHE_KEY) || "null");
    if (cached && cached.version === version && typeof cached.url === "string") {
      state.avatarUrl = cached.url; renderAvatar(); return;
    }
  } catch (e) { /* кэш испорчен — загрузим заново */ }
  try {
    const { avatar } = await api("sync/avatar", {});
    if (!avatar?.data || !/^image\/(jpeg|png|webp)$/.test(avatar.mime || "")) return;
    state.avatarUrl = `data:${avatar.mime};base64,${avatar.data}`;
    if (state.avatarUrl.length < 600000) {
      try { localStorage.setItem(AVATAR_CACHE_KEY, JSON.stringify({ version: avatar.version, url: state.avatarUrl })); } catch (e) { /* места нет — не страшно */ }
    }
    renderAvatar();
  } catch (e) { /* без фото профиль всё равно работает */ }
}

let vkPhotoAsked = false;
function syncVKPhoto() {
  if (!IS_VK || vkPhotoAsked || typeof vkBridge?.send !== "function") return;
  vkPhotoAsked = true;
  vkBridge.send("VKWebAppGetUserInfo").then(info => {
    const url = String(info?.photo_200 || info?.photo_100 || "");
    // Без фото ВК отдаёт заглушку-фотоаппарат — её не показываем и не сохраняем.
    if (!/^https:\/\//.test(url) || /\/images\/(camera_|deactivated|community_)/.test(url)) return;
    state.vkPhoto = url;
    renderAvatar();
    const source = state.sync?.avatar?.source;
    if (source === "upload") return;
    api("sync/avatar/source", { url }).then(result => {
      if (result?.updated && state.sync) { state.sync.avatar = { version: result.version, source: "vk" }; }
    }).catch(() => {});
  }).catch(() => { vkPhotoAsked = false; });
}

function renderAvatar() {
  const box = document.getElementById("avatar");
  if (!box) return;
  const removed = state.sync?.avatar?.source === "removed";
  const url = state.avatarUrl || (removed ? "" : (state.user?.photoUrl || state.vkPhoto || ""));
  const initial = (state.user?.firstName?.[0] || "С").toUpperCase();
  const current = box.querySelector("img");
  if (url) {
    if (current?.getAttribute("src") === url) return;
    const img = document.createElement("img");
    img.alt = "";
    img.src = url;                                   // через DOM, а не разметку: адрес не превращается в HTML
    img.addEventListener("error", () => { img.remove(); box.textContent = initial; });
    box.textContent = "";
    box.appendChild(img);
    box.classList.add("has-photo");
  } else {
    box.classList.remove("has-photo");
    box.textContent = initial;
  }
}

// ── Расписание в чат ───────────────────────────────────────────────────────
// Каждое утро, если есть пары, бот присылает их текстом. Сообщения шлёт сервер,
// поэтому сначала нужно разрешение мессенджера писать пользователю.
const digest = { enabled: false, busy: false, hour: 7, vkGroupId: 0 };

function renderDigest() {
  const row = document.getElementById("digest-row");
  if (!row) return;
  row.classList.toggle("on", digest.enabled);
  row.classList.toggle("busy", digest.busy);
  row.setAttribute("aria-checked", digest.enabled ? "true" : "false");
  document.getElementById("digest-switch")?.classList.toggle("on", digest.enabled);
  document.getElementById("digest-note").textContent = state.group
    ? `Каждое утро в ${digest.hour}:00, когда есть пары, бот пришлёт время, предмет и аудиторию`
    : "Сначала выберите группу — бот будет присылать её пары";
}

function allowBotMessages() {
  if (IS_VK) {
    if (!digest.vkGroupId || typeof vkBridge?.send !== "function") return Promise.resolve(true);
    return vkBridge.send("VKWebAppAllowMessagesFromGroup", { group_id: digest.vkGroupId })
      .then(result => !!result?.result).catch(() => false);
  }
  if (!tg || tg.initDataUnsafe?.user?.allows_write_to_pm) return Promise.resolve(true);
  // В старых клиентах метода нет — сервер сам скажет, если написать не получится.
  if (typeof tg.requestWriteAccess !== "function" || !tg.isVersionAtLeast?.("6.9")) return Promise.resolve(true);
  return new Promise(resolve => {
    try { tg.requestWriteAccess(granted => resolve(!!granted)); } catch (e) { resolve(true); }
  });
}

async function toggleDigest() {
  if (digest.busy) return;
  const next = !digest.enabled;
  if (next && !state.group) { toast("Сначала выберите группу"); return; }
  haptic();
  digest.busy = true; renderDigest();
  try {
    if (next && !(await allowBotMessages())) {
      toast("Без разрешения бот не сможет присылать расписание");
      return;
    }
    const data = await api("digest", { enabled: next, institution: state.institution, group: state.group });
    applyDigest(data);
    toast(digest.enabled ? "Готово — загляните в чат с ботом" : "Расписание в чат выключено");
  } catch (e) {
    toast(e.message || "Не удалось изменить настройку");
  } finally {
    digest.busy = false; renderDigest();
  }
}

function applyDigest(data) {
  if (!data) return;
  digest.enabled = !!data.enabled;
  if (Number.isFinite(data.hour)) digest.hour = data.hour;
  if (data.vkGroupId) digest.vkGroupId = data.vkGroupId;
}

document.getElementById("digest-row")?.addEventListener("click", toggleDigest);

// ── Кнопки расписания в чате с ботом ───────────────────────────────────────
// Включение присылает приглашение. Клавиатура открывается из чата.
const botKeys = { enabled: false, busy: false };

function renderBotKeys() {
  const row = document.getElementById("botkeys-row");
  if (!row) return;
  row.hidden = IS_VK || !INIT && !DEV;
  row.classList.toggle("on", botKeys.enabled);
  row.classList.toggle("busy", botKeys.busy);
  row.setAttribute("aria-checked", botKeys.enabled ? "true" : "false");
  document.getElementById("botkeys-switch")?.classList.toggle("on", botKeys.enabled);
  document.getElementById("botkeys-note").textContent = botKeys.enabled
    ? "Нажмите «Timora в чате» в сообщении бота"
    : "Получить приглашение открыть расписание в чате";
}

async function toggleBotKeys() {
  if (botKeys.busy) return;
  const next = !botKeys.enabled;
  haptic();
  botKeys.busy = true; renderBotKeys();
  try {
    if (next && !(await allowBotMessages())) {
      toast("Без разрешения бот не сможет прислать кнопки");
      return;
    }
    const data = await api("botkeys", { enabled: next, institution: state.institution });
    applyBotKeys(data);
    toast(botKeys.enabled ? "Приглашение отправлено в чат с ботом" : "Кнопки убраны из чата с ботом");
  } catch (e) {
    toast(e.message || "Не удалось изменить настройку");
  } finally {
    botKeys.busy = false; renderBotKeys();
  }
}

function applyBotKeys(data) {
  if (data && typeof data === "object") botKeys.enabled = !!data.enabled;
}

// ── Уведомления об изменениях расписания ───────────────────────────────────
// Telegram: выключено по умолчанию, включается здесь. ВКонтакте: включено по умолчанию.
const changeAlerts = { enabled: false, busy: false };

function renderChangeAlerts() {
  const row = document.getElementById("changes-row");
  if (!row) return;
  row.hidden = !INIT && !DEV;
  row.classList.toggle("on", changeAlerts.enabled);
  row.classList.toggle("busy", changeAlerts.busy);
  row.setAttribute("aria-checked", changeAlerts.enabled ? "true" : "false");
  document.getElementById("changes-switch")?.classList.toggle("on", changeAlerts.enabled);
  document.getElementById("changes-note").textContent = changeAlerts.enabled
    ? "Пришлю, если в расписании моей группы что-то поменялось"
    : "Уведомление о замене, переносе или отмене пары";
}

async function toggleChangeAlerts() {
  if (changeAlerts.busy) return;
  const next = !changeAlerts.enabled;
  haptic();
  changeAlerts.busy = true; renderChangeAlerts();
  try {
    const data = await api("changes", { enabled: next });
    applyChangeAlerts(data);
    toast(changeAlerts.enabled ? "Готово — пришлю, если расписание изменится" : "Уведомления выключены");
  } catch (e) {
    toast(e.message || "Не удалось изменить настройку");
  } finally {
    changeAlerts.busy = false; renderChangeAlerts();
  }
}

function applyChangeAlerts(data) {
  if (data && typeof data === "object") changeAlerts.enabled = !!data.enabled;
  renderChangeAlerts();
}

document.getElementById("changes-row")?.addEventListener("click", toggleChangeAlerts);

document.getElementById("botkeys-row")?.addEventListener("click", toggleBotKeys);

// ── Окна между парами ──────────────────────────────────────────────────────
// Перерыв до 50 минут включительно — это просто большая перемена. Окном считаем
// только промежуток длиннее 50 минут: так обычно выглядит пропущенная пара.
const WINDOW_MIN_MINUTES = 50;

function windowsBetween(lessons) {
  const ordered = (lessons || [])
    .map(l => ({ l, from: minutesOf(l.start), to: minutesOf(l.end) }))
    .filter(x => x.from !== null && x.to !== null)
    .sort((a, b) => a.from - b.from);
  const out = [];
  for (let i = 0; i + 1 < ordered.length; i++) {
    const gap = ordered[i + 1].from - ordered[i].to;
    if (gap > WINDOW_MIN_MINUTES) {
      out.push({ start: ordered[i].l.end, end: ordered[i + 1].l.start, minutes: gap });
    }
  }
  return out;
}

function windowDuration(m) {
  const h = Math.floor(m / 60), r = m % 60;
  if (h && r) return `${h} ч ${r} мин`;
  if (h) return `${h} ч`;
  return `${r} мин`;
}

function windowRow(w) {
  return `<div class="window">
    <span class="glyph">☕️</span>
    <div class="grow">
      <div class="ttl">Окно · ${esc(windowDuration(w.minutes))}</div>
      <div class="muted">${esc(w.start)} — ${esc(w.end)}</div>
    </div>
  </div>`;
}

/// Собирает список пар, вставляя окно после той пары, за которой оно идёт.
function withWindows(lessons, rowHtml, session = false) {
  if (session || !settings.windows) return lessons.map(rowHtml).join("");
  const gaps = windowsBetween(lessons);
  return lessons.map(l => {
    const after = gaps.find(w => w.start === l.end);
    return rowHtml(l) + (after ? windowRow(after) : "");
  }).join("");
}

// ── Настройки мини-аппа (хранятся в этом браузере) ─────────────────────────
function safeRead(key) {
  try { return localStorage.getItem(key); } catch (e) { return null; }  // приватный режим
}

// Оба переключателя включены по умолчанию; выключенными остаются только у тех,
// кто сам их выключил (тогда в браузере сохранено "0").
const settings = {
  windows: safeRead("timora.windows") !== "0",
  // Показывать, сколько минут осталось до конца идущей пары.
  lessonCountdown: safeRead("timora.lessonCountdown") !== "0",
  // Заметки к парам выключены, пока человек сам их не включит (или они уже есть в аккаунте).
  notes: safeRead("timora.notes") === "1",
  // Заметки старосты для группы — тоже по желанию: включаются в настройках.
  groupNotes: safeRead("timora.groupNotes") === "1",
  // Бот пишет, когда справка из ЭИОС готова. Включено у всех, пока человек сам не выключил.
  certNotify: safeRead("timora.certNotify") !== "0",
  // Бот пишет о новой оценке в ЭИОС СибГУТИ (фоновая проверка на сервере). Включено, пока человек сам не выключил.
  gradeNotify: safeRead("timora.gradeNotify") !== "0",
  // Пуш «📘 Новая оценка» в приложение — отдельный канал рядом с сообщением бота. Тоже включён по умолчанию.
  gradePush: safeRead("timora.gradePush") !== "0",
  // Окно «Вы преподаватель СибГУТИ?» в профиле скрыто, пока человек сам не включит «Я преподаватель» в настройках.
  teacherMode: safeRead("timora.teacherMode") === "1",
};

function setLessonCountdown(on, fromSync = false) {
  settings.lessonCountdown = on;
  try { localStorage.setItem("timora.lessonCountdown", on ? "1" : "0"); } catch (e) { /* приватный режим */ }
  if (!fromSync) pushSetting("lessonCountdown", on);
  renderSettings(); renderHome();
}

/** Минуты до конца идущей пары; null — если пара не идёт. */
function minutesLeft(lesson) {
  const end = minutesOf(lesson?.end);
  if (end === null) return null;
  const left = end - nowMinutes();
  return left > 0 ? left : null;
}

// ── Учебное заведение ──────────────────────────────────────────────────────
// Вуз выбирается при первом запуске и определяет источник расписания и групп.
// Список приходит с сервера (тот же, что у приложения), но кэшируется: экран
// выбора должен появляться мгновенно, без ожидания сети.
const INSTITUTION_KEY = "timora.institution";
// Список вузов на момент выкладки: при самом первом запуске экран выбора показывает его
// сразу, не дожидаясь сети. Актуальный список всё равно подтягивается с сервера.
const INSTITUTIONS_BUILTIN = [{"id":"sibsutis","name":"Сибирский государственный университет телекоммуникаций и информатики","short":"СибГУТИ","features":["schedule","exams","teachers","groups","grades","certificates","private_grades"],"logo":"/app/logos/sibsutis.png","city":"Новосибирск","tz":"Asia/Novosibirsk","coming_soon":[]},{"id":"nktt","name":"Новосибирский колледж транспортных технологий им. Н.А. Лунина","short":"НКТТ","features":["schedule","groups"],"logo":"","city":"Новосибирск","tz":"Asia/Novosibirsk","coming_soon":["exams","teachers","grades","certificates"]},{"id":"nstu","name":"Новосибирский государственный технический университет","short":"НГТУ","features":["schedule","groups"],"logo":"/app/logos/nstu.png","city":"Новосибирск","tz":"Asia/Novosibirsk","coming_soon":["exams","teachers","grades","certificates"]},{"id":"nsuada","name":"Новосибирский государственный университет архитектуры, дизайна и искусств","short":"НГУАДИ","features":["schedule","groups"],"logo":"/app/logos/nsuada.png","city":"Новосибирск","tz":"Asia/Novosibirsk","coming_soon":["exams","teachers","grades","certificates"]},{"id":"kemsu","name":"Кемеровский государственный университет","short":"КемГУ","features":["schedule","groups"],"logo":"/app/logos/kemsu.png","city":"Кемерово","tz":"Asia/Novosibirsk","coming_soon":["exams","teachers","grades","certificates"]},{"id":"kuzstu","name":"Кузбасский государственный технический университет имени Т. Ф. Горбачёва","short":"КузГТУ","features":["schedule","groups"],"logo":"/app/logos/kuzstu.png","city":"Кемерово","tz":"Asia/Novosibirsk","coming_soon":["exams","teachers","grades","certificates"]},{"id":"sgups","name":"Сибирский государственный университет путей сообщения","short":"СГУПС","features":["schedule","groups"],"logo":"/app/logos/sgups.png","city":"Новосибирск","tz":"Asia/Novosibirsk","coming_soon":["exams","teachers","grades","certificates"]},{"id":"nsuem","name":"Новосибирский государственный университет экономики и управления","short":"НГУЭУ","features":["schedule","groups"],"logo":"/app/logos/nsuem.png","city":"Новосибирск","tz":"Asia/Novosibirsk","coming_soon":["exams","teachers","grades","certificates"]},{"id":"ngmu","name":"Новосибирский государственный медицинский университет","short":"НГМУ","features":["schedule","groups","grades","certificates","private_grades"],"logo":"/app/logos/ngmu.png","city":"Новосибирск","tz":"Asia/Novosibirsk","coming_soon":["exams","teachers"]},{"id":"ngau","name":"Новосибирский государственный аграрный университет","short":"НГАУ","features":["schedule","groups"],"logo":"/app/logos/ngau.png","city":"Новосибирск","tz":"Asia/Novosibirsk","coming_soon":["exams","teachers","grades","certificates"]},{"id":"tusur","name":"Томский государственный университет систем управления и радиоэлектроники","short":"ТУСУР","features":["schedule","groups"],"logo":"/app/logos/tusur.png","city":"Томск","tz":"Asia/Novosibirsk","coming_soon":["exams","teachers","grades","certificates"]},{"id":"tspu","name":"Томский государственный педагогический университет","short":"ТГПУ","features":["schedule","groups"],"logo":"/app/logos/tspu.png","city":"Томск","tz":"Asia/Novosibirsk","coming_soon":["exams","teachers","grades","certificates"]},{"id":"sibsiu","name":"Сибирский государственный индустриальный университет","short":"СибГИУ","features":["schedule","groups"],"logo":"/app/logos/sibsiu.png","city":"Новокузнецк","tz":"Asia/Novosibirsk","coming_soon":["exams","teachers","grades","certificates"]},{"id":"rgup","name":"Западно-Сибирский филиал Российского государственного университета правосудия им. В.М. Лебедева","short":"ЗСФ РГУП","features":["schedule","groups"],"logo":"/app/logos/rgup.png","city":"Новосибирск","tz":"Asia/Novosibirsk","coming_soon":["exams","teachers","grades","certificates"]},{"id":"urfu","name":"Уральский федеральный университет имени первого Президента России Б. Н. Ельцина","short":"УрФУ","features":["schedule","groups"],"logo":"/app/logos/urfu.png","city":"Екатеринбург","tz":"Asia/Yekaterinburg","coming_soon":["exams","teachers","grades","certificates"]},{"id":"ursmu","name":"Уральский государственный горный университет","short":"УГГУ","features":["schedule","groups"],"logo":"/app/logos/ursmu.png","city":"Екатеринбург","tz":"Asia/Yekaterinburg","coming_soon":["exams","teachers","grades","certificates"]},{"id":"usue","name":"Уральский государственный экономический университет","short":"УрГЭУ","features":["schedule","groups"],"logo":"/app/logos/usue.png","city":"Екатеринбург","tz":"Asia/Yekaterinburg","coming_soon":["exams","teachers","grades","certificates"]},{"id":"usfeu","name":"Уральский государственный лесотехнический университет","short":"УГЛТУ","features":["schedule","groups"],"logo":"/app/logos/usfeu.png","city":"Екатеринбург","tz":"Asia/Yekaterinburg","coming_soon":["exams","teachers","grades","certificates"]},{"id":"kgii","name":"Сибирский государственный институт искусств имени Дмитрия Хворостовского","short":"СГИИ","features":["schedule","groups"],"logo":"/app/logos/kgii.png","city":"Красноярск","tz":"Asia/Krasnoyarsk","coming_soon":["exams","teachers","grades","certificates"]},{"id":"kspu","name":"Красноярский государственный педагогический университет им. В. П. Астафьева","short":"КГПУ","features":["schedule","groups"],"logo":"/app/logos/kspu.png","city":"Красноярск","tz":"Asia/Krasnoyarsk","coming_soon":["exams","teachers","grades","certificates"]},{"id":"irgups","name":"Красноярский институт железнодорожного транспорта — филиал ИрГУПС","short":"КрИжТ","features":["schedule","groups"],"logo":"/app/logos/irgups.png","city":"Красноярск","tz":"Asia/Krasnoyarsk","coming_soon":["exams","teachers","grades","certificates"]},{"id":"sibadi","name":"Сибирский государственный автомобильно-дорожный университет (СибАДИ)","short":"СибАДИ","features":["schedule","groups"],"logo":"/app/logos/sibadi.png","city":"Омск","tz":"Asia/Omsk","coming_soon":["exams","teachers","grades","certificates"]},{"id":"nspu","name":"Новосибирский государственный педагогический университет","short":"НГПУ","features":["schedule","groups"],"logo":"/app/logos/nspu.png","city":"Новосибирск","tz":"Asia/Novosibirsk","coming_soon":["exams","teachers","grades","certificates"]},{"id":"irgupsirk","name":"Иркутский государственный университет путей сообщения (ИрГУПС)","short":"ИрГУПС","features":["schedule","groups"],"logo":"/app/logos/irgupsirk.png","city":"Иркутск","tz":"Asia/Irkutsk","coming_soon":["exams","teachers","grades","certificates"]},{"id":"istu","name":"Иркутский национальный исследовательский технический университет (ИРНИТУ)","short":"ИРНИТУ","features":["schedule","groups"],"logo":"/app/logos/istu.png","city":"Иркутск","tz":"Asia/Irkutsk","coming_soon":["exams","teachers","grades","certificates"]}];
const INSTITUTION_LIST_KEY = "timora.institutions.v2";   // v2: сброс старого списка — в нём не было КемГУ

state.institution = safeRead(INSTITUTION_KEY) || "";
try {
  const cached = JSON.parse(safeRead(INSTITUTION_LIST_KEY) || "[]");
  state.institutions = Array.isArray(cached) && cached.length ? cached : INSTITUTIONS_BUILTIN;
} catch (e) { state.institutions = INSTITUTIONS_BUILTIN; }

function currentInstitution() {
  return state.institutions.find(i => i.id === state.institution) || null;
}

/// Есть ли у выбранного вуза эта возможность. Пока список не загружен, считаем,
/// что есть: иначе на секунду мигнёт заглушка «Скоро» у СибГУТИ.
function institutionHas(feature) {
  const item = currentInstitution();
  return item ? (item.features || []).includes(feature) : true;
}

const INSTITUTION_TTL = 60 * 60 * 1000;   // новый вуз должен появиться у всех в течение часа, а не суток

let institutionsLoading = null;
function loadInstitutions(force = false) {
  // Лишний запрос при каждом открытии не нужен: список вузов почти статичен,
  // а мини-апп открывают по многу раз в день.
  const fresh = Date.now() - Number(safeRead("timora.institutions.at") || 0) < INSTITUTION_TTL;
  if (!force && fresh && state.institutions.length) return Promise.resolve();
  if (institutionsLoading) return institutionsLoading;
  institutionsLoading = (async () => {
    try {
      const data = await api("institutions", {});
      if (!Array.isArray(data.items)) return;
      state.institutions = data.items;
      try {
        localStorage.setItem(INSTITUTION_LIST_KEY, JSON.stringify(state.institutions));
        localStorage.setItem("timora.institutions.at", String(Date.now()));
      } catch (e) { /* приватный режим */ }
    } catch (e) { /* останется кэш или пустой список */ }
    renderInstitutions(); renderProfile();
  })().finally(() => { institutionsLoading = null; });
  return institutionsLoading;
}

function renderInstitutions() {
  const box = document.getElementById("institution-list");
  if (!box) return;
  const q = (document.getElementById("institution-search")?.value || "").trim().toLowerCase();
  const list = state.institutions.filter(i => !q || `${i.short} ${i.name}`.toLowerCase().includes(q));
  box.innerHTML = list.length ? list.map(i => `
    <div class="card compact row between" data-institution="${esc(i.id)}" style="margin-bottom:7.5px">
      <span class="inst-logo">${i.logo && /^\/app\/logos\/[a-z0-9_-]+\.png$/.test(i.logo)
        ? `<img src="${esc(i.logo.replace(/^\/app\//, ""))}" alt="" loading="lazy" width="36" height="36">`
        : esc((i.short || "").slice(0, 4))}</span>
      <div class="grow">
        <div class="strong">${esc(i.short)}</div>
        <div class="muted">${esc(i.name)}</div>
        ${(i.coming_soon || []).length ? '<div class="tertiary" style="margin-top:3.5px">Учёба, оценки и справки — скоро</div>' : ""}
      </div>
      ${state.institution === i.id ? '<span class="badge ok">Выбран</span>' : '<span class="tertiary">Выбрать</span>'}
    </div>`).join("") : '<div class="muted">Ничего не найдено</div>';
  box.querySelectorAll("[data-institution]").forEach(el =>
    el.addEventListener("click", () => chooseInstitution(el.dataset.institution)));
}

async function chooseInstitution(id) {
  const changed = state.institution !== id;
  state.institution = id;
  try { localStorage.setItem(INSTITUTION_KEY, id); } catch (e) { /* приватный режим */ }
  renderPromo();                       // у вуза может быть своя реклама
  if (changed) {
    // У другого вуза свои группы и расписание — старые данные больше не годятся.
    cancelGrades();
    resetCertificateContext(id);
    state.group = ""; rememberGroup("");
    groupsLoading?.controller.abort();
    groupsLoading = null;
    state.groups = [];
    searchInput.value = "";
    document.getElementById("group-results").innerHTML = "";
    resetSchedule();
    state.grades = [];
    try { localStorage.removeItem(SCHEDULE_CACHE_KEY); } catch (e) { /* не критично */ }
  }
  document.body.classList.remove("choosing-institution");
  showTab("profile");
  renderProfile(); renderHome(); renderSchedule(); renderStudy();
  ensureGroups();
  toast(`${currentInstitution()?.short || "Вуз"} выбран — теперь выберите группу`);
}

function openInstitutionPicker() {
  document.body.classList.add("choosing-institution");
  renderInstitutions();
  showTab("institution");
  // Список из кэша показываем сразу, а свежий подтягиваем всегда: иначе добавленный вуз не виден.
  loadInstitutions(true);
}

document.getElementById("institution-search")?.addEventListener("input", renderInstitutions);
document.getElementById("institution-row")?.addEventListener("click", () => { haptic(); openInstitutionPicker(); });


function setWindows(on, fromSync = false) {
  settings.windows = on;
  try { localStorage.setItem("timora.windows", on ? "1" : "0"); } catch (e) { /* не критично */ }
  if (!fromSync) pushSetting("windows", on);
  renderSettings(); renderSchedule(); renderHome();
}

function setTeacherMode(on, fromSync = false) {
  settings.teacherMode = on;
  try { localStorage.setItem("timora.teacherMode", on ? "1" : "0"); } catch (e) { /* приватный режим */ }
  if (!fromSync) pushSetting("teacherMode", on);
  renderSettings();
  renderTeacherProfile();
  if (on) loadTeacherProfile();
}

document.getElementById("teachermode-row")?.addEventListener("click", () => {
  haptic();
  setTeacherMode(!settings.teacherMode);
});

function setCertNotify(on, fromSync = false) {
  settings.certNotify = on;
  try { localStorage.setItem("timora.certNotify", on ? "1" : "0"); } catch (e) { /* приватный режим */ }
  if (!fromSync) pushSetting("certNotify", on);
  renderSettings();
}

document.getElementById("certnotify-row")?.addEventListener("click", () => {
  haptic();
  setCertNotify(!settings.certNotify);
  toast(settings.certNotify ? "Напишу, когда справка будет готова" : "Уведомления о справках выключены");
});

function setGradeNotify(on, fromSync = false) {
  settings.gradeNotify = on;
  try { localStorage.setItem("timora.gradeNotify", on ? "1" : "0"); } catch (e) { /* приватный режим */ }
  if (!fromSync) pushSetting("gradeNotify", on);
  renderSettings();
}

document.getElementById("gradenotify-row")?.addEventListener("click", () => {
  haptic();
  setGradeNotify(!settings.gradeNotify);
  toast(settings.gradeNotify ? "Напишу, когда в ЭИОС появится новая оценка" : "Уведомления об оценках выключены");
});

function setGradePush(on, fromSync = false) {
  settings.gradePush = on;
  try { localStorage.setItem("timora.gradePush", on ? "1" : "0"); } catch (e) { /* приватный режим */ }
  if (!fromSync) pushSetting("gradePush", on);
  renderSettings();
}

document.getElementById("gradepush-row")?.addEventListener("click", () => {
  haptic();
  setGradePush(!settings.gradePush);
  toast(settings.gradePush ? "Пришлю пуш, когда в ЭИОС появится новая оценка" : "Пуши об оценках выключены");
});

function renderSettings() {
  const teacherRow = document.getElementById("teachermode-row");
  if (teacherRow) {
    teacherRow.hidden = state.institution !== "sibsutis";
    teacherRow.classList.toggle("on", settings.teacherMode);
    teacherRow.setAttribute("aria-checked", String(settings.teacherMode));
  }
  document.getElementById("teachermode-switch")?.classList.toggle("on", settings.teacherMode);
  document.getElementById("certnotify-switch")?.classList.toggle("on", settings.certNotify);
  document.getElementById("certnotify-row")?.classList.toggle("on", settings.certNotify);
  document.getElementById("certnotify-row")?.setAttribute("aria-checked", String(settings.certNotify));
  const gradeRow = document.getElementById("gradenotify-row");
  if (gradeRow) {
    gradeRow.hidden = state.institution !== "sibsutis";   // оценки из ЭИОС есть только у СибГУТИ
    gradeRow.classList.toggle("on", settings.gradeNotify);
    gradeRow.setAttribute("aria-checked", String(settings.gradeNotify));
  }
  document.getElementById("gradenotify-switch")?.classList.toggle("on", settings.gradeNotify);
  const pushRow = document.getElementById("gradepush-row");
  if (pushRow) {
    pushRow.hidden = state.institution !== "sibsutis";   // оценки из ЭИОС есть только у СибГУТИ
    pushRow.classList.toggle("on", settings.gradePush);
    pushRow.setAttribute("aria-checked", String(settings.gradePush));
  }
  document.getElementById("gradepush-switch")?.classList.toggle("on", settings.gradePush);
  document.getElementById("windows-switch")?.classList.toggle("on", settings.windows);
  document.getElementById("windows-row")?.classList.toggle("on", settings.windows);
  document.getElementById("countdown-switch")?.classList.toggle("on", settings.lessonCountdown);
  document.getElementById("countdown-row")?.classList.toggle("on", settings.lessonCountdown);
  document.getElementById("notes-switch")?.classList.toggle("on", settings.notes);
  document.getElementById("notes-row")?.classList.toggle("on", settings.notes);
  document.getElementById("notes-row")?.setAttribute("aria-checked", String(settings.notes));
  const groupRow = document.getElementById("groupnotes-row");
  if (groupRow) {
    groupRow.hidden = state.institution !== "sibsutis";
    groupRow.classList.toggle("on", settings.groupNotes);
    groupRow.setAttribute("aria-checked", String(settings.groupNotes));
  }
  document.getElementById("groupnotes-switch")?.classList.toggle("on", settings.groupNotes);
  const groupNote = document.getElementById("groupnotes-note");
  if (groupNote) {
    groupNote.textContent = !settings.groupNotes
      ? "Объявления старосты у пар: контрольная, перенос, что принести. Видят подтверждённые студенты группы"
      : notesState.canShare ? "Вы староста: в окне заметки появился переключатель «Для всей группы»"
      : notesState.groupMember ? "Заметки старосты вашей группы показываются у пар в расписании"
      : "Видны подтверждённым студентам группы — подтвердитесь в разделе «Посещаемость»";
  }
}

document.getElementById("countdown-row")?.addEventListener("click", () => {
  haptic();
  setLessonCountdown(!settings.lessonCountdown);
});

document.getElementById("windows-row")?.addEventListener("click", () => {
  haptic();
  setWindows(!settings.windows);
});


// ── Пары, добавленные старостой ────────────────────────────────────────────
// Расписание вуза меняется, а сайт обновляется позже. Староста и заместитель нажимают ✏️ в «Расписании»,
// добавляют пару (время, аудитория, название, преподаватель) и выбирают, как часто она бывает: один раз,
// каждую неделю или раз в две недели. Пара появляется у всей группы — во всех приложениях и в боте — с
// подписью «добавил староста»; убрать её можно целиком или только за один день. Правила хранит сервер
// (group_lessons.py), здесь только список и форма.
const lessonsEditor = { items: null, loading: null, view: "list", draft: null, busy: false, error: "", askRemove: false, focusDay: "" };
const REPEAT_TITLES = { once: "Один раз", weekly: "Каждую неделю", biweekly: "Раз в 2 недели" };
const LESSON_TYPES = ["Лекция", "Практика", "Лабораторная работа", "Семинар", "Консультация", "Зачёт", "Экзамен"];

const sameGroupName = (a, b) => String(a || "").replace(/[\s\-]+/g, "").toUpperCase() === String(b || "").replace(/[\s\-]+/g, "").toUpperCase();

function canEditLessons() {
  // Пары можно добавлять в любом вузе, но только своей группе: роль старосты привязана к вузу и группе,
  // сервер проверяет их ещё раз. Выбрал в профиле чужую группу — карандаша нет.
  return isLeader() && !!state.group && (state.roles?.institution || "sibsutis") === state.institution
    && sameGroupName(state.roles?.group, state.group);
}

function renderLessonsButton() {
  const button = document.getElementById("lessons-edit");
  if (button) button.hidden = !canEditLessons();
}

function parseKey(value) {
  const [y, m, d] = String(value || "").split("-").map(Number);
  return y ? new Date(y, m - 1, d) : null;
}

function lessonDayLabel(value, withWeekday = false) {
  const date = parseKey(value);
  if (!date) return "";
  const text = date.toLocaleDateString(LOCALE, { day: "numeric", month: "long" });
  return withWeekday ? `${date.toLocaleDateString(LOCALE, { weekday: "short" }).replace(".", "")}, ${text}` : text;
}

function entryWhen(item) {
  if (item.repeat === "once") return lessonDayLabel(item.date, true);
  const weekday = (parseKey(item.next || item.date) || new Date()).toLocaleDateString(LOCALE, { weekday: "short" }).replace(".", "");
  return `${REPEAT_TITLES[item.repeat]} · ${weekday}${item.until ? ` · до ${lessonDayLabel(item.until)}` : ""}`;
}

function lessonCustomHtml(lesson) {
  if (!lesson?.custom) return "";
  const who = "✏️ Добавил староста";            // и от старосты, и от заместителя — подпись одна
  const edit = canEditLessons() ? `<button type="button" data-lesson-edit="${esc(lesson.custom.id)}" data-lesson-day="${esc(lesson.id || "")}">Изменить</button>` : "";
  return `<div class="tertiary lesson-custom"><span>${who}</span>${edit}</div>`;
}

function loadLessonEntries(force = false) {
  if (!canEditLessons()) return Promise.resolve([]);
  if (lessonsEditor.items && !force) return Promise.resolve(lessonsEditor.items);
  if (lessonsEditor.loading) return lessonsEditor.loading;
  lessonsEditor.loading = api("lessons/list", { institution: state.institution, group: state.group })
    .then(data => { lessonsEditor.items = Array.isArray(data.items) ? data.items : []; return lessonsEditor.items; })
    .finally(() => { lessonsEditor.loading = null; });
  return lessonsEditor.loading;
}

function openLessonsSheet(entryId = 0, draft = null) {
  if (!canEditLessons()) return;
  lessonsEditor.view = "list"; lessonsEditor.error = ""; lessonsEditor.draft = null; lessonsEditor.askRemove = false;
  lessonsEditor.focusDay = entryId ? key(state.selectedDate) : "";           // открыли из карточки — «только этот день» про неё
  document.getElementById("lessons-sheet").classList.remove("hidden");
  if (draft) { openLessonForm(draft); return; }
  renderLessonsSheet();
  loadLessonEntries(true).then(() => {
    if (entryId) {
      const item = lessonsEditor.items.find(entry => entry.id === Number(entryId));
      if (item) { openLessonForm(item); return; }
    }
    if (lessonsEditor.view === "list") renderLessonsSheet();
  }).catch(error => { lessonsEditor.error = error.message; renderLessonsSheet(); });
}

function closeLessonsSheet() {
  document.getElementById("lessons-sheet")?.classList.add("hidden");
}

function openLessonForm(item = null) {
  lessonsEditor.view = "form"; lessonsEditor.error = ""; lessonsEditor.askRemove = false;
  lessonsEditor.draft = item ? { ...item } : { id: 0, name: "", type: "", teacher: "", room: "", start: "", end: "",
    repeat: "once", date: key(state.selectedDate), until: "" };
  renderLessonsSheet();
}

function readLessonDraft() {
  const value = id => (document.getElementById(id)?.value || "").trim();
  if (lessonsEditor.draft.locationOnly) {
    lessonsEditor.draft.room = value("lf-room");
    return;
  }
  Object.assign(lessonsEditor.draft, { name: value("lf-name"), type: value("lf-type"), teacher: value("lf-teacher"),
    room: value("lf-room"), start: value("lf-start"), end: value("lf-end"), date: value("lf-date"), until: value("lf-until") });
}

function renderLessonsSheet() {
  const box = document.getElementById("lessons-body");
  const subtitle = document.getElementById("lessons-subtitle");
  const heading = document.getElementById("lessons-heading");
  if (!box) return;
  const error = lessonsEditor.error ? `<div class="lessons-error" role="alert">${esc(lessonsEditor.error)}</div>` : "";
  if (lessonsEditor.view === "list") {
    heading.textContent = "Пары, добавленные старостой";
    subtitle.textContent = "Расписание вуза обновляется позже — добавьте пару сами, её увидит вся группа.";
    const items = lessonsEditor.items;
    const list = items === null ? skeleton(2)
      : items.length ? items.map(item => `
        <div class="card compact row between lesson-entry" role="button" data-lesson-open="${item.id}">
          <div class="grow">
            <div class="strong"><span data-tr="s">${esc(item.name)}</span></div>
            <div class="muted">${esc(item.start)}–${esc(item.end)}${item.room ? " · " + esc("ауд. " + item.room) : ""}</div>
            <div class="tertiary">${esc(entryWhen(item))}</div>
          </div>
          <span class="chev">›</span>
        </div>`).join("")
      : `<div class="muted lessons-body-empty">Пока ничего не добавлено.</div>`;
    setHTML(box, `${list}${error}
      <button type="button" id="lessons-add" style="margin-top:14px">Добавить пару</button>
      <div class="note-actions"><button type="button" class="secondary" data-lessons-close>Закрыть</button></div>`);
    return;
  }
  const draft = lessonsEditor.draft;
  const roomField = `<div class="field-group"><label class="field" for="lf-room">${state.institution === "ngmu" ? "Больница, адрес или аудитория" : "Аудитория"}</label>
      <input id="lf-room" type="text" maxlength="40" value="${esc(draft.room)}" placeholder="${state.institution === "ngmu" ? "Название больницы или аудитория" : "а.422"}" autocomplete="off"></div>`;
  if (draft.locationOnly) {
    heading.textContent = "Указать место занятия";
    subtitle.textContent = `${state.group} · ${ddmmyyyy(parseKey(draft.date))} · ${draft.start}–${draft.end}`;
    setHTML(box, `<p>${esc(draft.name)}</p><div class="chats-form">${roomField}</div>${error}
      <button type="button" id="lessons-save"${lessonsEditor.busy ? " disabled" : ""}>Сохранить</button>
      <div class="note-actions"><button type="button" class="secondary" data-lessons-close>Отмена</button></div>`);
    return;
  }
  heading.textContent = draft.id ? "Изменить пару" : "Новая пара";
  subtitle.textContent = "Пару увидит вся группа — в приложении, мини-аппе и боте, с подписью «добавил староста».";
  const recurring = draft.repeat !== "once";
  const day = parseKey(draft.date);
  const weekday = day ? day.toLocaleDateString(LOCALE, { weekday: "long" }) : "";
  const hint = !recurring ? "" : draft.repeat === "weekly" ? `Каждую неделю, ${weekday}` : `Раз в две недели, ${weekday}`;
  setHTML(box, `<div class="chats-form">
    <div class="field-group"><label class="field" for="lf-name">Название</label>
      <input id="lf-name" type="text" maxlength="120" value="${esc(draft.name)}" placeholder="Например: Базы данных" autocomplete="off"></div>
    <div class="field-group"><label class="field" for="lf-type">Тип</label>
      <input id="lf-type" type="text" maxlength="40" list="lf-types" value="${esc(draft.type)}" placeholder="Лекция, практика…" autocomplete="off">
      <datalist id="lf-types">${LESSON_TYPES.map(type => `<option value="${esc(type)}"></option>`).join("")}</datalist></div>
    <div class="field-group"><label class="field" for="lf-teacher">Преподаватель</label>
      <input id="lf-teacher" type="text" maxlength="120" value="${esc(draft.teacher)}" placeholder="Иванов И. И." autocomplete="off"></div>
    ${roomField}
    <div class="lessons-times">
      <div class="field-group"><label class="field" for="lf-start">Начало</label><input id="lf-start" type="time" value="${esc(draft.start)}"></div>
      <div class="field-group"><label class="field" for="lf-end">Конец</label><input id="lf-end" type="time" value="${esc(draft.end)}"></div>
    </div>
    <div class="field-group"><label class="field" for="lf-date">Дата</label><input id="lf-date" type="date" value="${esc(draft.date)}"></div>
    <div class="field-group"><span class="field">Как часто</span>
      <div class="chips" role="radiogroup">${Object.entries(REPEAT_TITLES).map(([code, title]) =>
        `<button type="button" class="chip${draft.repeat === code ? " on" : ""}" role="radio" aria-checked="${draft.repeat === code}" data-repeat="${code}">${title}</button>`).join("")}</div>
      ${hint ? `<div class="muted chats-note">${esc(hint)}</div>` : ""}</div>
    ${recurring ? `<div class="field-group"><label class="field" for="lf-until">Повторять до</label>
      <input id="lf-until" type="date" value="${esc(draft.until)}">
      <div class="muted chats-note">Не обязательно — без даты пара повторяется, пока вы её не уберёте.</div></div>` : ""}
  </div>${error}
  <button type="button" id="lessons-save" style="margin-top:14px"${lessonsEditor.busy ? " disabled" : ""}>Сохранить</button>
  <div class="note-actions">
    ${draft.id ? `<button type="button" class="secondary" id="lessons-remove">Убрать пару</button>` : ""}
    <button type="button" class="secondary" id="lessons-back">Назад</button>
  </div>`);
}

async function saveLessonDraft() {
  readLessonDraft();
  const d = lessonsEditor.draft;
  if (d.locationOnly && !d.room) {
    lessonsEditor.error = "Укажите место занятия.";
    renderLessonsSheet();
    return;
  }
  lessonsEditor.busy = true; lessonsEditor.error = ""; renderLessonsSheet();
  try {
    await api("lessons/save", { institution: state.institution, group: state.group, id: d.id || 0, name: d.name, type: d.type,
      teacher: d.teacher, room: d.room, start: d.start, end: d.end, repeat: d.repeat, date: d.date, until: d.repeat === "once" ? "" : d.until });
    toast(d.locationOnly ? "Место добавлено в расписание группы" : d.id ? "Пара обновлена" : "Пара добавлена в расписание группы");
    lessonsEditor.view = "list";
    if (d.locationOnly) {
      closeLessonsSheet();
      refreshScheduleAfterLessons();
      return;
    }
    await loadLessonEntries(true);
    refreshScheduleAfterLessons();
  } catch (error) {
    lessonsEditor.error = error.message;
  } finally {
    lessonsEditor.busy = false; renderLessonsSheet();
  }
}

/** После правки пар — заново взять расписание: кэш дней устарел, а у группы оно уже изменилось. */
function refreshScheduleAfterLessons() {
  resetSchedule();
  renderSchedule();
  loadWeek(true);
  renderHome();
}

async function removeLessonEntry(day = "") {
  const d = lessonsEditor.draft;
  if (!d?.id) return;
  lessonsEditor.busy = true; lessonsEditor.error = ""; renderLessonsSheet();
  try {
    await api("lessons/delete", { institution: state.institution, group: state.group, id: d.id, day });
    toast(day ? "Пара убрана за этот день" : "Пара убрана");
    lessonsEditor.view = "list";
    await loadLessonEntries(true);
    refreshScheduleAfterLessons();
  } catch (error) {
    lessonsEditor.error = error.message;
  } finally {
    lessonsEditor.busy = false; renderLessonsSheet();
  }
}

document.getElementById("lessons-edit")?.addEventListener("click", () => { haptic(); openLessonsSheet(); });
document.getElementById("lessons-sheet")?.addEventListener("click", event => {
  const target = event.target;
  if (target.id === "lessons-sheet" || target.closest?.("[data-lessons-close]")) { closeLessonsSheet(); return; }
  const open = target.closest?.("[data-lesson-open]");
  if (open) { const item = lessonsEditor.items?.find(entry => entry.id === Number(open.dataset.lessonOpen)); if (item) { haptic(); openLessonForm(item); } return; }
  const repeat = target.closest?.("[data-repeat]");
  if (repeat) { haptic(); readLessonDraft(); lessonsEditor.draft.repeat = repeat.dataset.repeat; renderLessonsSheet(); return; }
  if (target.closest?.("#lessons-add")) { haptic(); openLessonForm(); return; }
  if (target.closest?.("#lessons-back")) { lessonsEditor.view = "list"; lessonsEditor.error = ""; renderLessonsSheet(); return; }
  if (target.closest?.("#lessons-save")) { if (!lessonsEditor.busy) saveLessonDraft(); return; }
  if (target.closest?.("#lessons-remove")) {
    // Повторяющуюся пару можно убрать только за выбранный день — остальные дни остаются.
    const d = lessonsEditor.draft;
    if (d.repeat !== "once" && !lessonsEditor.askRemove) { lessonsEditor.askRemove = true; renderRemoveChoice(); return; }
    removeLessonEntry();
  }
  if (target.closest?.("#lessons-remove-all")) { lessonsEditor.askRemove = false; removeLessonEntry(); }
  if (target.closest?.("#lessons-remove-day")) { lessonsEditor.askRemove = false; removeLessonEntry(lessonsEditor.focusDay || lessonsEditor.draft.next || lessonsEditor.draft.date); }
});

function renderRemoveChoice() {
  const d = lessonsEditor.draft;
  const day = lessonsEditor.focusDay || d.next || d.date;
  const box = document.getElementById("lessons-body");
  setHTML(box, `<div class="muted lessons-body-empty">Убрать «<span data-tr="s">${esc(d.name)}</span>» только ${esc(lessonDayLabel(day))} или совсем?</div>
    <button type="button" id="lessons-remove-day">Только этот день</button>
    <div class="note-actions"><button type="button" class="secondary" id="lessons-remove-all">Убрать совсем</button>
    <button type="button" class="secondary" id="lessons-back">Отмена</button></div>`);
}

// Подпись у пары и «Изменить» — у старосты (в списке расписания).
/** Кнопка «✏️ Изменить расписание» в меню бота открывает мини-апп с ?screen=lessons (ВК — #lessons). */
let lessonsLinkDone = false;
function openLessonsFromLink() {
  if (lessonsLinkDone || !canEditLessons()) return;
  const wanted = new URLSearchParams(location.search).get("screen") === "lessons"
    || /lessons/.test(location.hash || "") || tg?.initDataUnsafe?.start_param === "lessons";
  if (!wanted) return;
  lessonsLinkDone = true;
  showTab("schedule");
  openLessonsSheet();
}

// ── Привязка ВКонтакте из мини-аппа ────────────────────────────────────────
// Нужна, когда мини-апп открыт в Telegram: внутри ВК привязка происходит сама
// при запуске (подпись launch-параметров уже подтверждает личность).
const vkLink = { code: "", botUrl: "", groupUrl: "", loading: false, linked: false };

async function vkLinkStart() {
  vkLink.loading = true; renderVKBlock();
  try {
    const data = await api("vk/link", {});
    vkLink.code = data.code || "";
    vkLink.botUrl = data.deepLink || data.botUrl || "";
    vkLink.groupUrl = data.groupUrl || data.group || "";
  } catch (e) {
    toast("Не удалось получить код");
  }
  vkLink.loading = false; renderVKBlock();
}

async function vkLinkCheck() {
  try {
    const status = await api("vk/status", {});
    vkLink.linked = !!status.linked;
    toast(status.linked ? "ВКонтакте привязан" : "Код ещё не подтверждён — отправьте его боту");
  } catch (e) {
    toast("Не удалось проверить привязку");
  }
  renderVKBlock();
}

function renderVKBlock() { renderAuthBlock(); }

let linkRecheckTimer = 0;
let subscriptionChecks = 0;

/** Подписку перепроверяем отдельным лёгким запросом. Раньше для этого заново
 *  открывалась вся сессия — при каждом запуске мини-апп делал её дважды. */
async function recheckSubscription() {
  if (subscriptionChecks >= 3) return;
  subscriptionChecks += 1;
  try {
    const link = await api("subscription", {});
    if (link && link.state) {
      state.link = { ...(state.link || {}), ...link };
      renderAuthBlock();
    }
  } catch (e) { /* покажем то, что уже известно */ }
}

/** Баннер техработ. Состояние приходит вместе с сессией и снимается автоматически,
 *  когда сервер снова получает данные от вуза. */
function renderMaintenance(notice) {
  const box = document.getElementById("maintenance");
  if (!box) return;
  if (!notice || !notice.title) { box.hidden = true; return; }
  // Закрытое сообщение не возвращается, пока его текст не изменится, — то есть
  // пока не начнётся другая неполадка.
  if (safeRead("timora.maintenance.dismissed") === (notice.message || "")) { box.hidden = true; return; }
  document.getElementById("maintenance-title").textContent = notice.title;
  document.getElementById("maintenance-text").textContent = notice.message || "";
  box.hidden = false;
}

// Слушаем на документе, а не на самой кнопке: обработчик переживает любую
// перерисовку баннера и не зависит от того, существовал ли элемент на момент
// загрузки скрипта.
document.addEventListener("click", event => {
  if (!event.target.closest("#maintenance-close")) return;
  const text = document.getElementById("maintenance-text")?.textContent || "";
  try { localStorage.setItem("timora.maintenance.dismissed", text); } catch (e) { /* приватный режим */ }
  const box = document.getElementById("maintenance");
  if (box) box.hidden = true;
  haptic();
});

const PROFILE_SEARCH = [
  ["institution-row", "Учебное заведение", "вуз университет колледж"],
  ["group-search", "Учебная группа", "номер изменить сменить"],
  ["attendance-row", "Посещаемость", "отметка отмечать меня на парах код староста"],
  ["digest-row", "Расписание в чат", "рассылка бот утро"],
  ["changes-row", "Уведомления об изменениях", "переносы расписание"],
  ["notes-row", "Заметки к парам", "задание"],
  ["theme-row", "Тема", "светлая светлый тёмная темная"],
  ["holiday-row", "Праздничное оформление", "праздник анимация"],
  ["lang-row", "Язык", "перевод"],
];
const profileQuery = document.getElementById("profile-settings-search");
const profileMatches = document.getElementById("profile-settings-results");
function searchProfileSettings() {
  if (!profileQuery || !profileMatches) return;
  const words = profileQuery.value.toLowerCase().replace(/ё/g, "е").trim().split(/\s+/).filter(Boolean);
  profileMatches.replaceChildren();
  profileMatches.hidden = !words.length;
  if (!words.length) return;
  for (const [id, title, tags] of PROFILE_SEARCH) {
    const target = document.getElementById(id);
    const terms = (title + " " + tags).toLowerCase().replace(/ё/g, "е");
    if (!target || target.closest("[hidden]") || !words.every(word => terms.includes(word))) continue;
    const button = document.createElement("button");
    button.type = "button";
    button.className = "secondary";
    button.textContent = title + " ›";
    button.addEventListener("click", () => {
      target.setAttribute("data-profile-focus", "");
      if (target.tabIndex < 0) target.tabIndex = -1;
      target.focus({ preventScroll: true });
      target.scrollIntoView({ block: "center" });
    });
    profileMatches.append(button);
  }
  if (!profileMatches.childElementCount) profileMatches.textContent = "Настройки не найдены.";
}
profileQuery?.addEventListener("input", searchProfileSettings);

function renderProfile() {
  const institution = currentInstitution();
  const nameEl = document.getElementById("institution-name");
  if (nameEl) {
    nameEl.textContent = institution?.short || "Не выбран";
    document.getElementById("institution-note").textContent =
      institution?.name || "Определяет источник расписания";
  }
  renderAuthBlock();
  renderSettings();
  renderDigest();
  renderBotKeys();
  renderAdsSetting();
  renderChatsRow();
  const u = state.user || {};
  const name = [u.firstName, u.lastName].filter(Boolean).join(" ") || "Студент";
  document.getElementById("profile-name").textContent = name;
  renderAvatar();
  document.getElementById("profile-group").textContent = state.group ? `Группа ${state.group}` : "Группа не выбрана";
  document.getElementById("profile-username").textContent = u.username ? "@" + u.username : "";
  renderAttendance();
}

/// Список групп (195 шт, ~25 КБ) нужен только на экране выбора группы, поэтому
/// грузим его при первом обращении к поиску, а не при каждом открытии мини-аппа.
let groupsLoading = null;
// 27.10: сайт вуза пару минут не отвечал, а поиск запрашивал список на каждую букву — 44 запроса подряд
// и «Ничего не найдено». После сбоя ждём 15 секунд (столько просит сервер) и честно пишем, что список не загрузился.
let groupsFailed = null;
const GROUPS_RETRY_MS = 15000;
function ensureGroups() {
  const institution = state.institution;
  if (state.groups.length) return Promise.resolve();
  if (groupsLoading?.institution === institution) return groupsLoading.promise;
  if (groupsFailed?.institution === institution && Date.now() - groupsFailed.at < GROUPS_RETRY_MS) return Promise.resolve();
  groupsLoading?.controller.abort();
  const request = { institution, controller: new AbortController(), promise: null };
  groupsLoading = request;
  request.promise = api("groups", { institution }, request.controller.signal)
    .then(data => {
      if (state.institution !== institution || request.controller.signal.aborted) return;
      state.groups = (data.groups || []).map(g => ({ name: g.name, institute: g.institute, course: g.course }));
      groupsFailed = null;
      searchInput.dispatchEvent(new Event("input"));
    })
    .catch(() => {
      // Не критично: остальные экраны работают без списка. Повтор — не раньше чем через 15 секунд.
      if (request.controller.signal.aborted || state.institution !== institution) return;
      groupsFailed = { institution, at: Date.now() };
      searchInput.dispatchEvent(new Event("input"));
    })
    .finally(() => { if (groupsLoading === request) groupsLoading = null; });
  return request.promise;
}

const searchInput = document.getElementById("group-search");
searchInput.addEventListener("focus", ensureGroups);
searchInput.addEventListener("input", () => {
  ensureGroups();
  const q = searchInput.value.trim().toLowerCase();
  const list = q ? state.groups.filter(g => g.name.toLowerCase().includes(q)).slice(0, 12) : state.groups.slice(0, 8);
  document.getElementById("group-results").innerHTML = list.map(g => `
    <div class="card compact row between" data-group="${esc(g.name)}" style="margin-bottom:7.5px">
      <div class="grow"><div class="strong">${esc(g.name)}</div><div class="muted" data-tr="s">${esc([g.institute, g.course ? g.course + " курс" : ""].filter(Boolean).join(" · "))}</div></div>
      ${state.group === g.name ? '<span class="badge ok">Выбрана</span>' : '<span class="tertiary">Выбрать</span>'}
    </div>`).join("") || (!state.groups.length && groupsFailed?.institution === state.institution
      ? '<div class="muted">Список групп сейчас не загрузился — сайт вуза не отвечает. Попробуйте через минуту.</div>'
      : '<div class="muted">Ничего не найдено</div>');
  document.querySelectorAll("[data-group]").forEach(el => el.addEventListener("click", () => chooseGroup(el.dataset.group)));
});

async function chooseGroup(name) {
  if (state.group === name) {
    const context = scheduleContext();
    if (failedGroupSave === context) return saveGroupSelection(name, context);
    return;
  }
  state.group = name;
  rememberGroup(name);
  resetSchedule();
  const context = scheduleContext();
  renderProfile(); searchInput.dispatchEvent(new Event("input"));
  renderHome(); renderSchedule(); renderStudy();
  toast(`Группа ${name} выбрана`);
  loadNotes();
  // Сохранение общей настройки не блокирует расписание (его запрос уже содержит группу).
  saveGroupSelection(name, context);
  await Promise.all([loadWeek(), loadExams()]);
}

let groupSave = Promise.resolve();
let pendingGroupSaves = 0;
let failedGroupSave = null;
function saveGroupSelection(name, context) {
  pendingGroupSaves++;
  groupSave = groupSave.then(async () => {
    if (scheduleContext() !== context) return;
    try {
      await api("group", { group: name, institution: state.institution });
      if (failedGroupSave === context) failedGroupSave = null;
    } catch (error) {
      if (scheduleContext() !== context) return;
      failedGroupSave = context;
      toast(error.message || "Группа выбрана для просмотра. Нажмите на неё ещё раз, чтобы сохранить.");
    }
  }).finally(() => { pendingGroupSaves--; });
  return groupSave;
}

async function unlink() {
  try {
    await api("unlink", {});
    state.link = { state: "notLinked" };
    renderProfile();
    toast("Привязка удалена");
  } catch (e) { toast("Не удалось удалить привязку"); }
}

let sessionLoading = null;
let sessionRefreshedAt = 0;
function showConnectionError(error) {
  const banner = document.getElementById("session-connection");
  if (!banner) return;
  banner.hidden = !error;
  document.getElementById("session-connection-message").textContent = error
    ? error.message || "Не удалось подключиться к Timora."
    : "";
}
document.getElementById("session-connection-retry")?.addEventListener("click", async event => {
  const button = event.currentTarget;
  button.disabled = true;
  try { await refreshSession(); }
  finally { button.disabled = false; }
});
function refreshSession() {
  if (sessionLoading) return sessionLoading;
  const context = scheduleContext();
  const selectionPending = pendingGroupSaves > 0;
  sessionLoading = (async () => {
    try {
      const params = new URLSearchParams(location.search);
      const hashParams = new URLSearchParams(location.hash.replace(/^#/, ""));
      const startParam = tg?.initDataUnsafe?.start_param || "";
      const launchCode = params.get("code") || hashParams.get("code")
        || params.get("vk_ref_code") || (startParam.startsWith("connect_") ? "" : startParam);
      const code = launchCode === state.consumedLinkCode ? "" : launchCode;
      const data = await api("session", { code, refresh: sessionRefreshedAt > 0 });
      sessionRefreshedAt = Date.now();
      showConnectionError(null);
      state.user = data.user;
      state.link = data.link;
      applyDigest(data.digest);
      applyBotKeys(data.botKeyboard);
      applyChangeAlerts(data.changeAlerts);
      // Галочка преподавателя — сразу из сессии; приглашения подтянет профиль.
      teacherProfile.verified = !!data.teacherVerified;
      renderTeacherProfile();
      applyBanners(data.banners, data.adsOff, data.rotateSeconds);
      applyRoles(data.roles);
      openConnectFromLink();
      renderMaintenance(data.maintenance);
      state.profile = data.profile || null;
      // Имя и группа берутся из общего профиля: то же, что в приложении на телефоне.
      if (state.profile?.firstName) state.user.firstName = state.profile.firstName;
      if (state.profile?.lastName) state.user.lastName = state.profile.lastName;
      const sharedGroup = state.profile?.group || data.group;
      const sharedInstitution = data.sync?.institution || state.profile?.institution || data.institution || "sibsutis";
      // Общий профиль может измениться в боте. Пока студент выбирает новую группу, ждём его выбора.
      if (!selectionPending && !pendingGroupSaves && scheduleContext() === context) {
        const previousInstitution = state.institution;
        const updateInstitution = data.sync?.institution && state.institutions.some(i => i.id === sharedInstitution)
          && (!state.institution || !!state.group && !!sharedGroup);
        if (updateInstitution && state.institution !== sharedInstitution) adoptInstitution(sharedInstitution);
        if (sharedGroup && state.institution === sharedInstitution &&
            (state.group !== sharedGroup || previousInstitution !== state.institution)) {
          if (previousInstitution !== state.institution) {
            state.groups = [];
            groupsLoading?.controller.abort();
            groupsLoading = null;
            cancelGrades();
            state.grades = [];
          }
          resetSchedule();
          state.group = sharedGroup;
          rememberGroup(sharedGroup);
          loadWeek();
          loadExams();
        }
      }
      // Из профиля приходит только логин и признак сохранённого пароля.
      const credentialInstitution = data.eios?.institution || "sibsutis";
      if (data.eios?.login && state.institution === credentialInstitution) {
        if (gradesRequest && data.eios.login !== gradesRequest.accountLogin) cancelGrades();
        // connected обязательно: без него мини-апп рисовал форму входа заново, и
        // это выглядело как «выкинуло из ЭИОС при каждом заходе».
        state.eios = { ...state.eios, login: data.eios.login, saved: !!data.eios.saved,
          institution: credentialInstitution, connected: true };
        // Пароль в браузер не приходит: если он сохранён на сервере, оценки
        // грузятся запросом без пароля — сервер подставит его сам.
        // Пока вуз не выбран (или у него нет ЭИОС), оценки не запрашиваем:
        // на экране выбора это лишний запрос и всплывающее уведомление.
        if (data.eios.saved && state.institution && institutionHas("grades") && !state.grades.length) loadGrades(true, true);
      }
      if (data.linkedDevice) {
        state.consumedLinkCode = code;
        toast("Привязка к приложению завершена");
      }
      // Группа уже известна: заметки к парам (если включены или уже есть в аккаунте).
      applyNotesCount(Number(data.notesCount) || 0);
      state.connected = data.connected || {};
      applySync(data.sync);
      renderProfile(); renderHome();
      openCertificatesFromLink();
    } catch (e) {
      state.link = { state: "unavailable" };
      showConnectionError(e);
      renderProfile();
    }
  })().finally(() => { sessionLoading = null; });
  return sessionLoading;
}



// ── Карта студента ─────────────────────────────────────────────────────────
// map.js весит 18 КБ и нужен лишь на двух экранах из пяти, а грузился при каждом
// открытии мини-аппа. Теперь подключаем его по требованию — старт становится легче.
let mapModule = null;
function ensureMapModule() {
  if (window.createTimoraMap) return Promise.resolve(true);
  if (mapModule) return mapModule;
  mapModule = new Promise(resolve => {
    const script = document.createElement("script");
    // Тот же номер версии, что у app.js — берём из его собственного адреса.
    // Именно наш app.js: подстрока "app.js" есть и у telegram-web-app.js.
    const own = [...document.scripts].find(x => /(^|\/)app\.js\?/.test(x.getAttribute("src") || ""));
    const version = (own?.getAttribute("src") || "").match(/\?v=\d+/);
    script.src = "map.js" + (version ? version[0] : "");
    script.async = false;
    script.onload = () => resolve(true);
    script.onerror = () => { mapModule = null; resolve(false); };   // без карты остальное работает
    document.body.appendChild(script);
  });
  return mapModule;
}


const mapState = { ready: false, mode: "foot", from: null, to: null, route: null };

let mapDataLoading = null;
let mapDataReady = false;
function loadMapData() {
  if (mapDataReady) return Promise.resolve();
  if (mapDataLoading) return mapDataLoading;
  mapDataLoading = (async () => {
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 20000);
    try {
      const [placesResult, cityResult] = await Promise.allSettled([
        api("places", {}),
        fetch("/app/data/novosibirsk.geojson", { signal: controller.signal }).then(response => {
          if (!response.ok) throw new Error("Map unavailable");
          return response.json();
        }),
      ]);
      if (placesResult.status === "fulfilled") {
        const data = placesResult.value;
        state.places = data.items || [];
        state.city = data.city || null;
      }
      if (cityResult.status === "fulfilled") {
        state.cityFeatures = cityResult.value.features || [];
      }
      mapDataReady = placesResult.status === "fulfilled" && cityResult.status === "fulfilled";
    } catch (e) {
      state.places = state.places || [];
    } finally {
      clearTimeout(timeout);
    }
    renderPlaceControls();
  })().finally(() => { mapDataLoading = null; });
  return mapDataLoading;
}

/// Основной кампус: корпуса и общежития рядом друг с другом.
/// Дальние объекты (КТИ на Выборной, соцзащита в другом районе) в превью не попадают,
/// иначе масштаб уезжает и подписи корпусов не читаются.
function campusCluster(places) {
  const core = places.filter(p => p.type === "building" || p.type === "dormitory");
  if (core.length < 2) return core;
  const lats = core.map(p => p.lat).sort((a, b) => a - b);
  const lons = core.map(p => p.lon).sort((a, b) => a - b);
  const midLat = lats[Math.floor(lats.length / 2)];
  const midLon = lons[Math.floor(lons.length / 2)];
  return core.filter(p => Math.abs(p.lat - midLat) < 0.02 && Math.abs(p.lon - midLon) < 0.03);
}

async function initMap() {
  if (mapState.ready) return;
  const canvas = document.getElementById("map-canvas");
  if (!canvas) return;
  const [loaded] = await Promise.all([ensureMapModule(), loadMapData()]);
  if (!loaded || mapState.ready) return;
  TimoraMap.attach(canvas);
  TimoraMap.setData({ features: state.cityFeatures || [], places: state.places || [], city: state.city });
  TimoraMap.onSelect = place => {
    if (!place) return;
    if (!mapState.from) { setEndpoint("from", place.id); }
    else { setEndpoint("to", place.id); }
    toast(place.name);
  };
  // Стартовый вид — кампус.
  const campus = campusCluster(state.places || []);
  if (campus.length) TimoraMap.fit(campus.map(p => [p.lat, p.lon]), 120);
  mapState.ready = true;
}

function renderPlaceControls() {
  const places = state.places || [];
  const options = places.map(p => `<option value="${esc(p.id)}" data-tr="s">${esc(p.name)}</option>`).join("");
  const from = document.getElementById("route-from");
  const to = document.getElementById("route-to");
  if (from && to) {
    from.innerHTML = `<option value="">Моё местоположение</option>` + options;
    to.innerHTML = `<option value="">Выберите точку</option>` + options;
    from.onchange = () => setEndpoint("from", from.value);
    to.onchange = () => setEndpoint("to", to.value);
  }
  renderPlaceList("");
}

function setEndpoint(which, id) {
  const place = (state.places || []).find(p => p.id === id) || null;
  mapState[which] = place;
  const select = document.getElementById(which === "from" ? "route-from" : "route-to");
  if (select) select.value = place ? place.id : "";
  TimoraMap.setEndpoints(mapState.from, mapState.to);
  if (place) TimoraMap.focus(place.lat, place.lon);
}

function renderPlaceList(query) {
  const box = document.getElementById("place-list");
  if (!box) return;
  const q = (query || "").trim().toLowerCase();
  const list = (state.places || []).filter(p =>
    !q || `${p.name} ${p.address || ""} ${p.typeTitle || ""}`.toLowerCase().includes(q));
  box.innerHTML = list.length ? list.map(p => `
    <div class="card compact row between" data-place="${esc(p.id)}" style="margin-bottom:7.5px">
      <div class="grow">
        <div class="strong nowrap" data-tr="s">${esc(p.name)}</div>
        <div class="muted nowrap">${esc([p.typeTitle, p.address].filter(Boolean).join(" · "))}</div>
      </div>
      <span class="tertiary">Маршрут ›</span>
    </div>`).join("") : '<div class="muted">Ничего не найдено</div>';
  box.querySelectorAll("[data-place]").forEach(el => el.addEventListener("click", () => {
    setEndpoint("to", el.dataset.place);
    buildRoute();
    window.scrollTo({ top: 0, behavior: "smooth" });
  }));
}

async function buildRoute() {
  const to = mapState.to;
  if (!to) { toast("Выберите, куда идти"); return; }

  let from = mapState.from;
  if (!from) {
    const position = await currentPosition();
    if (!position) { toast("Не удалось определить местоположение — выберите точку «Откуда»"); return; }
    from = { id: "me", name: "Моё местоположение", lat: position.lat, lon: position.lon, type: "transport" };
  }

  const box = document.getElementById("route-result");
  box.innerHTML = `<div class="muted" style="margin-top:10.5px">Строим маршрут…</div>`;
  try {
    const route = await api("route", {
        from_lat: from.lat, from_lon: from.lon,
        to_lat: to.lat, to_lon: to.lon, mode: mapState.mode,
    });
    mapState.route = route;
    TimoraMap.setRoute(route);
    TimoraMap.fit(route.geometry);
    const minutes = Math.max(1, Math.round(route.duration / 60));
    const km = route.distance >= 1000 ? (route.distance / 1000).toFixed(1) + " км" : route.distance + " м";
    box.innerHTML = `
      <div class="routeline">
        <div class="big">${minutes} мин</div>
        <div class="muted">${km} · ${esc(from.name)} → ${esc(to.name)}</div>
      </div>
      ${route.engine === "straight" ? '<div class="muted" style="margin-top:5px">Маршрутизатор недоступен — показано прямое направление.</div>' : ""}
      <div class="applinks">
        <a href="${route.links.twogis}" target="_blank" rel="noopener">2ГИС</a>
        <a href="${route.links.yandex}" target="_blank" rel="noopener">Яндекс.Карты</a>
        <a href="${route.links.google}" target="_blank" rel="noopener">Google Maps</a>
        <a href="${route.links.apple}" target="_blank" rel="noopener">Apple Карты</a>
      </div>`;
  } catch (e) {
    box.innerHTML = `<div class="muted" style="margin-top:10.5px">Не удалось построить маршрут. Попробуйте ещё раз.</div>`;
  }
}

function currentPosition() {
  return new Promise(resolve => {
    if (!navigator.geolocation) { resolve(null); return; }
    navigator.geolocation.getCurrentPosition(
      p => resolve({ lat: p.coords.latitude, lon: p.coords.longitude }),
      () => resolve(null),
      { timeout: 8000, maximumAge: 60000 }
    );
  });
}

document.getElementById("map-back")?.addEventListener("click", () => showTab("profile"));
document.getElementById("map-in")?.addEventListener("click", () => window.TimoraMap?.zoomBy(0.6));
document.getElementById("map-out")?.addEventListener("click", () => window.TimoraMap?.zoomBy(-0.6));
document.getElementById("route-build")?.addEventListener("click", buildRoute);
document.getElementById("place-search")?.addEventListener("input", e => renderPlaceList(e.target.value));
document.getElementById("map-locate")?.addEventListener("click", async () => {
  const position = await currentPosition();
  if (!position) { toast("Местоположение недоступно"); return; }
  TimoraMap.focus(position.lat, position.lon, 16);
});
document.querySelectorAll("[data-mode]").forEach(button => button.addEventListener("click", () => {
  mapState.mode = button.dataset.mode;
  document.querySelectorAll("[data-mode]").forEach(b => b.classList.toggle("active", b === button));
  if (mapState.to) buildRoute();
}));

// ── Старт ──────────────────────────────────────────────────────────────────

/* Экран рисуется один раз, а время идёт: без пересчёта подпись «через 5 мин»
   так и висела до перезагрузки и никогда не превращалась в «Идёт сейчас».
   Проверяем раз в 20 секунд и перерисовываем только при смене минуты —
   лишние перерисовки на слабом телефоне заметны. */
let lastRenderedClock = "";
let lastScheduleDay = key(startOfToday());
let clockStarted = false;
let clockTimer = 0;

function rollScheduleDay(today) {
  const day = key(today);
  if (day === lastScheduleDay) return false;
  const followedToday = key(state.selectedDate) === lastScheduleDay;
  lastScheduleDay = day;
  state.att = null;
  if (followedToday) {
    state.selectedDate = today;
    state.weekStart = mondayOf(today);
  }
  return true;
}

function tickClock() {
  clearTimeout(clockTimer);
  clockTimer = 0;
  if (document.hidden) return;
  window.TimoraHolidays?.refreshDate();
  const today = startOfToday();
  const rolled = rollScheduleDay(today);
  const clock = `${lastScheduleDay}|${nowMinutes()}|${state.institution}|${state.group}`;
  if (clock !== lastRenderedClock) {
    lastRenderedClock = clock;
    const home = document.getElementById("screen-home")?.classList.contains("active");
    const schedule = document.getElementById("screen-schedule")?.classList.contains("active");
    if (rolled && state.group && (home || schedule && sameDay(state.selectedDate, today))) loadDay(today);
    if (home) { renderHome(); loadMyAttendance(); }
    if (schedule) renderSchedule();
  }
  clockTimer = setTimeout(tickClock, 60000 - Date.now() % 60000);
}

function startClock() {
  if (clockStarted) return;
  clockStarted = true;
  tickClock();
  document.addEventListener("visibilitychange", () => {
    if (!document.hidden) {
      tickClock();
      if (INIT && Date.now() - sessionRefreshedAt > 60_000) refreshSession();
    }
    else {
      clearTimeout(clockTimer);
      flushScheduleCache();
    }
  });
  window.addEventListener("pagehide", flushScheduleCache);
}

// Размытие под таб-баром и переливы скелетонов заметно грузят видеочип в Android WebView,
// а панель и так почти непрозрачна. Там и на слабых устройствах их отключаем.
(function markLowEffects() {
  const android = /Android/i.test(navigator.userAgent || "");
  const weak = (navigator.deviceMemory && navigator.deviceMemory <= 4) ||
    (navigator.hardwareConcurrency && navigator.hardwareConcurrency <= 4);
  if (android || weak) document.documentElement.classList.add("lowfx");
})();

/* Необязательные модули — после первой отрисовки, когда браузер свободен (Kimi QA 28.10, TQA-009):
   праздничное оформление по умолчанию выключено, «Мои таблицы» и пересдачи нужны только в «Учёбе».
   Раньше эти ~70 КБ разбирались и выполнялись на каждом холодном запуске. Порядок подключения прежний;
   загрузившись, модуль догоняет то, что уже на экране. Версии — те же, что были в index.html. */
const LATE_MODULES = ["holidays.js?v=91", "sheets.js?v=86", "retakes.js?v=85", "floorplan-data.js?v=1", "floorplan.js?v=3"];

// Вуз и группа для общих таблиц группы (sheets.js): сервер добавляет к своим таблицам таблицы от старосты.
window.timoraScope = () => ({ institution: state.institution || "", group: state.group || "" });

let studyTools;
let studyToolRequest = 0;
async function openStudyTool(kind, day, lesson) {
  if (!INIT) { toast("Откройте Timora из Telegram или ВКонтакте."); return; }
  const request = ++studyToolRequest;
  const context = scheduleContext();
  try {
    if (!state.user?.id) await refreshSession();
    if (request !== studyToolRequest) return;
    if (!state.user?.id) { toast("Не удалось открыть сеанс Timora. Проверьте соединение и повторите."); return; }
    studyTools ||= import("./study-tools.mjs?v=7").then(module => module.createStudyTools({
      async api(path, body, signal, format) {
        if (body?.expectedGroup != null && pendingGroupSaves) await groupSave;
        return api(path, body, signal, format);
      },
      owner: () => `${IS_VK ? "vk" : "telegram"}:${state.user?.id || ""}`,
      selection: window.timoraScope,
    })).catch(error => {
      studyTools = undefined;
      throw new Error("Не удалось загрузить учебный раздел. Проверьте соединение и повторите.", { cause: error });
    });
    const tools = await studyTools;
    if (request !== studyToolRequest) return;
    if (lesson && context !== scheduleContext()) {
      toast("Группа изменилась. Откройте занятие из нового расписания.");
      return;
    }
    if (kind === "cards") tools.cards();
    else if (kind === "quiz") tools.quiz();
    else if (kind === "books") await tools.books();
    else if (kind === "favorites") tools.favorites();
    else if (kind === "calendar") tools.calendar(day, lesson, scheduleTz());
    else tools.lesson(day, lesson, kind === "practice");
  } catch (error) {
    if (request === studyToolRequest) toast(error.message || "Не удалось открыть раздел.");
  }
}

document.getElementById("study-cards-open")?.addEventListener("click", () => openStudyTool("cards"));
document.getElementById("study-quiz-open")?.addEventListener("click", () => openStudyTool("quiz"));
document.getElementById("textbooks-open")?.addEventListener("click", () => openStudyTool("books"));
document.getElementById("cabinet-textbooks")?.addEventListener("click", () => openStudyTool("books"));

function loadLateModules() {
  const start = () => {
    for (const src of LATE_MODULES) {
      const script = document.createElement("script");
      script.src = src;
      script.async = false;
      script.onload = () => lateModuleLoaded(src);
      (document.head || document.body).appendChild(script);
    }
  };
  if (window.requestIdleCallback) window.requestIdleCallback(start, { timeout: 2000 });
  else setTimeout(start, 300);
}

function lateModuleLoaded(src) {
  const onScreen = tab => document.getElementById(`screen-${tab}`)?.classList.contains("active");
  if (src.startsWith("holidays.js")) {
    renderHolidaySettings();
  } else if (onScreen("study")) {
    if (src.startsWith("sheets.js")) window.TimoraSheets?.load();
    if (src.startsWith("retakes.js")) window.TimoraRetakes?.load();
  }
}

async function boot() {
  if (IS_VK) {
    try {
      Promise.resolve(vkBridge?.send?.("VKWebAppInit")).then(() => applyTheme(currentTheme())).catch(() => {});
    } catch (e) { /* вне ВК Bridge недоступен */ }
    // Цвет шапки выставит applyTheme — по фактической теме ВК.
  } else {
    try {
      if (tg?.ready) tg.ready();
      else if (INIT) window.TelegramWebviewProxy?.postEvent("web_app_ready", '""');
    } catch (e) { /* браузер вне Telegram */ }
    tg?.expand?.();
    // Цвет шапки выставит applyTheme — по фактической теме Telegram.
  }

  watchTheme();
  watchHolidays();
  playEntrance(document.querySelector(".screen.active"));
  state.weekStart = mondayOf(state.selectedDate);
  renderSchedule(); renderPromo();
  startClock();

  if (!INIT && !DEV) {
    document.body.innerHTML = `<div style="padding:35.5px 21.5px">${stateCard("💬", "Откройте через Telegram или ВК", "Мини-апп работает внутри мессенджера: бот @TimoraTable_bot → «Открыть Timora», либо сообщество Timora во ВКонтакте.")}</div>`;
    return;
  }
  loadLateModules();

  // Список вузов нужен и для экрана выбора, и для «Скоро» на «Учёбе».
  // Кэш уже отрисован, поэтому обновление идёт фоном и никого не задерживает.
  loadInstitutions();
  if (!state.institution) {
    openInstitutionPicker();
    await refreshSession();          // сеанс нужен и на экране выбора: без него /groups не ответит
    return;
  }

  // Показываем сохранённое расписание и экзамены сразу — экран не пустует и не
  // «собирается» по кускам, пока идёт сеть.
  if (state.group) {
    loadScheduleCache();
    loadExamsCache();
    renderSchedule(); renderHome();
  }

  // Неделю запрашиваем ПАРАЛЛЕЛЬНО с /session и одним запросом: группа известна
  // из локальной памяти. Если сессия вернёт другую группу, устаревший ответ
  // отбросит проверка контекста внутри loadRange.
  if (state.group) { loadWeek(); loadExams(); }

  await refreshSession();

  renderProfile(); renderHome();

  renderStudy();
}

// Демо-режим (учебные данные для запуска в браузере) живёт в dev.js и грузится
// только там, где он нужен, — см. boot.js. В мессенджере этот код не скачивается.
const DEV = !INIT && (
  ["localhost", "127.0.0.1", "0.0.0.0"].includes(location.hostname) ||
  location.protocol === "file:" ||
  /[?&]dev=1\b/.test(location.search)
);

// Демо-бэкенд определён в dev.js (грузится раньше) — здесь только включаем его:
// он опирается на хелперы этого файла, поэтому вызывать себя сам не может.
if (DEV && typeof installDemoBackend === "function") installDemoBackend();

boot();
