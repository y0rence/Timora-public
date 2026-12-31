/* Пересдачи из общей таблицы СибГУТИ в «Учёбе» (27.10.2026) — мини-аппы Telegram и ВКонтакте.

   В таблице вуза несколько листов («зимняя сессия», «летняя сессия»), а в мобильном браузере виден только первый —
   студенты не находили летние пересдачи. Здесь — все листы с переключателем сессий, недавно прошедшие пересдачи
   с пометкой «прошла» и колокольчик: бот напомнит накануне вечером и за пару часов (retake_reminders.py).

   Текст таблицы — чужой: в страницу попадает только через textContent. Использует api(), toast(), haptic()
   и состояние state (вуз, группа) из app.js — этот файл подключён после него. */
/* Расписание пересдач и подписки СибГУТИ в мини-приложениях. */
(function () {
  "use strict";

  let view = null;

  function active(screen) {
    return screen === view && available() && screen.group === state.group;
  }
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
    if (!available()) { view = null; return; }
    if (view?.group !== state.group) {
      view = { group: state.group, items: [], sessions: [], session: "", keys: new Set(), pending: new Set(),
        loading: false, loadedAt: 0, error: "", sequence: 0, changes: 0 };
    }
    const screen = view;
    if (!force && Date.now() - screen.loadedAt < 10 * 60 * 1000) { render(); return; }
    const loadID = ++screen.sequence;
    const stillLoading = () => active(screen) && loadID === screen.sequence;
    screen.loading = !screen.items.length;
    render();
    const group = screen.group;
    try {
      const data = await api("retakes", { group, institution: state.institution, history: true });
      if (!stillLoading()) return;
      screen.items = data.retakes || [];
      screen.sessions = data.sessions || [];
      screen.loadedAt = Date.now();
      screen.error = "";
      if (!screen.sessions.some(s => s.title === screen.session)) screen.session = screen.sessions[0]?.title || "";
    } catch (e) {
      if (!stillLoading()) return;
      screen.loadedAt = 0;
      screen.error = screen.items.length ? "Не удалось обновить пересдачи. Показана предыдущая копия."
        : "Таблица пересдач сейчас недоступна. Попробуйте позже.";
    }
    screen.loading = false;
    render();
    const changes = screen.changes;
    try {
      const subs = await api("retakes/subscriptions", { group });
      if (!stillLoading() || changes !== screen.changes || screen.pending.size) return;
      screen.keys = new Set(subs.keys || []);
      render();
    } catch (e) { /* Оставляем последнее состояние колокольчиков. */ }
  }

  function render() {
    const box = $("retakes-block");
    if (!box || box.hidden || !view || !active(view)) return;
    box.replaceChildren();
    const head = el("div", "row between retakes-head");
    head.appendChild(el("h2", "section", "Пересдачи"));
    box.appendChild(head);
    box.appendChild(el("div", "muted retakes-note",
      "Из общей таблицы СибГУТИ — все сессии. 🔔 — бот напомнит накануне вечером и за пару часов."));

    if (view.loading) { box.appendChild(el("div", "muted retakes-empty", "Загружаем таблицу пересдач…")); return; }
    if (view.error) {
      box.appendChild(el("div", "muted retakes-note", view.error));
      if (!view.items.length) return;
    }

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
      const screen = view;
      bell.disabled = screen.pending.has(item.key);
      bell.setAttribute("aria-label", on ? "Выключить напоминание" : "Напомнить о пересдаче");
      bell.addEventListener("click", () => toggle(screen, item));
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

  async function toggle(screen, item) {
    if (!active(screen) || screen.pending.has(item.key)) return;
    haptic();
    const on = !screen.keys.has(item.key);
    screen.pending.add(item.key);
    screen.changes++;
    if (on) screen.keys.add(item.key); else screen.keys.delete(item.key);
    render();
    try {
      await api("retakes/subscribe", { group: screen.group, key: item.key, on });
      if (active(screen)) toast(on ? "Напомню в боте накануне вечером и за пару часов" : "Напоминание выключено");
    } catch (e) {
      if (on) screen.keys.delete(item.key); else screen.keys.add(item.key);
      if (active(screen)) toast(e.message || "Не удалось сохранить напоминание");
    } finally {
      screen.pending.delete(item.key);
      screen.changes++;
      if (active(screen)) render();
    }
  }

  window.TimoraRetakes = { load, render };
})();
