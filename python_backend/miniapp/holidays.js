/* Календарь и оформление праздников Timora. */
(function () {
  "use strict";

  const DAY = 86400000;
  const KEY = "timora.holiday";
  const utc = (year, month, day) => Date.UTC(year, month - 1, day);

  function orthodoxEaster(year) {
    const d = (19 * (year % 19) + 15) % 30;
    const e = (2 * (year % 4) + 4 * (year % 7) - d + 34) % 7;
    const count = d + e + 114;
    const offset = Math.floor(year / 100) - Math.floor(year / 400) - 2;
    return utc(year, Math.floor(count / 31), count % 31 + 1) + offset * DAY;
  }

  function windowAround(day) { return [day - 7 * DAY, day + 5 * DAY]; }

  const HOLIDAYS = [
    { id: "newyear", title: "Новый год", icon: "🎄", window: y => [utc(y - 1, 11, 25), utc(y, 1, 12)] },
    { id: "easter", title: "Пасха", icon: "🥚", window: y => windowAround(orthodoxEaster(y)) },
    { id: "halloween", title: "Хэллоуин", icon: "🎃", window: y => windowAround(utc(y, 10, 31)) },
  ];

  function dayStamp(now = new Date()) {
    return utc(now.getFullYear(), now.getMonth() + 1, now.getDate());
  }

  function calendar(now) {
    const day = dayStamp(now);
    const year = new Date(day).getUTCFullYear();
    let active = null;
    let upcoming = null;
    for (const holiday of HOLIDAYS) {
      for (const y of [year, year + 1, year + 2]) {
        const [from, until] = holiday.window(y);
        if (day >= from && day <= until) active = { holiday, from, until };
        if (from > day && (!upcoming || from < upcoming.from)) upcoming = { holiday, from };
      }
    }
    return { active, upcoming, next: active ? active.until + DAY : upcoming?.from };
  }

  function localMidnight(stamp) {
    const date = new Date(stamp);
    return new Date(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate()).getTime();
  }

  function scheduleCalendar(now, next) {
    clearTimeout(calendarTimer);
    calendarTimer = 0;
    if (document.hidden || next == null) return;
    const wait = Math.max(1, Math.min(localMidnight(next) - now.getTime(), 2147483647));
    calendarTimer = setTimeout(() => render(), wait);
  }

  function settings() {
    try {
      const saved = JSON.parse(localStorage.getItem(KEY) || "{}");
      const pick = HOLIDAYS.find(h => h.id === saved?.pick);
      return { on: saved?.on !== false, mode: saved?.mode === "manual" && pick ? "manual" : "auto", pick: pick?.id ?? "newyear" };
    } catch {
      return { on: true, mode: "auto", pick: "newyear" };
    }
  }

  function current(now, preferences = settings(), dates = calendar(now)) {
    if (!preferences.on) return null;
    if (preferences.mode === "manual") return { holiday: HOLIDAYS.find(h => h.id === preferences.pick), phase: "manual" };
    return dates.active;
  }

  const HEADER = {
    newyear: {
      schedule: ["elf_green", "deer", "gift_wagon", "elf_red", "snowflake"],
      study: ["snowflake", "snowman", "gift_wagon"],
    },
    halloween: {
      schedule: ["sarcophagus", "mummy", "pumpkin", "pumpkin", "pumpkin"],
      study: ["pumpkin", "skeleton_dance", "pumpkin"],
    },
    easter: { home: ["egg_blue", "egg_red", "egg_gold", "egg_blue", "egg_red"] },
  };

  const TELEGRAM = typeof IS_VK === "undefined" || !IS_VK;
  const SNOW = [
    [6, 9, 18, -6], [14, 14, 20, -14], [24, 8, 24, -4],
    [36, 11, 19, -11], [43, 7, 22, -19], [58, 12, 21, -7],
    [72, 8, 23, -13], [83, 13, 19, -3], [94, 10, 22, -15],
  ];
  let snowfall;
  let selected = "";
  let timer = 0;
  let calendarTimer = 0;
  let renderedDay;
  let renderedOffset;
  let dancer;
  let danceFrame = 0;
  let danceElapsed = 0;
  let studyActive = false;
  const SKELETON_ENTRANCE = 2.45;
  const motionPreference = window.matchMedia?.("(prefers-reduced-motion: reduce)");

  function artwork(name) { return `holiday/${name}.png?v=3`; }

  function image(name, className) {
    const img = document.createElement("img");
    img.className = className;
    img.alt = "";
    img.src = artwork(name);
    img.decoding = "async";
    return img;
  }

  function createDanceCanvas() {
    const canvas = document.createElement("canvas");
    canvas.width = 336;
    canvas.height = 312;
    canvas.className = "seasonal-prop art-skeleton";
    const parts = Object.fromEntries(Object.entries({
      head: "skeleton_head", ribs: "skeleton_ribs", hips: "skeleton_hips",
      coffin: "coffin_open", lid: "coffin_lid",
    }).map(([name, asset]) => [name, image(asset, "")]));
    for (const part of Object.values(parts)) part.addEventListener("load", () => {
      if (dancer?.canvas === canvas && motionPreference?.matches) paintDance(SKELETON_ENTRANCE);
    });
    dancer = { canvas, ctx: canvas.getContext("2d"), parts, heelTaps: false };
    return canvas;
  }

  function smoothStep(fraction) {
    const x = Math.min(1, Math.max(0, fraction));
    return x * x * (3 - 2 * x);
  }

  function paintDance(time) {
    const { ctx, canvas, parts, heelTaps } = dancer;
    if (!ctx) return;
    ctx.setTransform(3, 0, 0, 3, 0, 0);
    ctx.clearRect(0, 0, canvas.width / 3, canvas.height / 3);
    ctx.lineCap = "round";
    const opening = smoothStep((time - .13) / .52);
    const emergence = smoothStep((time - .52) / 1.22);
    const leaving = smoothStep((time - 1.48) / .86);
    const danceTime = Math.max(0, time - SKELETON_ENTRANCE);
    const energy = Math.max(smoothStep(danceTime / .55), Math.sin(emergence * Math.PI) * .26);
    const phase = danceTime * (heelTaps ? 4.8 : 3.2);
    const sway = Math.sin(phase) * energy;
    const bounce = heelTaps ? Math.sin(phase * 2) * 1.6 * energy : -Math.abs(sway) * 3;
    const hip = { x: 56 + sway * (heelTaps ? 3.4 : 7), y: 56 + bounce };
    const shoulder = {
      x: hip.x - sway * (heelTaps ? 2.2 : 8),
      y: hip.y - 25 - Math.abs(Math.cos(phase)) * 2 * energy,
    };
    const point = (origin, length, degrees) => ({
      x: origin.x + Math.sin(degrees * Math.PI / 180) * length,
      y: origin.y + Math.cos(degrees * Math.PI / 180) * length,
    });
    const line = (a, b, color, width, dx = 0, dy = 0) => {
      ctx.beginPath();
      ctx.moveTo(a.x + dx, a.y + dy);
      ctx.lineTo(b.x + dx, b.y + dy);
      ctx.strokeStyle = color;
      ctx.lineWidth = width;
      ctx.stroke();
    };
    const bone = (a, b, width) => {
      line(a, b, "#997044", width + 1.3);
      line(a, b, "#ebcd96", width);
      if (width >= 2.6) line(a, b, "#f9e9bc", .9, -.55, -.35);
    };
    const joint = (center, radius) => {
      ctx.beginPath();
      ctx.arc(center.x, center.y, radius, 0, Math.PI * 2);
      ctx.fillStyle = "#f0d2a0";
      ctx.fill();
    };
    const piece = (part, center, w, h, angle, opacity = 1) => {
      if (!part.complete || !part.naturalWidth) return;
      ctx.save();
      ctx.translate(center.x, center.y);
      ctx.rotate(angle * Math.PI / 180);
      ctx.globalAlpha *= opacity;
      ctx.drawImage(part, -w / 2, -h / 2, w, h);
      ctx.restore();
    };
    const coffinX = 45 - leaving * 10;
    if (leaving < 1) piece(parts.coffin, { x: coffinX, y: 57 + leaving * 7 }, 36, 83, -leaving * 8, 1 - leaving);
    if (opening > 0) {
      ctx.save();
      ctx.globalAlpha = Math.min(1, opening * 1.6);
      ctx.translate(56 - 11.5 * (1 - emergence) + 6 * emergence * (1 - leaving), 100 - 3 * Math.sin(Math.PI * emergence));
      const scale = .70 + .30 * emergence;
      ctx.scale(scale, scale);
      ctx.translate(-56, -100);
      for (const side of [-1, 1]) {
        const lift = Math.max(0, sway * side);
        const leg = { x: hip.x + side * 5.5, y: hip.y + 3 };
        const bend = Math.sin(lift * Math.PI) * (heelTaps ? 58 : 30);
        const knee = point(leg, 18, side * (8 + (heelTaps ? 25 : 43) * lift));
        const ankle = point(knee, 17, side * (3 + (heelTaps ? 17 : 55) * lift - bend));
        const toe = point(ankle, 7, side * (76 + (heelTaps ? 36 : 16) * lift));
        bone(leg, knee, 3.8);
        bone(knee, ankle, 2.8);
        bone(ankle, toe, 4.2);
        joint(knee, 1.8);

        const beat = (1 + Math.sin(phase - side * 1.35)) / 2 * energy;
        const swing = heelTaps ? (.5 + .5 * Math.cos(phase * 2)) * energy : beat;
        const arm = { x: shoulder.x + side * 10, y: shoulder.y + side * sway * 1.6 };
        const elbow = point(arm, 16, side * (21 + beat * (heelTaps ? 24 : 67)));
        const wrist = point(elbow, 14, side * (36 + swing * (heelTaps ? 134 : 103)));
        const hand = point(wrist, 5, side * (48 + swing * 103));
        bone(arm, elbow, 3.3);
        bone(elbow, wrist, 2.6);
        bone(wrist, hand, 3.5);
        joint(elbow, 1.55);
        for (const finger of [-1, 0, 1]) bone(hand, { x: hand.x + side * 2.9, y: hand.y + finger * 2.1 }, 1.05);
      }
      piece(parts.ribs, { x: (shoulder.x + hip.x) / 2, y: shoulder.y + 11 }, 21, 27, sway * 10);
      piece(parts.hips, hip, 17, 12, sway * -9);
      piece(parts.head, { x: shoulder.x + Math.cos(phase * 2) * 1.8 * energy, y: shoulder.y - 15 }, 19, 23, sway * -14);
      ctx.restore();
    }
    if (leaving < 1) {
      piece(parts.lid, { x: coffinX - opening * 26, y: 57 + opening * 9 + leaving * 7 },
        36 * (1 - opening * .45), 83, -opening * 25, 1 - leaving);
    }
  }

  function syncDance() {
    const active = selected === "halloween" && dancer?.ctx
      && document.getElementById("screen-study")?.classList.contains("active");
    if (!active || document.hidden || motionPreference?.matches) {
      if (danceFrame) window.cancelAnimationFrame(danceFrame);
      danceFrame = 0;
      if (!active) studyActive = false;
      if (active && !document.hidden) paintDance(SKELETON_ENTRANCE);
      return;
    }
    if (danceFrame) return;
    if (!studyActive) {
      dancer.heelTaps = Math.random() < 0.5;
      danceElapsed = 0;
      studyActive = true;
    }
    const previous = danceElapsed;
    const started = window.performance.now();
    let nextFrame = started;
    paintDance(previous);
    const animate = timestamp => {
      if (timestamp >= nextFrame) {
        danceElapsed = previous + Math.max(0, timestamp - started) / 1000;
        paintDance(danceElapsed);
        nextFrame = Math.max(nextFrame + 1000 / 45, timestamp);
      }
      danceFrame = window.requestAnimationFrame(animate);
    };
    danceFrame = window.requestAnimationFrame(animate);
  }

  function renderSnow() {
    if (!TELEGRAM || selected !== "newyear") {
      snowfall?.remove();
      snowfall = undefined;
      return;
    }
    const schedule = document.getElementById("screen-schedule");
    if (!schedule || snowfall?.isConnected) return;
    snowfall = document.createElement("div");
    snowfall.className = "telegram-snowfall";
    snowfall.setAttribute("aria-hidden", "true");
    for (const [left, size, duration, offset] of SNOW) {
      const flake = image("snowflake", "telegram-snowflake");
      flake.style.setProperty("--flake-left", left + "%");
      flake.style.setProperty("--flake-size", size + "px");
      flake.style.setProperty("--flake-time", duration + "s");
      flake.style.setProperty("--flake-delay", offset + "s");
      snowfall.appendChild(flake);
    }
    schedule.prepend(snowfall);
  }

  function renderHeaders() {
    for (const tab of ["home", "schedule", "study"]) {
      const container = document.getElementById(`holiday-header-${tab}`);
      if (!container || container.dataset.season === selected) continue;
      container.dataset.season = selected;
      const art = TELEGRAM && selected === "newyear" && tab === "home" ? ["wreath"] : HEADER[selected]?.[tab];
      container.hidden = !art;
      if (tab === "study" && !art?.includes("skeleton_dance")) {
        dancer = null;
        studyActive = false;
      }
      container.replaceChildren(...(art ?? []).map((name, index) => name === "skeleton_dance"
        ? createDanceCanvas()
        : image(name, `seasonal-prop seasonal-prop-${index} art-${name}`)));
    }
  }

  function render(now = new Date()) {
    renderedDay = dayStamp(now);
    renderedOffset = now.getTimezoneOffset();
    const preferences = settings();
    const dates = calendar(now);
    const active = current(now, preferences, dates);
    scheduleCalendar(now, preferences.on && preferences.mode === "auto" ? dates.next : null);
    selected = active?.holiday.id ?? "";
    const root = document.documentElement;
    if (selected) root.dataset.holiday = selected;
    else root.removeAttribute("data-holiday");
    root.toggleAttribute("data-holiday-paused", document.hidden);
    root.toggleAttribute("data-telegram-holiday", TELEGRAM && Boolean(selected));
    renderHeaders();
    renderSnow();
    syncDance();
    trackLesson();
    return active;
  }

  function trackLesson() {
    clearTimeout(timer);
    timer = 0;
    if ((selected !== "newyear" && selected !== "halloween") || document.hidden) return;
    const track = document.querySelector("#screen-home.active .seasonal-timer");
    if (!track) return;
    const start = Number(track.dataset.start);
    const end = Number(track.dataset.end);
    if (!Number.isFinite(start) || !Number.isFinite(end) || end <= start) return;
    const marker = track.querySelector("img");
    const name = selected === "newyear" ? "santa_sleigh" : "vampire";
    if (marker && marker.dataset.art !== name) {
      marker.dataset.art = name;
      if (selected === "newyear") marker.src = artwork(name);
      if (selected === "halloween") {
        marker.removeAttribute("src");
        track.querySelectorAll(".seasonal-bat").forEach(bat => { bat.src = artwork("bat"); });
      }
      const period = selected === "halloween" ? 0.74 : 2.56;
      const seconds = (window.performance?.now() ?? 0) / 1000;
      track.style.setProperty("--motion-offset", `${-(seconds % period)}s`);
    }
    const now = typeof nowMinutes === "function" ? nowMinutes() + new Date().getSeconds() / 60 : start;
    const progress = Math.min(1, Math.max(0, (now - start) / (end - start)));
    track.style.setProperty("--lesson-percent", `${(progress * 100).toFixed(3)}%`);
    track.setAttribute("aria-valuenow", String(Math.round(progress * 100)));
    track.dataset.motion = progress >= 1 ? "idle" : "moving";
    if (progress >= 1) return;
    timer = setTimeout(() => {
      track.classList.add("playing");
      trackLesson();
    }, 1000);
  }

  function untilText(stamp) {
    return new Intl.DateTimeFormat("ru", { day: "numeric", month: "long", timeZone: "UTC" }).format(new Date(stamp));
  }

  window.TimoraHolidays = {
    list: HOLIDAYS, orthodoxEaster, current, settings, render, untilText, trackLesson,
    automatic: now => calendar(now).active,
    upcoming: now => calendar(now).upcoming,
    refreshDate() {
      const now = new Date();
      if (dayStamp(now) !== renderedDay || now.getTimezoneOffset() !== renderedOffset) render(now);
    },
    update(change) {
      try { localStorage.setItem(KEY, JSON.stringify({ ...settings(), ...change })); } catch { /* Private mode */ }
      return render();
    },
  };

  motionPreference?.addEventListener?.("change", syncDance);
  window.addEventListener("storage", event => { if (event.key === KEY) render(); });
  document.addEventListener("visibilitychange", () => {
    document.documentElement.toggleAttribute("data-holiday-paused", document.hidden);
    if (document.hidden) {
      clearTimeout(timer);
      clearTimeout(calendarTimer);
      syncDance();
    } else render();
  });
})();
