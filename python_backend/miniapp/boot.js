/* Загрузчик мини-аппа. Подключён в <head> обычным (не отложенным) тегом и весит 2 КБ.
   Вынесен в отдельный файл намеренно: CSP запрещает inline-скрипты (script-src 'self').

   1. ВКонтакте держит свой экран загрузки, пока мини-апп не пришлёт VKWebAppInit.
      Раньше сигнал уходил только после цепочки boot.js → vk-bridge → app.js, и ВК
      заметно «висел». Теперь шлём его сразу, прямо через мост мобильного клиента.
   2. SDK мессенджера (и dev.js в демо-режиме) пишем в страницу с defer: файлы качаются
      параллельно с app.js (он тоже defer в <head>), а выполняются по порядку —
      SDK, демо-данные, приложение — сразу после разбора страницы.
   SDK берём со СВОЕГО хоста: внешние CDN (особенно telegram.org) из России медленные. */
(function () {
  var self = document.currentScript;
  // «?v=12» из собственного src — тем же номером версионирован dev.js.
  var VER = (self && (self.getAttribute("src") || "").match(/\?v=\d+/) || ["?v=1"])[0];
  var isVK = /(^|[?&])vk_user_id=/.test(location.search);

  // Необработанные ошибки JavaScript — на сервер (client_errors.py), чтобы о сломанном экране узнавать
  // не из отзывов. Не больше 5 отчётов за открытие; «Script error.» без подробностей (чужой скрипт) — шум.
  // Ни имени, ни id человека в отчёте нет; сервер ещё и вычищает из текста почту, телефоны и токены.
  var sentErrors = 0;
  // Версия — по app.js («app.js?v=92»): к моменту ошибки тег уже разобран; иначе — версия загрузчика.
  function appVersion() {
    var tag = document.querySelector('script[src^="app.js"]');
    var match = tag && (tag.getAttribute("src") || "").match(/\?v=(\d+)/);
    return "v" + (match ? match[1] : VER.replace("?v=", "") + "b");
  }
  function reportError(message, stack) {
    try {
      message = String(message || "");
      if (sentErrors >= 5 || !message || message === "Script error." || message === "Script error") return;
      sentErrors++;
      fetch("/api/mini/diag", {
        method: "POST", keepalive: true, headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ version: appVersion(), message: message.slice(0, 1500),
                               stack: String(stack || "").slice(0, 6000) }),
      }).catch(function () { /* нет сети — не страшно */ });
    } catch (e) { /* отчёт об ошибке не должен ронять страницу */ }
  }
  window.addEventListener("error", function (event) {
    if (!event || !event.message) return;   // ошибка загрузки картинки/скрипта — не исключение JS
    var where = event.filename ? " @ " + String(event.filename).split("/").pop() + ":" + event.lineno + ":" + event.colno : "";
    reportError(event.message + where, event.error && event.error.stack);
  });
  window.addEventListener("unhandledrejection", function (event) {
    var reason = event && event.reason;
    if (reason && reason.name === "AbortError") return;     // отменённый запрос — штатно
    reportError("unhandledrejection: " + (reason && (reason.message || reason)), reason && reason.stack);
  });
  // Платформа — классом на <html> до первой отрисовки: в Telegram панель вкладок крупнее.
  document.documentElement.classList.add(isVK ? "vk" : "tg");

  // Тема, выбранная в профиле, — до первой отрисовки, чтобы страница не мигала другой.
  try {
    var theme = localStorage.getItem("timora.theme");
    if (theme === "light" || theme === "dark") document.documentElement.setAttribute("data-theme", theme);
  } catch (e) { /* приватный режим */ }

  if (isVK) {
    try {
      if (window.AndroidBridge && typeof window.AndroidBridge.VKWebAppInit === "function") {
        window.AndroidBridge.VKWebAppInit("{}");
      } else if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.VKWebAppInit) {
        window.webkit.messageHandlers.VKWebAppInit.postMessage({});
      }
      // Веб-версия ВК слушает postMessage; полный vk-bridge повторит сигнал из app.js.
    } catch (e) { /* вне ВК моста нет — ничего страшного */ }
  }

  // Язык интерфейса (i18n.js): выбор в профиле → язык аккаунта Telegram или ВКонтакте → браузер.
  // Язык аккаунта известен, но не поддержан — остаётся русский, браузер тогда не спрашиваем.
  var LANGS = { ru: 1, en: 1, kk: 1, be: 1, hi: 1, zh: 1 };
  function langOf(code) {
    code = String(code || "").toLowerCase().split(/[-_]/)[0];
    if (code === "kz") code = "kk";
    return LANGS[code] ? code : "";
  }
  var lang = "";
  try { lang = langOf(localStorage.getItem("timora.lang")); } catch (e) { /* хранилище недоступно */ }
  if (!lang) {
    var account = "";
    try {
      if (isVK) {
        account = decodeURIComponent((location.search.match(/[?&]vk_language=([^&]*)/) || [])[1] || "");
      } else {
        var initData = new URLSearchParams(location.hash.slice(1)).get("tgWebAppData");
        var user = initData && new URLSearchParams(initData).get("user");
        account = (user && JSON.parse(user).language_code) || "";
      }
    } catch (e) { /* нет данных запуска — спросим браузер */ }
    if (account) {
      lang = langOf(account) || "ru";
    } else {
      var wanted = navigator.languages || [navigator.language];
      for (var w = 0; w < wanted.length && !lang; w++) lang = langOf(wanted[w]);
    }
  }
  lang = lang || "ru";
  window.TIMORA_LANG = lang;
  if (lang !== "ru") {
    document.documentElement.lang = lang;
    // Пока словарь не применён, страницу не показываем (не дольше 1,5 с — на случай сбоя загрузки).
    document.documentElement.classList.add("i18n-pending");
    setTimeout(function () { document.documentElement.classList.remove("i18n-pending"); }, 1500);
  }

  var isDev = /[?&]dev=1\b/.test(location.search) ||
    ["localhost", "127.0.0.1", "0.0.0.0"].indexOf(location.hostname) >= 0;
  var scripts = [isVK ? "vk-bridge.min.js?v=1" : "telegram-web-app.js?v=1"];
  // Демо-данные подменяют fetch, поэтому идут ДО app.js — и только вне мессенджера.
  if (isDev) scripts.push("dev.js" + VER);
  scripts.push("i18n.js" + VER);
  if (lang !== "ru") scripts.push("i18n/" + lang + ".js" + VER);
  for (var i = 0; i < scripts.length; i++) {
    document.write('<script src="' + scripts[i] + '" defer><\/script>');
  }
})();
