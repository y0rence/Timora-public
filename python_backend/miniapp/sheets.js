/* Свои Google-таблицы в «Учёбе» (22.10.2026) — мини-аппы Telegram и ВКонтакте.

   Студент добавляет ссылку на Google Таблицу (ведомость, рейтинг, график отработок) и подпись — предмет.
   Сервер (study_sheets.py) скачивает лист и отдаёт всю таблицу: строку заголовков, строки и номера строк,
   где нашлось ФИО студента. Здесь — вся таблица с закреплёнными заголовками и выделенной своей строкой,
   и режим «Моя строка»: каждая колонка своей строки с подписью из заголовка.

   Всё содержимое таблицы — чужой текст: в страницу попадает только через textContent. Использует api(),
   toast() и haptic() из app.js (этот файл подключён после него). */
(function () {
  "use strict";

  const state = { sheets: [], loaded: false, view: null, mode: "table", openId: "", gid: "", editing: null, groupMode: false, canGroup: false };
  let viewRequests = 0;   // счётчик запросов просмотра: применяется только ответ последнего
  const scope = () => (window.timoraScope ? window.timoraScope() : {});
  const $ = id => document.getElementById(id);

  function el(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text != null) node.textContent = text;
    return node;
  }

  /* ── Список на экране «Учёба» ─────────────────────────────────────────── */

  const lists = new Map();
  let selected = "";
  let revision = 0;
  let pending = null;
  let failed = false;

  async function load(force) {
    const selection = scope();
    const key = JSON.stringify([selection.institution || "", selection.group || ""]);
    if (key !== selected) {
      selected = key;
      state.sheets = lists.get(key) || [];
      state.loaded = false;
      failed = false;
      state.canGroup = false;
      const button = $("sheets-add-group");
      if (button) button.hidden = true;
      renderList();
    }
    if (pending?.key === key && !force) return pending.task;
    const request = ++revision;
    const task = Promise.resolve().then(async () => {
      try {
        const data = await api("sheets/list", selection);
        if (revision !== request) return;
        if (!Array.isArray(data.sheets)) throw new Error("Не удалось загрузить таблицы");
        state.sheets = data.sheets.sort((a, b) => Number(!!b.needsName) - Number(!!a.needsName));
        lists.set(key, state.sheets);
        state.loaded = true;
        failed = false;
        refreshLeader(selection, key);
      } catch (e) {
        if (revision === request) failed = true;
      } finally {
        if (pending?.task === task) pending = null;
      }
      if (revision === request) renderList();
    });
    pending = { key, task };
    return task;
  }

  function rememberChange() {
    ++revision;
    pending = null;
    lists.set(selected, state.sheets);
  }

  async function refreshLeader(selection, key) {
    let canGroup;
    try { canGroup = !!(await api("sheets/group/list", selection)).canEdit; }
    catch (e) { return; }
    if (key !== selected) return;
    state.canGroup = canGroup;
    const button = $("sheets-add-group");
    if (button) button.hidden = !state.canGroup;
  }

  function renderList() {
    const list = $("sheets-list");
    if (!list) return;
    list.replaceChildren();
    if (failed) {
      const message = el("div", "muted sheets-empty", "Не удалось обновить таблицы.");
      const retry = el("button", "ghost sheets-add", "Повторить");
      retry.type = "button";
      retry.addEventListener("click", () => load(true));
      list.append(message, retry);
      if (!state.sheets.length) return;
    }
    if (!state.sheets.length) {
      if (!state.loaded) {
        list.appendChild(el("div", "muted sheets-empty", "Загружаем таблицы…"));
        return;
      }
      list.appendChild(el("div", "muted sheets-empty",
        "Ведомость, рейтинг или график отработок из Google Таблиц: вся таблица, а ваша строка — выделена."));
      return;
    }
    for (const sheet of state.sheets) {
      const row = el("div", "card compact row between sheets-item");
      row.setAttribute("role", "button");
      const left = el("div", "row");
      left.style.gap = "10.5px";
      left.appendChild(el("div", "modeicon", "📗"));
      const text = el("div", "grow");
      text.appendChild(el("div", "strong", sheet.title));
      const note = sheet.needsName ? "От старосты · введите своё ФИО"
        : sheet.shared ? (sheet.match ? `От старосты · ищем: ${sheet.match}` : "От старосты")
        : (sheet.match ? `Ищем: ${sheet.match}` : "Ищем по ФИО из профиля");
      text.appendChild(el("div", sheet.needsName ? "muted sheets-warn-text" : "muted", note));
      left.appendChild(text);
      row.appendChild(left);
      if (sheet.needsName) { row.classList.add("sheets-warn"); row.appendChild(el("span", "sheets-bang", "!")); }
      row.appendChild(el("span", "tertiary", "›"));
      row.addEventListener("click", () => { haptic(); open(sheet.id); });
      list.appendChild(row);
    }
  }

  /* ── Добавление и правка ──────────────────────────────────────────────── */

  function openForm(sheet, group) {
    state.editing = sheet || null;
    state.groupMode = !!group;
    const shared = !!(sheet && sheet.shared);
    $("sheets-form-heading").textContent = group ? "Таблица для группы" : sheet ? "Таблица" : "Добавить таблицу";
    $("sheets-title-row").hidden = shared;
    $("sheets-match-row").hidden = !!group;
    $("sheets-match-label").textContent = shared ? "Ваше ФИО в таблице" : "ФИО в таблице (необязательно)";
    $("sheets-privacy-hint").textContent = group
      ? "Таблица появится в «Моих таблицах» у всей группы; своё ФИО каждый вводит сам."
      : shared ? "Таблицу добавил староста. Укажите ФИО, как оно записано в ней, — выделим вашу строку. Это видно только вам."
      : "🔒 Ссылку видите только вы. Таблицу Timora не сохраняет — только показывает.";
    $("sheets-delete").textContent = shared ? "Скрыть у меня" : "Убрать";
    $("sheets-delete-all").hidden = !(shared && state.canGroup);
    $("sheets-url").value = "";
    $("sheets-url-row").hidden = !!sheet && !group;
    $("sheets-title").value = sheet ? sheet.title : "";
    $("sheets-match").value = sheet ? sheet.match : "";
    $("sheets-delete").hidden = !sheet;
    $("sheets-form").classList.remove("hidden");
    if (!sheet) setTimeout(() => $("sheets-url").focus(), 60);
  }

  function closeForm() { $("sheets-form").classList.add("hidden"); }

  async function saveForm() {
    const button = $("sheets-save");
    button.disabled = true;
    try {
      const title = $("sheets-title").value.trim();
      const match = $("sheets-match").value.trim();
      if (state.groupMode) {
        const url = $("sheets-url").value.trim();
        if (!url) { toast("Вставьте ссылку на таблицу"); return; }
        await api("sheets/group/add", { url, title, ...scope() });
        closeForm();
        toast("Таблицу увидит вся группа");
        await load(true);
        return;
      }
      if (state.editing) {
        if (state.editing.shared && !match) { toast("Укажите ФИО, как в таблице"); return; }
        await api("sheets/update", { id: state.editing.id, title, match, ...scope() });
        if (state.editing.shared) Object.assign(state.editing, { match, needsName: false });
        else Object.assign(state.editing, { title: title || "Таблица", match });
        rememberChange();
        if (state.view && state.view.id === state.editing.id) { closeForm(); await open(state.editing.id, true); renderList(); return; }
      } else {
        const url = $("sheets-url").value.trim();
        if (!url) { toast("Вставьте ссылку на таблицу"); return; }
        const data = await api("sheets/add", { url, title, match });
        state.sheets = [...state.sheets, data.sheet];
        rememberChange();
        closeForm();
        renderList();
        await open(data.sheet.id);
        return;
      }
      closeForm();
      renderList();
    } catch (e) {
      toast(e.message || "Не удалось сохранить таблицу");
    } finally {
      button.disabled = false;
    }
  }

  async function removeSheet() {
    const sheet = state.editing;
    if (!sheet) return;
    try {
      await api("sheets/remove", { id: sheet.id, ...scope() });
      state.sheets = state.sheets.filter(item => item.id !== sheet.id);
      rememberChange();
      closeForm();
      closeView();
      renderList();
      toast("Таблица убрана");
    } catch (e) { toast(e.message || "Не удалось убрать таблицу"); }
  }

  async function removeForAll() {
    const sheet = state.editing;
    if (!sheet) return;
    try {
      await api("sheets/group/remove", { id: sheet.id, ...scope() });
      state.sheets = state.sheets.filter(item => item.id !== sheet.id);
      rememberChange();
      closeForm();
      closeView();
      renderList();
      toast("Таблица убрана у всей группы");
    } catch (e) { toast(e.message || "Не удалось убрать таблицу"); }
  }

  /* ── Просмотр ─────────────────────────────────────────────────────────── */

  // gid — лист таблицы; без него открывается лист из ссылки. Тот же id при «Обновить» сохраняет выбранный лист.
  async function open(id, force, gid) {
    const keepTab = state.openId === id && gid === undefined;
    state.openId = id;
    state.gid = keepTab ? state.gid : (gid || "");
    // Ответ применяется только последним запросом: пока один лист грузился по медленной сети, студент уже
    // щёлкнул другой — запоздалый ответ первого не должен перезаписать показанный второй (id таблицы тот же).
    const request = ++viewRequests;
    const sheet = state.sheets.find(item => item.id === id);
    $("sheets-view-title").textContent = sheet ? sheet.title : "Таблица";
    $("sheets-view-note").textContent = "Загружаем…";
    $("sheets-body").replaceChildren(el("div", "skeleton sheets-skeleton"));
    $("sheets-view").classList.remove("hidden");
    try {
      const data = await api("sheets/view", { id, force: !!force, gid: state.gid, ...scope() });
      if (request !== viewRequests || state.openId !== id) return;
      state.view = data;
      state.gid = data.gid || state.gid;
      if (!data.mine.length) state.mode = "table";
      render();
    } catch (e) {
      if (request !== viewRequests || state.openId !== id) return;
      $("sheets-view-note").textContent = "";
      $("sheets-body").replaceChildren(el("div", "muted sheets-error", e.message || "Не удалось открыть таблицу"));
    }
  }

  function closeView() {
    state.openId = "";
    $("sheets-view").classList.add("hidden");
  }

  function render() {
    const data = state.view;
    if (!data) return;
    const found = data.mine.length;
    const time = new Date(data.fetchedAt * 1000);
    $("sheets-view-note").textContent = (found
      ? `${data.matchedBy}: ${found === 1 ? "строка выделена" : `строк: ${found}`}`
      : `«${data.matchedBy || "ФИО"}» в таблице не нашли — укажите ФИО, как в таблице`)
      + ` · ${String(time.getHours()).padStart(2, "0")}:${String(time.getMinutes()).padStart(2, "0")}`;
    renderTabs(data);
    $("sheets-mode").hidden = !found;
    for (const mode of ["table", "mine"]) $(`sheets-mode-${mode}`).classList.toggle("on", state.mode === mode);
    const body = $("sheets-body");
    body.replaceChildren();
    for (const line of data.preamble || []) body.appendChild(el("div", "muted sheets-preamble", line));
    if (state.mode === "mine" && found) {
      for (const index of data.mine) body.appendChild(mineCard(data, data.rows[index]));
    } else {
      body.appendChild(table(data));
    }
    if (data.truncated) body.appendChild(el("div", "tertiary sheets-preamble", "Показаны первые 1500 строк."));
  }

  // Листы таблицы: переключатель, если у таблицы их несколько.
  function renderTabs(data) {
    const bar = $("sheets-tabs");
    const tabs = data.tabs || [];
    bar.replaceChildren();
    bar.hidden = tabs.length < 2;
    for (const tab of tabs) {
      const chip = el("button", "chip" + (tab.current ? " on" : ""), tab.name);
      chip.type = "button";
      chip.addEventListener("click", () => {
        if (tab.current) return;
        haptic();
        open(state.openId, false, tab.gid);
      });
      bar.appendChild(chip);
    }
  }

  function mineCard(data, row) {
    const card = el("div", "card sheets-mine-card");
    row.forEach((value, column) => {
      if (!value && !data.header[column]) return;
      const line = el("div", "row between sheets-mine-line");
      line.appendChild(el("div", "muted", data.header[column] || `Колонка ${column + 1}`));
      line.appendChild(el("div", "strong", value || "—"));
      card.appendChild(line);
    });
    return card;
  }

  function table(data) {
    const wrap = el("div", "sheets-table-wrap");
    const tableNode = el("table", "sheets-table");
    if (data.header.length) {
      const head = el("thead");
      const tr = el("tr");
      tr.appendChild(el("th", "num", "#"));
      for (const cell of data.header) tr.appendChild(el("th", "", cell));
      head.appendChild(tr);
      tableNode.appendChild(head);
    }
    const mine = new Set(data.mine);
    const body = el("tbody");
    let first = null;
    data.rows.forEach((row, index) => {
      if (!row.some(Boolean)) return;
      const tr = el("tr", mine.has(index) ? "mine" : "");
      tr.appendChild(el("td", "num", String(index + 1)));
      for (const cell of row) tr.appendChild(el("td", "", cell));
      if (mine.has(index) && !first) first = tr;
      body.appendChild(tr);
    });
    tableNode.appendChild(body);
    wrap.appendChild(tableNode);
    // Сразу к своей строке: таблица бывает на сотни фамилий.
    if (first) requestAnimationFrame(() => {
      wrap.scrollTop = Math.max(0, first.offsetTop - wrap.clientHeight / 2 + first.offsetHeight);
    });
    return wrap;
  }

  /* ── Обработчики ──────────────────────────────────────────────────────── */

  function bind() {
    $("sheets-add")?.addEventListener("click", () => { haptic(); openForm(null); });
    $("sheets-add-group")?.addEventListener("click", () => { haptic(); openForm(null, true); });
    $("sheets-delete-all")?.addEventListener("click", removeForAll);
    $("sheets-save")?.addEventListener("click", saveForm);
    $("sheets-cancel")?.addEventListener("click", closeForm);
    $("sheets-delete")?.addEventListener("click", removeSheet);
    $("sheets-close")?.addEventListener("click", closeView);
    $("sheets-refresh")?.addEventListener("click", () => { haptic(); if (state.openId) open(state.openId, true); });
    $("sheets-edit")?.addEventListener("click", () => {
      const sheet = state.sheets.find(item => item.id === state.openId);
      if (sheet) openForm(sheet);
    });
    for (const mode of ["table", "mine"]) {
      $(`sheets-mode-${mode}`)?.addEventListener("click", () => { haptic(); state.mode = mode; render(); });
    }
    for (const id of ["sheets-form", "sheets-view"]) {
      $(id)?.addEventListener("click", event => {
        if (event.target.id === id) (id === "sheets-form" ? closeForm : closeView)();
      });
    }
  }

  window.addEventListener("online", () => { if ($("screen-study")?.classList.contains("active")) load(); });
  bind();
  window.TimoraSheets = { load, open };
})();
