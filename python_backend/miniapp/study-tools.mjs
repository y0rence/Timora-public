const PDF_LIMIT = 24 * 1024 * 1024;
const QUIZ_PDF_LIMIT = 6 * 1024 * 1024;
const CACHE_AGE = 30 * 24 * 60 * 60 * 1000;
const PDF_ASSETS = new URL("./pdfjs/", import.meta.url);

let database;
function libraryDB() {
  return database ||= new Promise((resolve, reject) => {
    const request = indexedDB.open("timora-library", 1);
    request.onupgradeneeded = () => {
      const db = request.result;
      db.createObjectStore("books", { keyPath: ["owner", "id"] }).createIndex("owner", "owner");
      db.createObjectStore("files");
    };
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
  }).catch(error => { database = undefined; throw error; });
}

async function library(stores, mode, work) {
  const db = await libraryDB();
  return new Promise((resolve, reject) => {
    const transaction = db.transaction(stores, mode);
    const request = work(transaction);
    transaction.oncomplete = () => resolve(request?.result);
    transaction.onabort = () => reject(transaction.error || new Error("Хранилище недоступно."));
  });
}

const metadata = owner => library(["books"], "readonly", tx => tx.objectStore("books").index("owner").getAll(owner));
const pdfFile = book => library(["files"], "readonly", tx => tx.objectStore("files").get([book.owner, book.id]));

function saveBook(book, file) {
  return library(file ? ["books", "files"] : ["books"], "readwrite", tx => {
    if (file) tx.objectStore("files").put(file, [book.owner, book.id]);
    tx.objectStore("books").put(book);
  });
}

function deleteBook(book, cacheOnly = false) {
  return library(cacheOnly ? ["files"] : ["books", "files"], "readwrite", tx => {
    tx.objectStore("files").delete([book.owner, book.id]);
    if (!cacheOnly) tx.objectStore("books").delete([book.owner, book.id]);
  });
}

function node(tag, text, className) {
  const result = document.createElement(tag);
  if (text) result.textContent = text;
  if (className) result.className = className;
  return result;
}

export function parseCards(text) {
  return text.split(/\r?\n/).map(line => line.trim()).filter(Boolean).map(line => {
    const separator = /\t|\s+[—–-]\s+/.exec(line);
    if (!separator) throw new Error("Разделите слово и перевод тире или табуляцией в каждой строке.");
    const word = line.slice(0, separator.index).trim();
    const translation = line.slice(separator.index + separator[0].length).trim();
    if (!word || !translation || word.length > 500 || translation.length > 500) {
      throw new Error("Заполните слово и перевод. Максимум 500 символов на поле.");
    }
    return { word, translation };
  });
}

export function lessonRequest(day, lesson, selection) {
  return { lesson: `${day}|${lesson.start}|${Array.from(lesson.name).slice(0, 350).join("")}`,
    expectedInstitution: selection.institution, expectedGroup: selection.group };
}

export function calendarText(day, lessons, timeZone) {
  const formatter = new Intl.DateTimeFormat("en-CA", { timeZone, year: "numeric", month: "2-digit", day: "2-digit",
    hour: "2-digit", minute: "2-digit", hourCycle: "h23" });
  const stamp = date => date.toISOString().replace(/[-:]|\.\d{3}(?=Z$)/g, "");
  const now = stamp(new Date());
  const escape = value => String(value || "").replace(/\\/g, "\\\\").replace(/\r\n|[\r\n]/g, "\\n").replace(/[;,]/g, "\\$&");
  function localTime(date, time) {
    const civil = new Date(`${date}T${time}:00Z`);
    if (!Number.isFinite(civil.valueOf())) return null;
    const parts = Object.fromEntries(formatter.formatToParts(civil).map(part => [part.type, Number(part.value)]));
    const atZone = Date.UTC(parts.year, parts.month - 1, parts.day, parts.hour, parts.minute);
    return new Date(2 * civil.valueOf() - atZone);
  }
  const events = [];
  for (const lesson of lessons) {
    if (lesson.status === "canceled") continue;
    const start = localTime(day, lesson.start);
    const end = lesson.end ? localTime(day, lesson.end) : null;
    if (!start || (lesson.end && (!end || end <= start))) continue;
    const key = `${stamp(start)}|${lesson.name}|${lesson.room || ""}`;
    let hash = 0;
    for (const char of key) hash = (Math.imul(31, hash) + char.codePointAt(0)) >>> 0;
    events.push("BEGIN:VEVENT", `UID:${stamp(start)}-${hash.toString(16)}@mytimora.ru`, `DTSTAMP:${now}`,
      `DTSTART:${stamp(start)}`, ...(end ? [`DTEND:${stamp(end)}`] : []), `SUMMARY:${escape(lesson.name)}`,
      `LOCATION:${escape(lesson.room)}`, "END:VEVENT");
  }
  if (!events.length) return "";
  const encoder = new TextEncoder();
  function fold(line) {
    let result = "", count = 0;
    for (const char of line) {
      const bytes = encoder.encode(char).length;
      if (count + bytes > 75) { result += "\r\n "; count = 1; }
      result += char;
      count += bytes;
    }
    return result;
  }
  return ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Timora//Schedule//RU", ...events, "END:VCALENDAR", ""]
    .map(fold).join("\r\n");
}

function id() {
  return Array.from(crypto.getRandomValues(new Uint8Array(16)), value => value.toString(16).padStart(2, "0")).join("");
}

async function encodePDF(file, limit) {
  if (!file || file.size === 0 || file.size > limit ||
      await file.slice(0, 5).text() !== "%PDF-") {
    throw new Error(`Выберите PDF размером до ${limit / 1024 / 1024} МБ.`);
  }
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(String(reader.result).split(",")[1]);
    reader.onerror = () => reject(new Error("Не удалось прочитать файл."));
    reader.readAsDataURL(file);
  });
}

export function createStudyTools({ api, owner, selection }) {
  const dialog = node("dialog", "", "study-dialog");
  const header = node("header", "", "row between");
  const title = node("h2");
  const body = node("div", "", "study-dialog-body");
  const message = node("div", "", "study-feedback");
  message.setAttribute("aria-live", "polite");
  dialog.setAttribute("aria-label", "Учебные материалы");
  document.body.append(dialog);
  let view;
  let previousFocus;
  const nativeDialog = typeof dialog.showModal === "function" && typeof dialog.close === "function";

  function close() {
    view?.abort();
    if (nativeDialog) dialog.close();
    else {
      dialog.removeAttribute("open");
      previousFocus?.focus?.({ preventScroll: true });
    }
  }

  function show(heading, back) {
    view?.abort();
    view = new AbortController();
    title.textContent = heading;
    header.replaceChildren();
    if (back) header.append(button("‹ Назад", back));
    header.append(title, button("✕", close, "Закрыть"));
    body.replaceChildren();
    message.textContent = "";
    dialog.replaceChildren(header, message, body);
    if (!dialog.hasAttribute("open")) {
      previousFocus = document.activeElement;
      if (nativeDialog) dialog.showModal();
      else {
        dialog.setAttribute("open", "");
        dialog.setAttribute("role", "dialog");
        header.lastElementChild?.focus();
      }
    }
    body.scrollTop = 0;
    return view.signal;
  }

  dialog.addEventListener("close", () => { if (!dialog.open) view?.abort(); });
  if (!nativeDialog) dialog.addEventListener("keydown", event => {
    if (event.key === "Escape") { event.preventDefault(); close(); }
  });
  function button(label, action, accessibleLabel) {
    const result = node("button", label, "secondary");
    result.type = "button";
    if (accessibleLabel) result.setAttribute("aria-label", accessibleLabel);
    result.addEventListener("click", action);
    return result;
  }
  function run(label, work, { pending = label, signal = view.signal } = {}) {
    return button(label, async event => {
      const control = event.currentTarget;
      if (signal.aborted || control.disabled) return;
      control.disabled = true;
      control.textContent = pending;
      control.setAttribute("aria-busy", "true");
      message.textContent = "";
      try { await work(signal); }
      catch (error) { if (!signal.aborted) message.textContent = error.message || "Повторите попытку."; }
      finally {
        control.disabled = false;
        control.textContent = label;
        control.removeAttribute("aria-busy");
      }
    });
  }

  async function books() {
    const signal = show("Мои учебники");
    const actor = owner();
    const { institution, group: selectedGroup } = selection();
    const scope = { expectedInstitution: institution, expectedGroup: selectedGroup };
    const local = node("section", "", "study-items");
    const group = node("section", "", "study-items");
    body.append(button("＋ Добавить PDF", () => bookForm(false)), node("h3", "Личные"), local,
      node("h3", "Учебники группы"), group);
    local.append(node("p", "Загрузка…"));
    group.append(node("p", "Загрузка…"));
    const stored = metadata(actor);
    stored.then(items => {
      if (signal.aborted) return;
      const personal = items.filter(book => !book.shared);
      local.replaceChildren(...(personal.length ? personal.map(book => bookRow(book)) : [node("p", "Учебников пока нет.")]));
      for (const book of items.filter(item => item.shared && item.lastUsed < Date.now() - CACHE_AGE)) {
        deleteBook(book, true).catch(() => {});
      }
    }).catch(() => {
      if (!signal.aborted) local.replaceChildren(node("p", "Хранилище учебников недоступно."));
    });
    try {
      const data = await api("textbooks/list", scope, signal);
      const items = await stored.catch(() => []);
      if (signal.aborted) return;
      group.replaceChildren();
      if (data.canPublish) group.append(button("＋ Загрузить для группы", () => bookForm(true, undefined, scope)));
      if (!data.items.length) group.append(node("p", "Староста пока не загрузил учебники."));
      for (const book of data.items) {
        const key = `group-${book.id}`;
        const saved = items.find(item => item.id === key);
        group.append(bookRow({ ...saved, owner: actor, id: key, title: book.title, shared: true }, data.canPublish, scope));
      }
    } catch (error) {
      if (!signal.aborted) group.replaceChildren(node("p", error.message), button("Повторить", books));
    }
  }

  function bookRow(book, canRemove = false, scope) {
    const row = node("div", "", "row between study-item");
    row.append(button(book.title, () => read(book, scope)));
    if (!book.shared) row.append(button("Переименовать", () => bookForm(false, book)));
    if (!book.shared || canRemove) row.append(button("Удалить", () => {
      const signal = show("Удалить учебник?", books);
      body.append(node("p", book.title), run("Удалить", async () => {
        if (book.shared) await api("textbooks/remove", { ...scope, id: book.id.slice(6) }, signal);
        await deleteBook(book).catch(error => { if (!book.shared) throw error; });
        if (!signal.aborted) books();
      }));
    }));
    return row;
  }

  function bookForm(shared, book, scope) {
    const signal = show(book ? "Переименовать" : shared ? "Учебник для группы" : "Добавить учебник", books);
    const actor = owner();
    const file = node("input");
    file.type = "file";
    file.accept = "application/pdf,.pdf";
    file.setAttribute("aria-label", "Файл PDF");
    const name = node("input");
    name.maxLength = 120;
    name.placeholder = "Название учебника";
    name.setAttribute("aria-label", name.placeholder);
    name.value = book?.title || "";
    file.addEventListener("change", () => { if (!name.value) name.value = (file.files[0]?.name || "").replace(/\.pdf$/i, "").slice(0, 120); });
    if (!book) body.append(file);
    body.append(name, run("Сохранить", async () => {
      const title = name.value.trim();
      if (!title) throw new Error("Введите название учебника.");
      if (book) await saveBook({ ...book, title });
      else if (shared) await api("textbooks/upload", { ...scope, title, pdf: await encodePDF(file.files[0], PDF_LIMIT) }, signal);
      else {
        const selected = file.files[0];
        if (!selected || selected.size > PDF_LIMIT || await selected.slice(0, 5).text() !== "%PDF-") {
          throw new Error("Выберите PDF размером до 24 МБ.");
        }
        const bytes = await selected.arrayBuffer();
        await saveBook({ owner: actor, id: id(), title, page: 1 }, bytes);
      }
      if (!signal.aborted) books();
    }));
  }

  async function read(book, scope) {
    const signal = show(book.title, books);
    body.append(node("p", "Открываем PDF…"));
    let task;
    let rendering;
    signal.addEventListener("abort", () => {
      rendering?.cancel();
      task?.destroy().catch(() => {});
    }, { once: true });
    try {
      const [pdfjs, file] = await Promise.all([
        import(new URL("pdf.min.mjs", PDF_ASSETS).href),
        (async () => {
          const expired = book.shared && book.lastUsed < Date.now() - CACHE_AGE;
          const cached = expired ? null : await pdfFile(book).catch(() => null);
          if (cached || !book.shared) return cached;
          const bytes = await api("textbooks/pdf", { ...scope, id: book.id.slice(6) }, signal, "binary");
          book.lastUsed = Date.now();
          if (!signal.aborted) await saveBook(book, bytes).catch(() => {});
          return bytes;
        })(),
      ]);
      if (!file) throw new Error("Файл учебника недоступен.");
      const bytes = file instanceof ArrayBuffer ? file : await file.arrayBuffer();
      if (signal.aborted) return;
      pdfjs.GlobalWorkerOptions.workerSrc = new URL("pdf.worker.min.mjs", PDF_ASSETS).href;
      task = pdfjs.getDocument({ data: bytes, isEvalSupported: false, useWasm: false,
        cMapUrl: new URL("cmaps/", PDF_ASSETS).href, cMapPacked: true,
        standardFontDataUrl: new URL("standard_fonts/", PDF_ASSETS).href,
        wasmUrl: new URL("wasm/", PDF_ASSETS).href });
      const pdf = await task.promise;
      if (signal.aborted) return;
      let current = Math.max(1, Math.min(book.page || 1, pdf.numPages));
      const surface = node("div", "", "study-reader-page");
      surface.tabIndex = 0;
      surface.setAttribute("aria-label", "Область чтения");
      const controls = node("div", "", "row between study-reader-nav");
      const pageInput = node("input");
      pageInput.type = "text";
      pageInput.inputMode = "numeric";
      pageInput.setAttribute("aria-label", "Страница PDF");
      const previous = button("‹", () => paint(current - 1), "Предыдущая страница");
      const next = button("›", () => paint(current + 1), "Следующая страница");
      controls.append(previous, pageInput, node("span", `из ${pdf.numPages}`), next);
      body.replaceChildren(controls, surface);
      let sequence = 0;
      let renderedPage = 0;
      async function paint(number, resize = false) {
        const opened = Math.max(1, Math.min(Math.round(number), pdf.numPages));
        if (!resize && opened === current && renderedPage === current) {
          pageInput.value = String(current);
          return;
        }
        const direction = Math.sign(opened - current);
        const token = ++sequence;
        rendering?.cancel();
        current = opened;
        pageInput.value = String(opened);
        previous.disabled = opened === 1;
        next.disabled = opened === pdf.numPages;
        message.textContent = "";
        surface.setAttribute("aria-busy", "true");
        try {
          const page = await pdf.getPage(opened);
          if (signal.aborted || token !== sequence) return;
          const width = page.getViewport({ scale: 1 }).width;
          const viewport = page.getViewport({ scale: Math.min(surface.clientWidth * 1.8, 1900) / width });
          const canvas = node("canvas", "", "study-pdf");
          canvas.setAttribute("role", "img");
          canvas.setAttribute("aria-label", `Страница ${opened} из ${pdf.numPages}`);
          canvas.width = Math.ceil(viewport.width);
          canvas.height = Math.ceil(viewport.height);
          rendering = page.render({ canvas, viewport });
          await rendering.promise;
          if (signal.aborted || token !== sequence) return;
          if (renderedPage !== opened) {
            if (renderedPage && direction) canvas.dataset.direction = direction > 0 ? "next" : "previous";
            body.scrollTop = 0;
          }
          surface.replaceChildren(canvas);
          renderedPage = opened;
          book = { ...book, page: opened, lastUsed: Date.now() };
          saveBook(book).catch(() => {});
          const adjacent = opened + (direction || 1);
          if (adjacent >= 1 && adjacent <= pdf.numPages) pdf.getPage(adjacent).catch(() => {});
        } catch (error) {
          if (!signal.aborted && token === sequence) message.textContent = "Не удалось показать страницу.";
        } finally {
          if (!signal.aborted && token === sequence) surface.setAttribute("aria-busy", "false");
        }
      }
      pageInput.addEventListener("change", () => {
        const value = pageInput.value.trim();
        if (/^[0-9]+$/.test(value) && Number.isFinite(Number(value))) paint(Number(value));
        else pageInput.value = String(current);
      });
      pageInput.addEventListener("keydown", event => {
        if (event.key === "Enter") { event.preventDefault(); pageInput.blur(); }
      });
      dialog.addEventListener("keydown", event => {
        if (event.target === pageInput || event.altKey || event.ctrlKey || event.metaKey) return;
        if (event.key !== "ArrowLeft" && event.key !== "ArrowRight") return;
        event.preventDefault();
        paint(current + (event.key === "ArrowRight" ? 1 : -1));
      }, { signal });
      let pointer;
      surface.addEventListener("pointerdown", event => {
        if (!event.isPrimary) { pointer = undefined; return; }
        if (event.button === 0 && event.clientX > 24 && event.clientX < window.innerWidth - 24) {
          pointer = { id: event.pointerId, x: event.clientX, y: event.clientY };
          surface.setPointerCapture(event.pointerId);
        }
      });
      surface.addEventListener("pointercancel", () => { pointer = undefined; });
      surface.addEventListener("pointerup", event => {
        if (event.pointerId !== pointer?.id) return;
        const dx = event.clientX - pointer.x;
        const dy = event.clientY - pointer.y;
        pointer = undefined;
        if (Math.abs(dx) >= 48 && Math.abs(dx) > Math.abs(dy) * 1.5) {
          surface.focus({ preventScroll: true });
          paint(current + (dx < 0 ? 1 : -1));
        }
      });
      let pageWidth = surface.clientWidth;
      const resize = new ResizeObserver(() => {
        if (surface.clientWidth === pageWidth || !surface.clientWidth) return;
        pageWidth = surface.clientWidth;
        paint(current, true);
      });
      resize.observe(surface);
      signal.addEventListener("abort", () => resize.disconnect(), { once: true });
      paint(current);
    } catch (error) {
      if (!signal.aborted) body.replaceChildren(node("p", error.message || "Не удалось открыть PDF."));
    }
  }

  function lesson(day, entry, direct = false) {
    const scope = lessonRequest(day, entry, selection());
    if (direct) { practiceMenu(scope, entry.name); return; }
    show(entry.name);
    body.append(node("p", [day, `${entry.start}–${entry.end}`, entry.room].filter(Boolean).join(" · ")));
    if (entry.teachers?.length) body.append(node("p", entry.teachers.join(", ")));
    body.append(button("＋ Карточки и пробный тест", () => practiceMenu(scope, entry.name, () => lesson(day, entry))));
    const favorites = readFavorites();
    const key = [entry.name, entry.type || ""].map(value => value.trim().toLowerCase()).join("|");
    const saved = favorites.some(item => item.key === key);
    body.append(run(saved ? "Убрать из избранного" : "В избранное", () => {
      const next = saved ? favorites.filter(item => item.key !== key)
        : [{ key, name: entry.name, type: entry.type, room: entry.room, teachers: entry.teachers }, ...favorites];
      saveFavorites(next);
      lesson(day, entry);
    }));
  }

  const favoriteKey = () => `timora.favorites.${JSON.stringify([owner(), selection().institution, selection().group])}`;
  function readFavorites() {
    try { return JSON.parse(localStorage.getItem(favoriteKey())) || []; }
    catch (_) { return []; }
  }
  function saveFavorites(items) {
    localStorage.setItem(favoriteKey(), JSON.stringify(items));
  }

  function favorites() {
    show("Избранные пары");
    const items = readFavorites();
    if (!items.length) body.append(node("p", "Чтобы сохранить предмет, откройте его в расписании."));
    for (const item of items) {
      const row = node("div", "", "row between study-item");
      const subject = node("div");
      subject.append(node("strong", item.name), node("p", [item.type, item.room, ...(item.teachers || [])].filter(Boolean).join(" · ")));
      row.append(subject, run("Убрать", () => {
        saveFavorites(readFavorites().filter(candidate => candidate.key !== item.key));
        favorites();
      }));
      body.append(row);
    }
  }

  function calendar(day, entries, timeZone) {
    show("Экспорт в календарь");
    const content = calendarText(day, entries, timeZone);
    if (!content) { body.append(node("p", "Нет занятий для экспорта.")); return; }
    const file = new File([content], `Timora-${day}.ics`, { type: "text/calendar" });
    body.append(run("Сохранить расписание", async () => {
      if (navigator.canShare?.({ files: [file] })) {
        try { await navigator.share({ files: [file] }); return; }
        catch (error) { if (error.name === "AbortError") return; }
      }
      const link = node("a");
      link.href = URL.createObjectURL(file);
      link.download = file.name;
      document.body.append(link);
      link.click();
      const url = link.href;
      link.remove();
      setTimeout(() => URL.revokeObjectURL(url), 10_000);
    }));
  }

  async function practiceMenu(scope, name, back) {
    const signal = show(name, back);
    const menu = () => practiceMenu(scope, name, back);
    const draftKey = `timora.study-cards.${JSON.stringify([owner(), scope.expectedInstitution, scope.expectedGroup, scope.lesson])}`;
    const list = node("div", "", "study-items");
    body.append(button("Карточки для заучивания", () => editCards(draftKey, scope, menu)),
      button("Подготовка к тесту", () => quizForm(menu)), node("h3", "Наборы группы"), list);
    list.append(node("p", "Загрузка…"));
    try {
      const params = { ...scope, metadata: true };
      const { items } = await api("study-practice/list", params, signal);
      if (signal.aborted) return;
      list.replaceChildren();
      if (!items.length) list.append(node("p", "Общих наборов пока нет."));
      items.forEach((item, index) => {
        const row = node("div", "", "row between study-item");
        row.append(run(`Набор ${index + 1}`, async () => {
          const deck = await api("study-practice/get", { ...scope, id: item.id }, signal);
          if (!signal.aborted) review(deck.cards, menu);
        }));
        if (item.canDelete) row.append(button("Удалить", () => {
          show("Удалить набор у всей группы?", menu);
          body.append(run("Удалить", async removeSignal => {
            await api("study-practice/remove", { ...scope, id: item.id }, removeSignal);
            if (!removeSignal.aborted) menu();
          }));
        }));
        list.append(row);
      });
    } catch (error) {
      if (!signal.aborted) list.replaceChildren(node("p", error.message), button("Повторить", menu));
    }
  }

  function personalCards() {
    editCards(`timora.study-cards.${JSON.stringify([owner(), "personal"])}`);
  }

  function editCards(key, scope, back) {
    show(scope ? "Карточки к занятию" : "Личные карточки", back);
    const rows = node("div", "", "study-items");
    const pairs = [];
    const bulk = node("textarea");
    bulk.placeholder = "Слово — перевод, по одной паре на строку";
    bulk.setAttribute("aria-label", "Список слов и переводов");
    bulk.rows = 4;
    let draft = {};
    try { draft = JSON.parse(localStorage.getItem(key)) || {}; } catch (_) { /* режим без хранилища */ }
    function add(word = "", translation = "") {
      const row = node("div", "", "row study-pair");
      const first = node("input"), second = node("input");
      first.value = word; second.value = translation;
      for (const [input, label] of [[first, "Слово"], [second, "Перевод"]]) {
        input.placeholder = label;
        input.setAttribute("aria-label", label);
        input.maxLength = 500;
      }
      pairs.push([first, second]);
      row.append(first, second);
      rows.append(row);
    }
    const edit = () => editCards(key, scope, back);
    function collect() {
      const manual = pairs.map(([word, translation]) => ({ word: word.value.trim(), translation: translation.value.trim() }))
        .filter(card => card.word || card.translation);
      const cards = [...manual, ...parseCards(bulk.value)];
      if (!cards.length || cards.length > 100 || cards.some(card => !card.word || !card.translation)) {
        throw new Error("Введите от 1 до 100 пар и заполните оба поля.");
      }
      const deck = { cards, id: draft.id || id() };
      try { localStorage.setItem(key, JSON.stringify(deck)); } catch (_) { /* режим без хранилища */ }
      draft = deck;
      return deck;
    }
    for (const card of (Array.isArray(draft.cards) ? draft.cards : []).slice(0, 100)) {
      if (typeof card?.word === "string" && typeof card.translation === "string") add(card.word, card.translation);
    }
    if (!pairs.length) add();
    body.append(rows, button("＋ Добавить строку", () => { if (pairs.length < 100) add(); }), bulk,
      run("Сделать карточки", () => {
        const deck = collect();
        const share = scope ? () => publish(deck, scope, edit, back) : undefined;
        review(deck.cards, edit, share);
      }));
  }

  function publish(deck, scope, edit, back) {
    show("Показать набор всей группе?", () => review(deck.cards, edit, () => publish(deck, scope, edit, back)));
    body.append(run("Показать всей группе", async signal => {
      await api("study-practice/publish", { ...scope, ...deck }, signal);
      if (!signal.aborted) back();
    }));
  }

  function review(cards, back, sharing) {
    show("Карточки", back);
    const tray = node("div", "", "study-items");
    const memory = node("input");
    memory.type = "checkbox";
    const label = node("label", "", "row study-memory");
    label.append(memory, node("span", "Режим запоминания"));
    const progress = node("p");
    const card = button("", event => {
      if (event.detail && Date.now() < ignoreClickUntil) return;
      flip();
    });
    card.className = "study-flashcard";
    const choices = node("div", "", "study-choice-row");
    const restart = button("Повторить", () => review(cards, back, sharing));
    choices.append(button("‹ Не знаю", () => grade(false)), button("Знаю ›", () => grade(true)));
    if (sharing) tray.append(button("Показать всей группе", sharing));
    tray.append(label, progress, card, choices, restart);
    body.append(tray);
    let queue = cards.slice(), known = 0, reviewed = 0, flipped = false, pointer, ignoreClickUntil = 0;
    function render() {
      card.hidden = choices.hidden = !queue.length;
      restart.hidden = !!queue.length;
      progress.textContent = queue.length
        ? (memory.checked ? `Выучено ${known} из ${cards.length}` : `${reviewed + 1} из ${cards.length}`)
        : `Знаю ${known} из ${cards.length}`;
      card.textContent = queue.length ? (flipped ? queue[0].translation : queue[0].word) : "";
    }
    function flip() { flipped = !flipped; render(); }
    function grade(correct) {
      if (!queue.length) return;
      const next = queue.shift();
      if (correct) known++;
      else if (memory.checked) queue.splice(Math.min(2, queue.length), 0, next);
      reviewed++;
      flipped = false;
      render();
    }
    memory.addEventListener("change", () => {
      queue = cards.slice();
      known = reviewed = 0;
      flipped = false;
      render();
    });
    card.addEventListener("pointerdown", event => {
      if (event.button !== 0 || !event.isPrimary) return;
      pointer = { id: event.pointerId, x: event.clientX, y: event.clientY, dragging: false };
    });
    card.addEventListener("pointermove", event => {
      if (pointer?.id !== event.pointerId) return;
      const dx = event.clientX - pointer.x;
      const dy = event.clientY - pointer.y;
      if (!pointer.dragging && Math.max(Math.abs(dx), Math.abs(dy)) >= 12) {
        if (Math.abs(dx) <= Math.abs(dy)) { pointer = undefined; return; }
        pointer.dragging = true;
        card.setPointerCapture?.(event.pointerId);
      }
      if (!pointer.dragging) return;
      const move = Math.max(-160, Math.min(160, dx));
      card.style.setProperty("--card-offset", `${move}px`);
      card.dataset.direction = move > 12 ? "right" : move < -12 ? "left" : "";
    });
    function end(event) {
      if (pointer?.id !== event.pointerId) return;
      const dx = event.clientX - pointer.x;
      const dy = event.clientY - pointer.y;
      const dragging = pointer.dragging;
      pointer = undefined;
      card.style.removeProperty("--card-offset");
      delete card.dataset.direction;
      if (event.type === "pointerup" && dragging) {
        ignoreClickUntil = Date.now() + 350;
        if (Math.abs(dx) > 65 && Math.abs(dx) > Math.abs(dy)) grade(dx > 0);
      }
    }
    card.addEventListener("pointerup", end);
    card.addEventListener("pointercancel", end);
    card.addEventListener("lostpointercapture", end);
    card.addEventListener("keydown", event => {
      if (event.key === "ArrowRight" || event.key === "ArrowLeft") {
        event.preventDefault();
        grade(event.key === "ArrowRight");
      }
    });
    render();
  }

  function quizForm(back, draft = { text: "", file: null }) {
    show("Подготовка к тесту", back);
    const text = node("textarea");
    text.placeholder = "Тема, текст или список вопросов";
    text.setAttribute("aria-label", text.placeholder);
    text.maxLength = 18000;
    text.rows = 6;
    text.value = draft.text;
    const file = node("input");
    file.type = "file";
    file.accept = "application/pdf,.pdf";
    file.setAttribute("aria-label", "PDF с материалами");
    const retained = node("p", draft.file ? `Материал: ${draft.file.name}` : "");
    retained.hidden = !draft.file;
    let selectedFile = draft.file;
    function updateFile(file) {
      selectedFile = file;
      retained.hidden = removeFile.hidden = !file;
      retained.textContent = file ? `Материал: ${file.name}` : "";
    }
    const removeFile = button("Убрать PDF", () => { file.value = ""; updateFile(null); });
    removeFile.hidden = !selectedFile;
    file.addEventListener("change", () => updateFile(file.files[0] || null));
    body.append(text, file, retained, removeFile, run("Составить тест", async signal => {
      const material = text.value.trim();
      const chosenFile = selectedFile;
      if (!material && !chosenFile) throw new Error("Введите тему или приложите PDF.");
      const pdf = chosenFile ? await encodePDF(chosenFile, QUIZ_PDF_LIMIT) : "";
      if (signal.aborted) return;
      const { questions } = await api("study-practice/quiz", { text: material, pdf }, signal);
      if (signal.aborted) return;
      if (!Array.isArray(questions) || !questions.length || questions.some(question =>
        typeof question?.prompt !== "string" || !Array.isArray(question.options) || question.options.length < 2 ||
        !question.options.every(option => typeof option === "string") ||
        !Number.isInteger(question.correct) || question.correct < 0 || question.correct >= question.options.length)) {
        throw new Error("Не удалось получить вопросы. Попробуйте составить тест ещё раз.");
      }
      quiz(questions, () => quizForm(back, { text: material, file: chosenFile }));
    }, { pending: "Составляем тест…" }));
  }

  function quiz(questions, back) {
    show("Пробный тест", back);
    let index = 0, score = 0;
    const progress = node("progress");
    progress.max = questions.length;
    progress.setAttribute("aria-label", "Прогресс теста");
    const counter = node("p");
    const section = node("div", "", "study-items");
    body.append(progress, counter, section);
    function render() {
      progress.value = index;
      const question = questions[index];
      counter.textContent = question ? `Вопрос ${index + 1} из ${questions.length}`
        // Без минимума в 1: при нуле верных ответов оценка «1 из 5» спорила с подписью «Верных ответов: 0».
        : `Подготовка: ${Math.round(score / questions.length * 5)} из 5. Верных ответов: ${score}.`;
      section.replaceChildren();
      if (!question) { section.append(button("Пройти заново", () => quiz(questions, back))); return; }
      section.append(node("h3", question.prompt));
      let answered = false;
      const answers = question.options.map((answer, option) => button(answer, () => {
        if (answered) return;
        answered = true;
        const correct = option === question.correct;
        if (correct) score++;
        progress.value = index + 1;
        answers.forEach((control, number) => {
          control.disabled = true;
          if (number === question.correct) control.dataset.result = "correct";
          else if (number === option) control.dataset.result = "wrong";
        });
        const result = node("p", correct ? "Верно" : `Верный ответ: ${question.options[question.correct]}`);
        result.setAttribute("role", "status");
        section.append(result);
        if (question.explain) section.append(node("p", question.explain));
        const next = button(index + 1 === questions.length ? "Результат" : "Следующий вопрос", () => { index++; render(); });
        section.append(next);
        next.focus({ preventScroll: true });
      }));
      section.append(...answers);
    }
    render();
  }

  return { books, lesson, favorites, calendar, cards: personalCards, quiz: () => quizForm() };
}
