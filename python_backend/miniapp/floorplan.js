/* Карта аудитории (11.11.2026): план этажа СибГУТИ с подсветкой аудитории пары.
   Планы — floorplan-data.js (строки F|корпус|этаж|w|h, C|коридор, R|номер|x|y|w|h, S|x|y). Рисуем SVG:
   перетаскивание, щипок, колесо, двойное касание. У пары по подгруппам вверху переключатель подгрупп. */
(function () {
  "use strict";
  const NS = "http://www.w3.org/2000/svg";
  const $ = id => document.getElementById(id);
  const plans = [];

  function parse(raw) {
    let cur = null;
    for (const line of String(raw || "").split("\n")) {
      const p = line.split("|");
      if (p[0] === "F") { cur = { building: +p[1], floor: +p[2], w: +p[3], h: +p[4], cors: [], rooms: [] }; plans.push(cur); }
      else if (!cur) continue;
      else if (p[0] === "C") cur.cors.push(p[1].split(" ").map(s => s.split(",").map(Number)));
      else if (p[0] === "R" && p[1] !== "Лифты") cur.rooms.push({ id: cur.rooms.length, label: p[1], x: +p[2], y: +p[3], w: +p[4], h: +p[5] });
    }
  }

  const norm = s => String(s || "").toLowerCase().replace(/a/g, "а").trim();

  function parseRoom(text) {
    const lower = String(text || "").toLowerCase();
    const b = lower.match(/к\.?\s*(\d+)/);
    const room = (lower.replace(/\(.*?\)/g, "").match(/\d+[а-яa]?/) || [])[0];
    return room ? { room: norm(room), building: b ? +b[1] : null } : null;
  }

  function guessedFloor(room, building) {
    const n = parseInt(room, 10);
    if (!(n >= 100)) return null;
    return building === 1 ? Math.floor(n / 100) - 1 : Math.floor(n / 100);
  }

  const planOf = (building, floor) => plans.find(p => p.building === building && p.floor === floor);

  function locate(text) {
    const parsed = parseRoom(text);
    if (!parsed) return null;
    const pool = plans.filter(p => parsed.building == null || p.building === parsed.building);
    const hits = [];
    for (const plan of pool) for (const r of plan.rooms) if (norm(r.label) === parsed.room) hits.push({ plan, room: r });
    if (hits.length > 1 && parsed.building) {
      const floor = guessedFloor(parsed.room, parsed.building);
      const best = hits.find(h => h.plan.floor === floor);
      if (best) return best;
    }
    if (hits.length) return hits[0];
    if (parsed.building) {
      const floor = guessedFloor(parsed.room, parsed.building);
      const plan = floor != null && planOf(parsed.building, floor);
      if (plan) return { plan, room: null };
    }
    return null;
  }

  function hasPlan(text) { return !!locate(text); }

  /* ── Экран ──────────────────────────────────────────────────────────── */

  const ui = { lesson: null, choices: [], index: 0, floor: null, view: { k: 1, x: 0, y: 0 }, size: { w: 1, h: 1 }, loc: null, plan: null };

  function choicesOf(lesson) {
    const parts = (Array.isArray(lesson.subgroups) ? lesson.subgroups : []).filter(p => p && p.room);
    if (parts.length) return parts.map((p, i) => ({ title: p.subgroup || `Подгруппа ${i + 1}`, room: p.room, detail: (p.teachers || []).join(", ") }));
    return [{ title: lesson.name, room: lesson.room || "", detail: (lesson.teachers || []).join(", ") }];
  }

  function open(lesson) {
    ui.lesson = lesson;
    ui.choices = choicesOf(lesson);
    ui.index = 0;
    ui.floor = null;
    $("plan-sheet").classList.remove("hidden");
    $("plan-subtitle").textContent = lesson.name || "";
    render();
  }

  function close() { $("plan-sheet").classList.add("hidden"); }

  function render() {
    const choice = ui.choices[ui.index];
    ui.loc = locate(choice.room);
    // переключатель подгрупп
    const sw = $("plan-switch");
    sw.replaceChildren();
    sw.hidden = ui.choices.length < 2;
    ui.choices.forEach((c, i) => {
      const b = document.createElement("button");
      b.type = "button";
      b.className = "plan-switch-btn" + (i === ui.index ? " on" : "");
      const t = document.createElement("div"); t.className = "t"; t.textContent = c.title;
      const r = document.createElement("div"); r.className = "r"; r.textContent = "ауд. " + c.room;
      b.append(t, r);
      b.addEventListener("click", () => { if (typeof haptic === "function") haptic(); ui.index = i; ui.floor = null; render(); });
      sw.appendChild(b);
    });
    const body = $("plan-body");
    body.replaceChildren();
    $("plan-floors").replaceChildren();
    $("plan-footer").replaceChildren();
    if (!ui.loc) {
      // Плана нет: кнопки масштаба прячем — клик по ним считал бы масштаб от отсутствующего плана.
      ui.plan = null;
      zoomControls(false);
      const empty = document.createElement("div");
      empty.className = "plan-empty";
      empty.textContent = "Плана для этой аудитории пока нет. Планы этажей есть для корпусов 1, 3 и 5 СибГУТИ.";
      body.appendChild(empty);
      return;
    }
    const target = ui.loc.plan;
    const shown = ui.floor != null ? (planOf(target.building, ui.floor) || target) : target;
    ui.plan = shown;
    zoomControls(true);
    // этажи
    const floors = $("plan-floors");
    const label = document.createElement("span"); label.className = "plan-building"; label.textContent = "Корпус " + target.building;
    floors.appendChild(label);
    for (const p of plans.filter(p => p.building === target.building).sort((a, b) => a.floor - b.floor)) {
      const b = document.createElement("button");
      b.type = "button";
      b.className = "plan-floor" + (p.floor === shown.floor ? " on" : "") + (p.floor === target.floor ? " target" : "");
      b.textContent = p.floor;
      b.addEventListener("click", () => { if (typeof haptic === "function") haptic(); ui.floor = p.floor; render(); });
      floors.appendChild(b);
    }
    const highlight = shown === target ? ui.loc.room : null;
    body.appendChild(buildSvg(shown, highlight));
    // подпись
    const foot = $("plan-footer");
    const parsed = parseRoom(choice.room);
    const line = document.createElement("div"); line.className = "strong";
    line.textContent = `Аудитория ${parsed ? parsed.room : choice.room} · корпус ${target.building} · этаж ${target.floor}`;
    const sub = document.createElement("div"); sub.className = "muted";
    sub.textContent = ui.loc.room ? choice.detail : "Точное место на плане не размечено, показан этаж";
    foot.append(line, sub);
    // Окно только что показано: размер блока появляется не сразу, ждём, пока он станет настоящим.
    const settle = tries => {
      const box = body.getBoundingClientRect();
      if (box.width < 50 && tries < 30) { setTimeout(() => settle(tries + 1), 50); return; }
      focusRoom(highlight);
    };
    requestAnimationFrame(() => settle(0));
  }

  function buildSvg(plan, highlight) {
    const svg = document.createElementNS(NS, "svg");
    svg.setAttribute("class", "plan-svg");
    const g = document.createElementNS(NS, "g");
    g.setAttribute("id", "plan-g");
    svg.appendChild(g);
    for (const poly of plan.cors) {
      const p = document.createElementNS(NS, "polygon");
      p.setAttribute("points", poly.map(q => q.join(",")).join(" "));
      p.setAttribute("class", "plan-corridor");
      g.appendChild(p);
    }
    for (const r of plan.rooms) {
      const isT = highlight && highlight.id === r.id;
      const group = document.createElementNS(NS, "g");
      const rect = document.createElementNS(NS, "rect");
      rect.setAttribute("x", r.x + 0.9); rect.setAttribute("y", r.y + 0.9);
      rect.setAttribute("width", Math.max(1, r.w - 1.8)); rect.setAttribute("height", Math.max(1, r.h - 1.8));
      rect.setAttribute("rx", Math.min(5, Math.min(r.w, r.h) / 4));
      const numeric = /^\d/.test(r.label);
      rect.setAttribute("class", "plan-room" + (isT ? " target" : numeric ? "" : " soft"));
      group.appendChild(rect);
      if (r.label === "Лестница") group.appendChild(stairs(r));
      else if (r.label) {
        const t = document.createElementNS(NS, "text");
        const size = Math.max(4, Math.min(r.h * 0.4, r.w / (r.label.length * 0.62), 17));
        t.setAttribute("x", r.x + r.w / 2); t.setAttribute("y", r.y + r.h / 2);
        t.setAttribute("font-size", size);
        t.setAttribute("class", "plan-label" + (isT ? " target" : numeric ? "" : " soft"));
        t.textContent = r.label;
        group.appendChild(t);
      }
      g.appendChild(group);
    }
    if (highlight) {
      const ring = document.createElementNS(NS, "rect");
      ring.setAttribute("x", highlight.x - 2.5); ring.setAttribute("y", highlight.y - 2.5);
      ring.setAttribute("width", highlight.w + 5); ring.setAttribute("height", highlight.h + 5);
      ring.setAttribute("rx", 7); ring.setAttribute("class", "plan-outline");
      g.appendChild(ring);
      const pulse = document.createElementNS(NS, "rect");
      pulse.setAttribute("x", highlight.x - 4); pulse.setAttribute("y", highlight.y - 4);
      pulse.setAttribute("width", highlight.w + 8); pulse.setAttribute("height", highlight.h + 8);
      pulse.setAttribute("rx", 9); pulse.setAttribute("class", "plan-pulse");
      g.appendChild(pulse);
    }
    bindGestures(svg);
    return svg;
  }

  // Эмблема лестницы: человек бежит вверх по ступеням (координаты 512×512, рабочая область 70…440 × 60…465).
  function stairs(r) {
    const side = Math.min(r.w, r.h) * 0.86;
    const k = Math.min(side / 370, side / 405);
    const ox = r.x + r.w / 2 - 370 * k / 2, oy = r.y + r.h / 2 - 405 * k / 2;
    const X = x => (ox + (x - 70) * k).toFixed(2), Y = y => (oy + (y - 60) * k).toFixed(2);
    const g = document.createElementNS(NS, "g");
    const line = (pts, w, cls) => {
      const p = document.createElementNS(NS, "polyline");
      p.setAttribute("points", pts.map(q => `${X(q[0])},${Y(q[1])}`).join(" "));
      p.setAttribute("class", cls); p.setAttribute("stroke-width", (w * k).toFixed(2));
      g.appendChild(p);
    };
    line([[80, 455], [80, 390], [195, 390], [195, 317], [315, 317], [315, 245], [432, 245]], 18, "plan-st-ink");
    const limbs = [[[232, 140], [240, 210]], [[232, 165], [292, 140]], [[228, 170], [165, 190]],
      [[238, 205], [195, 235], [145, 272]], [[246, 205], [268, 250], [278, 278]]];
    for (const l of limbs) line(l, 45, "plan-st-ink");
    for (const l of limbs) line(l, 17, "plan-st-hole");
    const head = document.createElementNS(NS, "circle");
    head.setAttribute("cx", X(233)); head.setAttribute("cy", Y(100)); head.setAttribute("r", (38 * k).toFixed(2));
    head.setAttribute("class", "plan-st-head"); head.setAttribute("stroke-width", (18 * k).toFixed(2));
    g.appendChild(head);
    return g;
  }

  /* ── Масштаб и перетаскивание ─────────────────────────────────────── */

  function apply() {
    const g = $("plan-g");
    if (g) g.setAttribute("transform", `translate(${ui.view.x} ${ui.view.y}) scale(${ui.view.k})`);
  }

  function zoomControls(show) {
    for (const id of ["plan-focus", "plan-zoom-in", "plan-zoom-out"]) {
      const node = $(id);
      if (node) node.hidden = !show;
    }
  }

  function fit() {
    const box = $("plan-body").getBoundingClientRect();
    ui.size = { w: box.width || 1, h: box.height || 1 };
    const s = Math.min(ui.size.w / ui.plan.w, ui.size.h / ui.plan.h) * 0.94;
    return s;
  }

  function resetView() {
    if (!ui.plan) return;
    const s = fit();
    ui.view = { k: s, x: (ui.size.w - ui.plan.w * s) / 2, y: (ui.size.h - ui.plan.h * s) / 2 };
    apply();
  }

  function focusRoom(room) {
    if (!ui.plan) return;
    const s = fit();
    if (!room) { resetView(); return; }
    const k = s * Math.min(1.9, Math.max(1.15, 240 / Math.max(room.w, room.h) / s));
    ui.view = { k, x: ui.size.w / 2 - (room.x + room.w / 2) * k, y: ui.size.h / 2 - (room.y + room.h / 2) * k };
    apply();
  }

  function zoomAt(factor, cx, cy) {
    if (!ui.plan) return;
    const base = fit();
    const k = Math.min(base * 6, Math.max(base * 0.8, ui.view.k * factor));
    const f = k / ui.view.k;
    ui.view = { k, x: cx - (cx - ui.view.x) * f, y: cy - (cy - ui.view.y) * f };
    apply();
  }

  function bindGestures(svg) {
    const pointers = new Map();
    let last = null, lastTap = 0;
    const local = e => { const r = svg.getBoundingClientRect(); return [e.clientX - r.left, e.clientY - r.top]; };
    svg.addEventListener("pointerdown", e => {
      svg.setPointerCapture(e.pointerId);
      pointers.set(e.pointerId, local(e));
      last = null;
      const now = Date.now();
      if (pointers.size === 1 && now - lastTap < 300) {
        const [x, y] = local(e);
        const base = fit();
        if (ui.view.k > base * 1.3) resetView(); else zoomAt(2.2, x, y);
      }
      lastTap = now;
    });
    svg.addEventListener("pointermove", e => {
      if (!pointers.has(e.pointerId)) return;
      const prev = pointers.get(e.pointerId);
      const cur = local(e);
      if (pointers.size === 1) {
        ui.view.x += cur[0] - prev[0]; ui.view.y += cur[1] - prev[1];
        apply();
      } else if (pointers.size === 2) {
        const other = [...pointers.entries()].find(([id]) => id !== e.pointerId)[1];
        const d0 = Math.hypot(prev[0] - other[0], prev[1] - other[1]);
        const d1 = Math.hypot(cur[0] - other[0], cur[1] - other[1]);
        if (d0 > 0) zoomAt(d1 / d0, (cur[0] + other[0]) / 2, (cur[1] + other[1]) / 2);
      }
      pointers.set(e.pointerId, cur);
    });
    const up = e => { pointers.delete(e.pointerId); };
    svg.addEventListener("pointerup", up);
    svg.addEventListener("pointercancel", up);
    svg.addEventListener("wheel", e => {
      e.preventDefault();
      const [x, y] = local(e);
      zoomAt(e.deltaY < 0 ? 1.15 : 1 / 1.15, x, y);
    }, { passive: false });
  }

  function bind() {
    $("plan-close")?.addEventListener("click", close);
    $("plan-sheet")?.addEventListener("click", e => { if (e.target.id === "plan-sheet") close(); });
    $("plan-zoom-in")?.addEventListener("click", () => zoomAt(1.4, ui.size.w / 2, ui.size.h / 2));
    $("plan-zoom-out")?.addEventListener("click", () => zoomAt(1 / 1.4, ui.size.w / 2, ui.size.h / 2));
    $("plan-focus")?.addEventListener("click", () => {
      const room = ui.loc && ui.plan === ui.loc.plan ? ui.loc.room : null;
      focusRoom(room);
    });
  }

  parse(window.TIMORA_PLANS_RAW);
  bind();
  window.TimoraPlan = { open, hasPlan, locate, parseRoom };
})();
