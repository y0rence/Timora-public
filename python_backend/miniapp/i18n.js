/* Перевод мини-аппа (07.10.2026): русский — исходный, плюс English, Қазақша, Беларуская, हिन्दी, 中文.

   Язык выбирает boot.js: ручной выбор в профиле → язык аккаунта Telegram (language_code) или
   ВКонтакте (vk_language) → язык браузера; остальные языки — русский. Словарь языка
   (i18n/<язык>.js) грузится только для него.

   Перевод — по готовому DOM: текстовые узлы и подписи (placeholder, title, aria-label, alt)
   сверяются со словарём. Ключ — русский текст интерфейса; ключ с «{}» — шаблон (числа, имена),
   в переводе места вставок — {1}, {2}…, «{1|p}» — вставка-имя (пишется буквами языка),
   «{1|r}» — номер аудитории («а.422 (К.5)» → «a.422 (K.5)» в языках на латинице и хинди).
   Данные расписания app.js помечает атрибутом data-tr:
     p — ФИО (преподаватели, студенты): буквами языка по правилам translit.py, без сети;
     s — названия предметов, типов занятий, корпусов: сначала словарь, иначе перевод с сервера
         (translate.py), до ответа — как есть; готовые переводы хранятся на устройстве.
   На сервер уходят только эти поля — заметки, чаты и комментарии нет.
   ФИО вида «Иванов И. И.» и «Иванов Иван Иванович» узнаются и без пометки.
   Номера групп не меняются (их вводят в поиск кириллицей), номера аудиторий — латиницей в en, hi, zh.
   Новые узлы переводит MutationObserver. */
(function () {
  "use strict";
  var LANG = window.TIMORA_LANG || "ru";
  var LOCALES = { ru: "ru-RU", en: "en-GB", kk: "kk-KZ", be: "be-BY", hi: "hi-IN", zh: "zh-CN" };
  var exact = Object.create(null);
  var buckets = Object.create(null);   // шаблоны по первым двум буквам; «*» — шаблоны, начинающиеся со вставки
  var CYR = /[А-Яа-яЁё]/;
  var ATTRS = ["placeholder", "title", "aria-label", "alt"];
  var SKIP = { SCRIPT: 1, STYLE: 1, TEXTAREA: 1, CODE: 1, PRE: 1 };   // текст внутри не переводим
  var REJECT = { SCRIPT: 1, STYLE: 1, CODE: 1, PRE: 1 };              // и подписи у них тоже
  var done = typeof WeakMap === "function" ? new WeakMap() : null;
  var marks = typeof WeakMap === "function" ? new WeakMap() : null;   // data-tr: {src, out}

  function escapeRe(s) { return s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"); }

  function compile(source, target) {
    if (source.indexOf("re:") === 0) {          // готовая регулярка: «re:^(\d+) из (\d+)$» — только числа
      return { re: new RegExp(source.slice(3)), target: target, head: "*", weight: 1e6 };
    }
    var parts = source.split("{}");
    var re = new RegExp("^" + parts.map(escapeRe).join("(.+?)") + "$");
    return { re: re, target: target, head: parts[0].slice(0, 2) || "*", weight: parts.join("").length };
  }

  function lookup(text) {
    if (exact[text] !== undefined) return exact[text];
    var list = (buckets[text.slice(0, 2)] || []).concat(buckets["*"] || []);
    for (var i = 0; i < list.length; i++) {
      var m = list[i].re.exec(text);
      if (!m) continue;
      return list[i].target.replace(/\{(\d)(?:\|([pr]))?\}/g, function (_, n, flag) {
        var value = m[+n] === undefined ? "" : m[+n];
        var inner = exact[value.trim()];
        if (inner === undefined && value.trim() && value.trim() !== text) {    // вставка — тоже шаблон («2 ч 20 мин»)
          var nested = lookup(value.trim());
          if (nested !== null) inner = nested;
        }
        if (flag === "p" && inner === undefined) return person(value);   // «студент» до загрузки профиля — слово, не имя
        if (flag === "r" && inner === undefined) return room(value);
        return inner !== undefined ? value.replace(value.trim(), inner) : value;
      });
    }
    return null;
  }

  function t(text) {
    if (LANG === "ru" || text == null) return text;
    var s = String(text);
    var core = s.trim();
    if (!core || !CYR.test(core)) return s;
    var found = lookup(core);
    return found === null ? s : s.replace(core, found);
  }

  // Склонение: русская тройка форм → форма языка (в словаре есть перевод каждой формы).
  function ruForm(n, one, few, many) {
    var m100 = Math.abs(n) % 100, m10 = Math.abs(n) % 10;
    if (m100 >= 11 && m100 <= 14) return many;
    if (m10 === 1) return one;
    if (m10 >= 2 && m10 <= 4) return few;
    return many;
  }
  function plural(n, one, few, many) {
    if (LANG === "ru") return ruForm(n, one, few, many);
    if (LANG === "be") return t(ruForm(n, one, few, many));          // те же три формы
    if (LANG === "en" || LANG === "hi") return t(Math.abs(n) === 1 ? one : many);
    return t(one);                                                     // kk, zh: после числа — одна форма
  }

  // ── Имена буквами языка: те же правила, что translit.py (таблицы приходят из i18n/<язык>.js) ──
  var NT = null, TITLES = null;
  var VOWELS = "аеёиоуыэюя", IOTATED = "еёюя", HARD = "жшчцр";
  var WORD = /[а-яёәғқңөұүһіїєґў’'ʼ]+/gi;

  function is(ch, letters) { return !!ch && letters.indexOf(ch) >= 0; }
  function upper(s) { return s !== s.toLowerCase() && s === s.toUpperCase(); }

  function latin(word) {
    var whole = word.length > 1 && upper(word), out = "";
    for (var i = 0; i < word.length; i++) {
      var ch = word.charAt(i), m = NT.latin[ch.toLowerCase()];
      if (m === undefined) m = ch;
      out += !upper(ch) ? m : whole ? m.toUpperCase() : m.charAt(0).toUpperCase() + m.slice(1);
    }
    return out;
  }

  function plain(word) {
    var low = word.toLowerCase(), out = "";
    for (var i = 0; i < low.length; i++) out += NT.extra[low.charAt(i)] || low.charAt(i);
    return out.replace(/ъ/g, "ь");
  }

  function be(word) {
    var low = word.toLowerCase(), out = NT.names[low];
    if (!out) {
      var stem = low, tail = "";
      for (var k = 0; k < NT.endings.length; k++) {
        var e = NT.endings[k];
        if (low.length > e[0].length + 1 && low.slice(-e[0].length) === e[0]) {
          stem = low.slice(0, -e[0].length); tail = e[1]; break;
        }
      }
      var chars = [];
      for (var i = 0; i < stem.length; i++) {
        var ch = stem.charAt(i), prev = i ? stem.charAt(i - 1) : "";
        var nxt = i + 1 < stem.length ? stem.charAt(i + 1) : tail.charAt(0);
        if (ch === "щ") chars.push("шч");
        else if (ch === "ъ") chars.push("’");
        else if (ch === "ь" && is(prev, HARD)) continue;
        else if (ch === "и") chars.push(is(prev, HARD + "щ") ? "ы" : "і");
        else if (ch === "е" && is(prev, HARD)) chars.push("э");
        else if (ch === "ё" && is(prev, HARD)) chars.push("о");
        else if (ch === "д" && is(nxt, "еёюяиіь")) chars.push("дз");
        else if (ch === "т" && is(nxt, "еёюяиіь")) chars.push("ц");
        else if (ch === "в" && is(prev, VOWELS) && !is(nxt, VOWELS + "ь")) chars.push("ў");
        else chars.push(ch);
      }
      out = chars.join("") + tail;
    }
    if (word.length > 1 && upper(word)) return out.toUpperCase();
    return upper(word.charAt(0)) ? out.charAt(0).toUpperCase() + out.slice(1) : out;
  }

  function hi(word) {
    var s = plain(word), out = [], i = 0, n = s.length, VIRAMA = "्";
    var LONG = { "и": "ई", "у": "ऊ", "ы": "ई" };
    while (i < n) {
      var ch = s.charAt(i), last = i === n - 1;
      if (NT.cons[ch] && ch !== "й") {
        var nxt = i + 1 < n ? s.charAt(i + 1) : "";
        out.push(NT.cons[ch]);
        if (nxt === "ь") {
          var after = i + 2 < n ? s.charAt(i + 2) : "";
          if (is(after, IOTATED)) {                        // Наталья → नताल्या
            out.push(VIRAMA, after !== "е" ? NT.vow[after][0] : "ये");
            i += 3; continue;
          }
          i += 1; nxt = after; last = i === n - 1;
        }
        if (nxt && NT.vow[nxt]) {
          var fin = i + 1 === n - 1 || (i + 2 < n && s.charAt(i + 2) === "й" && i + 2 === n - 1);
          out.push(fin ? (NT.final[nxt] || NT.vow[nxt][1]) : NT.vow[nxt][1]);
          i += 2;
          if (fin && i < n && s.charAt(i) === "й" && is(nxt, "иы")) i += 1;   // Дмитрий → द्मित्री
          continue;
        }
        if (!last && nxt && nxt !== "ь") out.push(VIRAMA);  // стык согласных
        i += 1; continue;
      }
      if (ch === "й") { out.push(out.length ? "ई" : "य"); i += 1; continue; }
      if (NT.vow[ch]) {
        if (ch === "е" && (i === 0 || is(s.charAt(i - 1), VOWELS))) out.push("ये");
        else if (last && NT.final[ch] && i) out.push(LONG[ch]);
        else out.push(NT.vow[ch][0]);
        i += 1; continue;
      }
      if (ch !== "ь") out.push(ch);
      i += 1;
    }
    return out.join("");
  }

  function zh(word) {
    var low = word.toLowerCase();
    if (NT.names[low]) return NT.names[low];
    // Фамилия или отчество от известного имени: Иван-ов → 伊万诺夫, Борис-ов → 鲍里索夫.
    for (var cut = low.length - 2; cut > 2; cut--) {
      var stem = low.slice(0, cut);
      if (NT.names[stem] && is(low.charAt(cut), VOWELS)) {
        var base = NT.names[stem], last = stem.slice(-1), bare = (NT.syl[last] || {})[""] || "";
        if (last !== "н" && bare && base.slice(-bare.length) === bare) base = base.slice(0, -bare.length);
        return base + zhSyllables(last + low.slice(cut));
      }
    }
    return zhSyllables(plain(word));
  }

  function zhSyllables(s) {
    if (s.length > 3 && /(ий|ый|ей)$/.test(s)) s = s.slice(0, -1);   // Дмитрий → 德米特里
    var out = [], i = 0, n = s.length;
    function closed(at) {                                // «н» закрывает слог: дальше согласный или конец
      return at < n && s.charAt(at) === "н" && (at + 1 >= n || !is(s.charAt(at + 1), VOWELS + "ь"));
    }
    while (i < n) {
      var ch = s.charAt(i);
      if (NT.syl[ch] && ch !== "й") {
        var nxt = i + 1 < n ? s.charAt(i + 1) : "";
        if (nxt === "ь") {
          var after = i + 2 < n ? s.charAt(i + 2) : "";
          if (is(after, IOTATED + "и")) { out.push(NT.syl[ch]["и"]); i += 2; continue; }
          i += 1; nxt = after;
        }
        if (is(nxt, VOWELS)) {
          if (closed(i + 2) && NT.nasal[ch + nxt]) { out.push(NT.nasal[ch + nxt]); i += 3; continue; }
          out.push(NT.syl[ch][nxt]); i += 2; continue;
        }
        out.push(NT.syl[ch][""]); i += 1; continue;
      }
      if (ch === "й") {
        var nx = i + 1 < n ? s.charAt(i + 1) : "";
        if (is(nx, VOWELS)) { out.push(NT.syl["й"][nx]); i += 2; } else { out.push("伊"); i += 1; }
        continue;
      }
      if (is(ch, VOWELS)) {
        if (closed(i + 1) && NT.nasal[ch]) { out.push(NT.nasal[ch]); i += 2; continue; }
        out.push(ch === "е" && i === 0 ? "叶" : NT.vow[ch]); i += 1; continue;
      }
      if (ch !== "ь") out.push(ch);
      i += 1;
    }
    if (out.length > 1) {
      var lastSyl = out[out.length - 1], end = lastSyl.slice(-1);
      if (NT.final[end]) out[out.length - 1] = lastSyl.slice(0, -1) + NT.final[end];   // Иванова → 伊瓦诺娃
    }
    return out.join("");
  }

  function nameWord(word) {
    if (LANG === "en") return latin(word);
    if (LANG === "be") return be(word);
    if (LANG === "hi") return hi(word);
    if (LANG === "zh") return zh(word);
    return word;
  }

  function initial(letter) {
    if (LANG === "en" || LANG === "zh") return latin(letter);
    if (LANG === "hi") { var p = plain(letter); return NT.cons[p] || (NT.vow[p] ? NT.vow[p][0] : letter); }
    if (LANG === "be") return letter === "И" ? "І" : letter;
    return letter;
  }

  // Номер аудитории — латиницей там, где кириллицу не читают (en, hi, zh); казахский и белорусский — как есть.
  function room(value) {
    if (!NT || !NT.latin || !CYR.test(value)) return value;
    return value.replace(WORD, latin);
  }

  // ФИО, одно или несколько, с должностями: «доц. Иванов И. И.» → «Assoc. Prof. Ivanov I. I.».
  function person(text) {
    if (LANG === "ru" || !NT || !text || !CYR.test(text)) return text;
    if (!TITLES) {
      TITLES = NT.titles.map(function (p) { return [new RegExp("(?:" + p[0] + ")(?![а-яё])", "gi"), p[1]]; });
    }
    var kept = [];
    var value = String(text);
    for (var k = 0; k < TITLES.length; k++) {
      value = value.replace(TITLES[k][0], function (m) {
        var offset = arguments[arguments.length - 2], whole = arguments[arguments.length - 1];
        if (/[а-яё]/i.test(whole.charAt(offset - 1))) return m;           // часть слова — не должность
        kept.push(TITLES[k][1]);
        return "\u0000" + (kept.length - 1) + "\u0000";
      });
    }
    if (LANG !== "kk") {
      value = value.replace(/([А-ЯЁ])\./g, function (m, letter, offset, whole) {
        return /[а-яёa-z]/i.test(whole.charAt(offset - 1)) ? m : initial(letter) + ".";
      });
      value = value.replace(WORD, nameWord);
      if (LANG === "zh") value = value.replace(/([一-鿿]) (?=[一-鿿])/g, "$1·");
    }
    return value.replace(/\u0000(\d+)\u0000/g, function (_, n) { return kept[+n]; });
  }

  // ── Данные расписания: app.js помечает их атрибутом data-tr ──
  var DATA_ANY = "[data-tr]";
  function kindOf(el) { return el.getAttribute("data-tr") || ""; }

  // ФИО: «Иванов И. И.», «И. И. Иванов», «Иванов Иван Иванович», с должностями, несколько через запятую.
  var TITLE_RU = "(?:(?:доц|проф|ст\\.\\s?преп|преп|асс|зав\\.\\s?каф)\\.?,?\\s+)*";
  var SURNAME = "[А-ЯЁ][а-яё]+(?:-[А-ЯЁ][а-яё]+)?";
  var INITIALS = "[А-ЯЁ]\\.\\s?(?:[А-ЯЁ]\\.)?";
  var STRICT = TITLE_RU + "(?:" + SURNAME + "\\s+" + INITIALS + "|" + INITIALS + "\\s?" + SURNAME + "|" + SURNAME +
               "\\s+[А-ЯЁ][а-яё]+\\s+[А-ЯЁ][а-яё]+(?:вич|вна|чна|оглы|кызы|улы|қызы))";
  var LOOSE = TITLE_RU + "(?:" + SURNAME + "(?:\\s+(?:" + INITIALS + "|[А-ЯЁ][а-яё]+)){0,2}|" + INITIALS + "\\s?" + SURNAME + ")";
  var PERSON_STRICT = new RegExp("^" + STRICT + "(?:,\\s*" + STRICT + ")*$");
  var PERSON_LOOSE = new RegExp("^" + LOOSE + "(?:,\\s*" + LOOSE + ")*$");

  // ── Названия предметов с сервера (translate.py) ──
  var SUBJ = Object.create(null), asked = Object.create(null), queue = [], timer = 0;
  var STORE = "timora.tr." + LANG;
  try {
    var saved = JSON.parse(localStorage.getItem(STORE) || "{}");
    for (var key in saved) if (typeof saved[key] === "string") SUBJ[key] = saved[key];
  } catch (e) { /* хранилище недоступно — переводы придут с сервера */ }

  function persist() {
    try {
      var keys = Object.keys(SUBJ), out = {};
      for (var i = Math.max(0, keys.length - 3000); i < keys.length; i++) out[keys[i]] = SUBJ[keys[i]];
      localStorage.setItem(STORE, JSON.stringify(out));
    } catch (e) { /* нет места — не страшно */ }
  }

  function initData() {
    try {
      if (window.Telegram && Telegram.WebApp && Telegram.WebApp.initData) return Telegram.WebApp.initData;
      if (/[?&]vk_user_id=/.test(location.search)) return location.search.slice(1);
    } catch (e) { /* вне мессенджера */ }
    return "";
  }

  function want(source) {
    var a = asked[source];
    if (a && (a.n >= 3 || Date.now() - a.at < 120000)) return;     // повтор — не чаще раза в 2 минуты, до 3 раз
    asked[source] = { n: a ? a.n + 1 : 1, at: Date.now() };
    queue.push(source);
    if (!timer) timer = setTimeout(flush, 150);
  }

  function flush() {
    timer = 0;
    var batch = queue.splice(0, 60);
    if (queue.length) timer = setTimeout(flush, 500);
    if (!batch.length || typeof fetch !== "function") return;
    fetch("/api/mini/translate", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ initData: initData(), lang: LANG, texts: batch }),
    }).then(function (r) { return r.ok ? r.json() : null; }).then(function (data) {
      var items = (data && data.items) || {}, any = false;
      for (var k in items) if (typeof items[k] === "string" && items[k]) { SUBJ[k] = items[k]; any = true; }
      if (!any) return;
      persist();
      var list = document.querySelectorAll(DATA_ANY);
      for (var i = 0; i < list.length; i++) { var kind = kindOf(list[i]); if (kind === "s") applyData(list[i], kind); }
    }).catch(function () { /* сеть — повторим при следующей отрисовке */ });
  }

  function subjectOf(part) {
    var core = part.trim();
    if (!core || !CYR.test(core)) return { out: part, waiting: false };
    var ui = t(part);
    if (ui !== part) return { out: ui, waiting: false };          // «Лекция», «3 курс» — из словаря
    var found = SUBJ[core];
    if (found) return { out: part.replace(core, found), waiting: false };
    want(core);
    return { out: part, waiting: true };
  }

  function applyData(el, kind) {
    var text = el.textContent;
    var rec = marks && marks.get(el);
    if (rec && text === rec.out && !(rec.waiting && rec.parts.some(function (p) { return SUBJ[p.trim()]; }))) return;
    var src = rec && text === rec.out ? rec.src : text;
    var core = src.trim(), out = src, waiting = false, parts = [];
    if (core && CYR.test(core)) {
      if (kind === "p") {
        var ui = t(src);
        out = ui !== src ? ui : PERSON_LOOSE.test(core) || el.id === "avatar" ? src.replace(core, person(core)) : src;
      } else {
        // «Дискретная математика · Теория графов» — каждый предмет отдельно.
        parts = src.split(" · ");
        out = parts.map(function (part) {
          var r = subjectOf(part);
          waiting = waiting || r.waiting;
          return r.out;
        }).join(" · ");
      }
    }
    if (marks) marks.set(el, { src: src, out: out, parts: parts, waiting: waiting });
    if (out !== text) el.textContent = out;
  }

  function filter(node) {
    // REJECT — вместе с потомками. У <textarea> подпись (placeholder) переводим, а введённый текст — нет.
    if (node.nodeType === 1) {
      if (REJECT[node.nodeName] || node.hasAttribute("data-no-i18n")) return 2;
      var kind = kindOf(node);
      if (kind) { applyData(node, kind); translateAttrs(node); return 2; }
    }
    return 1;
  }

  function translateText(node) {
    var value = node.nodeValue;
    if (!value || !CYR.test(value) || (done && done.get(node) === value)) return;
    var next = t(value);
    if (next === value && PERSON_STRICT.test(value.trim())) next = value.replace(value.trim(), person(value.trim()));
    if (next !== value) node.nodeValue = next;
    if (done) done.set(node, next);
  }

  function translateAttrs(element) {
    for (var i = 0; i < ATTRS.length; i++) {
      var value = element.getAttribute(ATTRS[i]);
      if (value && CYR.test(value)) {
        var next = t(value);
        if (next !== value) element.setAttribute(ATTRS[i], next);
      }
    }
  }

  function translateNode(node) {
    if (node.nodeType === 3) {
      var parent = node.parentNode;
      if (!parent || parent.nodeType !== 1) return;
      var data = parent.closest && parent.closest(DATA_ANY);
      if (data) { applyData(data, kindOf(data)); return; }
      if (SKIP[parent.nodeName] || (parent.closest && parent.closest("[data-no-i18n]"))) return;
      translateText(node);
      return;
    }
    if (node.nodeType !== 1 || filter(node) === 2) return;
    translateAttrs(node);
    var walker = document.createTreeWalker(node, 5 /* элементы и текст */, { acceptNode: filter });
    for (var current = walker.nextNode(); current; current = walker.nextNode()) {
      if (current.nodeType === 3) translateText(current); else translateAttrs(current);
    }
  }

  // ── Даты по-казахски и по-белорусски там, где у браузера нет этих языков ──
  // Встроенный Chromium (Telegram Desktop, предпросмотр) без данных be/kk пишет «среда, 7 октября» или «M10 7, Wed».
  // Тогда даты в нашей локали собираем сами: день, месяц, день недели, год, время.
  var DATES = {
    kk: { months: "қаңтар ақпан наурыз сәуір мамыр маусым шілде тамыз қыркүйек қазан қараша желтоқсан",
          short: "қаң. ақп. нау. сәу. мам. мау. шіл. там. қыр. қаз. қар. жел.",
          days: "жексенбі дүйсенбі сейсенбі сәрсенбі бейсенбі жұма сенбі", dshort: "жс дс сс ср бс жм сб",
          probe: /қазан/ },
    be: { months: "студзеня лютага сакавіка красавіка мая чэрвеня ліпеня жніўня верасня кастрычніка лістапада снежня",
          short: "студз. лют. сак. крас. мая чэрв. ліп. жн. вер. кастр. ліст. снеж.",
          days: "нядзеля панядзелак аўторак серада чацвер пятніца субота", dshort: "нд пн аў ср чц пт сб",
          probe: /кастрычн/ },
  };

  function patchDates() {
    var data = DATES[LANG], locale = LOCALES[LANG];
    if (!data) return;
    try {
      if (data.probe.test(new Date(2026, 9, 7).toLocaleDateString(locale, { day: "numeric", month: "long" }))) return;
    } catch (e) { /* нет локали — подменяем */ }
    var months = data.months.split(" "), short = data.short.split(" ");
    var days = data.days.split(" "), dshort = data.dshort.split(" ");
    var two = function (n) { return (n < 10 ? "0" : "") + n; };
    var Native = Intl.DateTimeFormat;

    function parts(date, o) {
      var zoned = o.timeZone ? new Native("en-US", { timeZone: o.timeZone, year: "numeric", month: "numeric",
        day: "numeric", hour: "numeric", minute: "numeric", hourCycle: "h23", weekday: "short" }).formatToParts(date) : null;
      var get = function (type) { for (var i = 0; zoned && i < zoned.length; i++) if (zoned[i].type === type) return zoned[i].value; };
      var y = zoned ? +get("year") : date.getFullYear(), m = zoned ? +get("month") - 1 : date.getMonth();
      var d = zoned ? +get("day") : date.getDate(), h = zoned ? +get("hour") % 24 : date.getHours();
      var min = zoned ? +get("minute") : date.getMinutes();
      var wd = zoned ? ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"].indexOf(get("weekday")) : date.getDay();
      var out = [];
      var push = function (type, value) { if (out.length) out.push({ type: "literal", value: type === "time" ? " " : out[out.length - 1].type === "weekday" ? ", " : " " }); out.push({ type: type, value: value }); };
      var textMonth = o.month === "long" || o.month === "short";
      if (o.weekday) push("weekday", o.weekday === "long" ? days[wd] : dshort[wd]);
      if (textMonth) {
        if (o.day) push("day", o.day === "2-digit" ? two(d) : String(d));
        push("month", o.month === "long" ? months[m] : short[m]);
        if (o.year) push("year", o.year === "2-digit" ? String(y).slice(2) : String(y));
      } else if (o.day || o.month || o.year) {
        var nums = [];
        if (o.day) nums.push(two(d));
        if (o.month) nums.push(two(m + 1));
        if (o.year) nums.push(o.year === "2-digit" ? String(y).slice(2) : String(y));
        push("day", nums.join("."));
      }
      if (o.hour || o.minute) push("time", two(h) + ":" + two(min));
      return out;
    }

    function options(o, kind) {
      o = o || {};
      if (o.weekday || o.year || o.month || o.day || o.hour || o.minute) return o;
      var date = { day: "2-digit", month: "2-digit", year: "numeric", timeZone: o.timeZone };
      return kind === "date" ? date : kind === "time" ? { hour: "2-digit", minute: "2-digit", timeZone: o.timeZone }
        : { day: "2-digit", month: "2-digit", year: "numeric", hour: "2-digit", minute: "2-digit", timeZone: o.timeZone };
    }
    function ours(locales) { return String(Array.isArray(locales) ? locales[0] : locales || "").split("-")[0] === LANG; }
    function format(date, o) { return parts(date, o).map(function (p) { return p.value; }).join(""); }

    var nativeDate = Date.prototype.toLocaleDateString, nativeString = Date.prototype.toLocaleString;
    var nativeTime = Date.prototype.toLocaleTimeString;
    Date.prototype.toLocaleDateString = function (locales, o) {
      return ours(locales) ? format(this, options(o, "date")) : nativeDate.apply(this, arguments);
    };
    Date.prototype.toLocaleString = function (locales, o) {
      return ours(locales) ? format(this, options(o, "all")) : nativeString.apply(this, arguments);
    };
    Date.prototype.toLocaleTimeString = function (locales, o) {
      return ours(locales) ? format(this, options(o, "time")) : nativeTime.apply(this, arguments);
    };
    var Patched = function (locales, o) {
      if (!ours(locales)) return new Native(locales, o);
      var opts = options(o, "date");
      return {
        format: function (date) { return format(date === undefined ? new Date() : new Date(date), opts); },
        formatToParts: function (date) { return parts(date === undefined ? new Date() : new Date(date), opts); },
        resolvedOptions: function () { return { locale: locale, timeZone: opts.timeZone || "UTC" }; },
      };
    };
    Patched.supportedLocalesOf = Native.supportedLocalesOf;
    Intl.DateTimeFormat = Patched;
  }

  function start() {
    if (LANG === "ru") return;
    document.documentElement.lang = LANG;
    if (document.title) document.title = t(document.title);
    translateNode(document.body);
    new MutationObserver(function (records) {
      for (var i = 0; i < records.length; i++) {
        var r = records[i];
        if (r.type === "childList") {
          for (var k = 0; k < r.addedNodes.length; k++) translateNode(r.addedNodes[k]);
        } else if (r.type === "characterData") {
          translateNode(r.target);
        } else if (r.type === "attributes") {
          translateAttrs(r.target);
        }
      }
    }).observe(document.body, { subtree: true, childList: true, characterData: true,
                               attributes: true, attributeFilter: ATTRS });
    document.documentElement.classList.remove("i18n-pending");
  }

  // До app.js: первые даты он пишет сразу при запуске.
  if (LANG !== "ru") patchDates();

  // Язык → боту (/api/mini/lang): сообщения в Telegram и ВКонтакте — на том же языке. Ручной выбор в профиле
  // главнее языка аккаунта. Запрос — только когда что-то поменялось.
  function syncLang() {
    var init = initData();
    if (!init || typeof fetch !== "function") return;
    var chosen = "";
    try { chosen = localStorage.getItem("timora.lang") || ""; } catch (e) { /* хранилище недоступно */ }
    var lang = LOCALES[chosen] ? chosen : "auto";
    var mark = lang + "|" + LANG;
    try { if (localStorage.getItem("timora.lang.sent") === mark) return; } catch (e) { /* отправим ещё раз */ }
    fetch("/api/mini/lang", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ initData: init, lang: lang, auto: LANG }),
    }).then(function (r) {
      if (r.ok) try { localStorage.setItem("timora.lang.sent", mark); } catch (e) { /* не страшно */ }
    }).catch(function () { /* в следующий раз */ });
  }
  setTimeout(syncLang, 4000);

  window.I18N = {
    lang: LANG,
    locale: LOCALES[LANG] || "ru-RU",
    add: function (lang, dict) {
      if (lang !== LANG) return;
      for (var key in dict) {
        if (key.indexOf("{}") >= 0 || key.indexOf("re:") === 0) {
          var p = compile(key, dict[key]);
          var bucket = buckets[p.head] = buckets[p.head] || [];
          bucket.push(p);
          bucket.sort(function (a, b) { return b.weight - a.weight; });     // «через {} мин» раньше, чем «через {} {}»
        } else {
          exact[key] = dict[key];
        }
      }
    },
    names: function (lang, tables) { if (lang === LANG) NT = tables; },
    t: t,
    person: person,
    plural: plural,
    start: start,
  };
})();
