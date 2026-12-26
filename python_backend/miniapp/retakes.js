/* Пересдачи из общей таблицы СибГУТИ в «Учёбе» (27.10.2026) — мини-аппы Telegram и ВКонтакте.

   В таблице вуза несколько листов («зимняя сессия», «летняя сессия»), а в мобильном браузере виден только первый —
   студенты не находили летние пересдачи. Здесь — все листы с переключателем сессий, недавно прошедшие пересдачи
   с пометкой «прошла» и колокольчик: бот напомнит накануне вечером и за пару часов (retake_reminders.py).

   Текст таблицы — чужой: в страницу попадает только через textContent. Использует api(), toast(), haptic()
   и состояние state (вуз, группа) из app.js — этот файл подключён после него. */
(function () {
  "use strict";

  const view = { group: "", items: [], sessions: [], session: "", keys: new Set(), loading: false, loadedAt: 0, error: "" };
  const $ = id => document.getElementById(id);

  function el(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text != null) node.textContent = text;
    return node;
  }

  function available() {
    return typeof state !== "undefined" && state.institution === "sibsutis" && !!state.group;
  }

  async function load(force) {
    const box = $("retakes-block");
    if (!box) return;
    box.hidden = !available();
    if (!available()) return;
    if (!force && view.group === state.group && Date.now() - view.loadedAt < 10 * 60 * 1000) { render(); return; }
    if (view.group !== state.group) { view.items = []; view.sessions = []; view.keys = new Set(); }
    view.loading = !view.items.length;
    render();
    const group = state.group;
    try {
      const data = await api("retakes", { group, institution: state.institution, history: true });
      if (group !== state.group) return;
      view.items = data.retakes || [];
      view.sessions = data.sessions || [];
      view.group = group;
      view.loadedAt = Date.now();
      view.error = "";
      if (!view.sessions.some(s => s.title === view.session)) view.session = view.sessions[0]?.title || "";
    } catch (e) {
      view.error = view.items.length ? "" : "Таблица пересдач сейчас недоступна — попробуйте позже.";
    }
    try {
      const subs = await api("retakes/subscriptions", { group });
      if (group === state.group) view.keys = new Set(subs.keys || []);
    } catch (e) { /* колокольчики без подписи (браузер) — просто пустые */ }
    view.loading = false;
    render();
  }

  function render() {
    const box = $("retakes-block");
    if (!box || box.hidden) return;
    box.replaceChildren();
    const head = el("div", "row between retakes-head");
    head.appendChild(el("h2", "section", "Пересдачи"));
    box.appendChild(head);
    box.appendChild(el("div", "muted retakes-note",
      "Из общей таблицы СибГУТИ — все сессии. 🔔 — бот напомнит накануне вечером и за пару часов."));

    if (view.loading) { box.appendChild(el("div", "muted retakes-empty", "Загружаем таблицу пересдач…")); return; }
    if (view.error) { box.appendChild(el("div", "muted retakes-empty", view.error)); return; }

    if (view.sessions.length > 1) {
      const chips = el("div", "chips scroll retakes-sessions");
      for (const session of view.sessions) {
        const chip = el("button", "chip" + (session.title === view.session ? " on" : ""),
          `${session.title.replace(" сессия", "")} · ${session.count}`);
        chip.type = "button";
        chip.addEventListener("click", () => { haptic(); view.session = session.title; render(); });
        chips.appendChild(chip);
      }
      box.appendChild(chips);
    }

    const items = view.items.filter(item => !view.session || (item.session || "") === view.session);
    if (!items.length) {
      box.appendChild(el("div", "muted retakes-empty", `Пересдач у группы ${state.group} нет.`));
      return;
    }
    const list = el("div", "retakes-list");
    for (const item of items) list.appendChild(row(item));
    box.appendChild(list);
  }

  function row(item) {
    const card = el("div", "card compact retake" + (item.past ? " past" : ""));
    const top = el("div", "row between");
    const title = el("div", "strong retake-title", item.discipline);
    top.appendChild(title);
    if (!item.past) {
      const on = view.keys.has(item.key);
      const bell = el("button", "retake-bell" + (on ? " on" : ""), on ? "🔔" : "🔕");
      bell.type = "button";
      bell.setAttribute("aria-label", on ? "Выключить напоминание" : "Напомнить о пересдаче");
      bell.addEventListener("click", () => toggle(item));
      top.appendChild(bell);
    } else {
      top.appendChild(el("span", "retake-badge", "прошла"));
    }
    card.appendChild(top);
    const when = item.date ? item.date : "дату назначат позже";
    card.appendChild(el("div", "retake-when", [item.control, when].filter(Boolean).join(" · ")));
    const details = [item.room && `ауд. ${item.room}`, item.teacher, item.department && `кафедра ${item.department}`]
      .filter(Boolean).join(" · ");
    if (details) card.appendChild(el("div", "muted retake-details", details));
    if (item.note) card.appendChild(el("div", "muted retake-details", item.note));
    return card;
  }

  async function toggle(item) {
    haptic();
    const on = !view.keys.has(item.key);
    if (on) view.keys.add(item.key); else view.keys.delete(item.key);
    render();
    try {
      await api("retakes/subscribe", { group: view.group, key: item.key, on });
      toast(on ? "Напомню в боте накануне вечером и за пару часов" : "Напоминание выключено");
    } catch (e) {
      if (on) view.keys.delete(item.key); else view.keys.add(item.key);
      render();
      toast(e.message || "Не удалось сохранить напоминание");
    }
  }

  window.TimoraRetakes = { load, render };
})();
