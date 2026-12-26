/* Карта студента: векторный рендер Новосибирска в стиле Timora.
   Данные — OpenStreetMap (ODbL). Маршруты — наш бэкенд (OSRM) + переход в 2ГИС/Яндекс/Google. */

const createTimoraMap = (options = {}) => {
  const STYLE = {
    // Фон карты чуть темнее интерфейса, иначе белые улицы на нём не читаются.
    background: "#ECECEF", water: "#D6DFE7", park: "#DFE7DC",
    rail: "#D2D2D6", subway: "#BFBFC6",
    street: "#FFFFFF", streetEdge: "#DDDDE1",
    major: "#FFFFFF", majorEdge: "#CFCFD5",
    ink: "#141414", route: "#141414",
  };

  const state = {
    canvas: null, ctx: null, features: [], places: [],
    center: { lat: 55.0135, lon: 82.9500 }, zoom: 15,
    route: null, from: null, to: null, selected: null,
    pointer: null, dpr: Math.min(window.devicePixelRatio || 1, 2),
    onSelect: null, zoomAnimation: null,
    // Точки старосты для отметки: кружок радиуса вокруг каждой. onTap — выбор места нажатием.
    pins: [], pinRadius: 0, onTap: null,
  };

  // ── Проекция (Web Mercator) ──────────────────────────────────────────────
  const R = 256;
  const scale = () => R * Math.pow(2, state.zoom);
  const projX = lon => (lon + 180) / 360 * scale();
  const projY = lat => {
    const s = Math.sin(lat * Math.PI / 180);
    return (0.5 - Math.log((1 + s) / (1 - s)) / (4 * Math.PI)) * scale();
  };
  const unprojLon = x => x / scale() * 360 - 180;
  const unprojLat = y => {
    const n = Math.PI - 2 * Math.PI * y / scale();
    return 180 / Math.PI * Math.atan(0.5 * (Math.exp(n) - Math.exp(-n)));
  };
  function size() {
    return { w: state.canvas.width / state.dpr, h: state.canvas.height / state.dpr };
  }
  function toScreen(lat, lon) {
    const { w, h } = size();
    return { x: projX(lon) - projX(state.center.lon) + w / 2, y: projY(lat) - projY(state.center.lat) + h / 2 };
  }

  /// Границы видимой области в нормированных координатах, с запасом.
  function viewBounds(w, h) {
    const scale = 256 * Math.pow(2, state.zoom);
    const pad = 0.35;
    const cx = projX(state.center.lon) / scale;
    const cy = projY(state.center.lat) / scale;
    const halfW = w * (0.5 + pad) / scale;
    const halfH = h * (0.5 + pad) / scale;
    return [cx - halfW, cy - halfH, cx + halfW, cy + halfH];
  }

  function intersects(box, view) {
    return !(box[2] < view[0] || view[2] < box[0] || box[3] < view[1] || view[3] < box[1]);
  }

  // ── Рендер ───────────────────────────────────────────────────────────────
  function draw() {
    const ctx = state.ctx;
    if (!ctx) return;
    const { w, h } = size();
    ctx.save();
    ctx.scale(state.dpr, state.dpr);
    ctx.fillStyle = STYLE.background;
    ctx.fillRect(0, 0, w, h);

    const view = viewBounds(w, h);
    for (const layer of ["water", "park", "rail", "subway", "street", "major"]) {
      for (const f of state.features) {
        if (f.properties.layer !== layer) continue;
        if (f.box && !intersects(f.box, view)) continue;   // за экраном — не рисуем
        drawFeature(ctx, f, layer, w, h);
      }
    }
    if (state.zoom >= 15) drawStreetNames(ctx, w, h, view);
    if (state.route?.geometry?.length) drawRoute(ctx);
    drawPlaces(ctx, w, h);
    drawPins(ctx);
    ctx.restore();
  }

  function drawFeature(ctx, feature, layer, w, h) {
    const isPolygon = feature.geometry.type === "Polygon";
    const zoomFactor = Math.max(0.45, (state.zoom - 11) / 4);
    const world = feature.world;
    const count = world.length / 2;
    // На мелком масштабе соседние точки попадают в один пиксель — рисуем через одну.
    const step = count > 24 ? (state.zoom >= 15 ? 1 : state.zoom >= 13 ? 2 : 3) : 1;
    const scale = 256 * Math.pow(2, state.zoom);
    const originX = projX(state.center.lon) - w / 2;
    const originY = projY(state.center.lat) - h / 2;

    {
      ctx.beginPath();
      for (let i = 0; i < count; i += step) {
        const x = world[i * 2] * scale - originX;
        const y = world[i * 2 + 1] * scale - originY;
        i === 0 ? ctx.moveTo(x, y) : ctx.lineTo(x, y);
      }
      if ((count - 1) % step !== 0) {
        ctx.lineTo(world[(count - 1) * 2] * scale - originX, world[(count - 1) * 2 + 1] * scale - originY);
      }
      if (isPolygon) {
        ctx.closePath();
        ctx.fillStyle = layer === "water" ? STYLE.water : STYLE.park;
        ctx.fill();
        return;
      }
      const widths = { major: 3.2, street: 1.8, rail: 0.8, subway: 1.4 };
      ctx.lineCap = "round"; ctx.lineJoin = "round";
      if (layer === "major" || layer === "street") {
        ctx.lineWidth = (widths[layer] + 1.2) * zoomFactor;
        ctx.strokeStyle = layer === "major" ? STYLE.majorEdge : STYLE.streetEdge;
        ctx.stroke();
        ctx.lineWidth = widths[layer] * zoomFactor;
        ctx.strokeStyle = layer === "major" ? STYLE.major : STYLE.street;
      } else {
        ctx.lineWidth = widths[layer] * zoomFactor;
        ctx.strokeStyle = layer === "subway" ? STYLE.subway : STYLE.rail;
        if (layer === "subway") ctx.setLineDash([6, 4]);
      }
      ctx.stroke();
      ctx.setLineDash([]);
    }
  }

  function drawRoute(ctx) {
    ctx.beginPath();
    state.route.geometry.forEach(([lat, lon], i) => {
      const p = toScreen(lat, lon);
      i === 0 ? ctx.moveTo(p.x, p.y) : ctx.lineTo(p.x, p.y);
    });
    ctx.lineCap = "round"; ctx.lineJoin = "round";
    ctx.lineWidth = 7; ctx.strokeStyle = "rgba(255,255,255,.9)"; ctx.stroke();
    ctx.lineWidth = 4; ctx.strokeStyle = STYLE.route; ctx.stroke();
  }

  /// Подписи улиц вдоль линии. Рисуем на крупном масштабе, по одной подписи на улицу
  /// и без наложений — иначе карта превращается в кашу из текста.
  function drawStreetNames(ctx, w, h, view) {
    const taken = [];
    const seen = new Set();
    ctx.font = "500 10px -apple-system, system-ui, sans-serif";
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";

    for (const f of state.features) {
      const layer = f.properties.layer;
      if (layer !== "street" && layer !== "major") continue;
      const name = f.properties.name;
      if (!name || seen.has(name)) continue;
      if (f.bbox && !intersects(f.bbox, view)) continue;

      // Ищем самый длинный отрезок улицы на экране — на нём подпись читается лучше всего.
      const points = f.geometry.coordinates;
      let best = null, bestLength = 60;
      for (let i = 0; i < points.length - 1; i++) {
        const a = toScreen(points[i][1], points[i][0]);
        const b = toScreen(points[i + 1][1], points[i + 1][0]);
        if (Math.max(a.x, b.x) < 0 || Math.min(a.x, b.x) > w) continue;
        if (Math.max(a.y, b.y) < 0 || Math.min(a.y, b.y) > h) continue;
        const length = Math.hypot(b.x - a.x, b.y - a.y);
        if (length > bestLength) { bestLength = length; best = [a, b]; }
      }
      if (!best) continue;

      const [a, b] = best;
      const width = ctx.measureText(name).width;
      if (width + 12 > bestLength) continue;      // не влезает в отрезок — пропускаем

      const cx = (a.x + b.x) / 2, cy = (a.y + b.y) / 2;
      const box = { x: cx - width / 2, y: cy - 7, w: width, h: 14 };
      if (taken.some(r => !(box.x + box.w < r.x || r.x + r.w < box.x ||
                            box.y + box.h < r.y || r.y + r.h < box.y))) continue;
      taken.push(box);
      seen.add(name);

      let angle = Math.atan2(b.y - a.y, b.x - a.x);
      if (angle > Math.PI / 2 || angle < -Math.PI / 2) angle += Math.PI;   // текст не вверх ногами

      ctx.save();
      ctx.translate(cx, cy);
      ctx.rotate(angle);
      ctx.lineWidth = 3;
      ctx.strokeStyle = "rgba(255,255,255,.9)";
      ctx.strokeText(name, 0, 0);                 // светлая обводка, чтобы читалось на дороге
      ctx.fillStyle = "#6E6E73";
      ctx.fillText(name, 0, 0);
      ctx.restore();
    }
  }

  const MARKS = { building: "К", dormitory: "О", library: "Б", food: "Е", pharmacy: "А",
                  transport: "М", militaryOffice: "В", socialService: "С", medicalCenter: "М" };

  /// Пересекаются ли плашки подписей — чтобы не рисовать их друг на друге.
  function overlaps(rect, taken) {
    return taken.some(r => !(rect.x + rect.w < r.x || r.x + r.w < rect.x ||
                             rect.y + rect.h < r.y || r.y + r.h < rect.y));
  }

  function drawPlaces(ctx, w, h) {
    const takenLabels = [];
    // Корпуса и общежития показываем всегда, остальное — только на крупном масштабе.
    const priority = state.zoom >= 14.5 ? null : ["building", "dormitory"];
    for (const place of state.places) {
      const isEnd = place.id === state.from?.id || place.id === state.to?.id;
      if (priority && !isEnd && !priority.includes(place.type)) continue;
      const p = toScreen(place.lat, place.lon);
      if (p.x < -40 || p.x > w + 40 || p.y < -40 || p.y > h + 40) continue;
      const isEndpoint = isEnd;
      const isSelected = place.id === state.selected?.id;
      const radius = isEndpoint ? 15 : isSelected ? 14 : 11;

      ctx.beginPath();
      ctx.arc(p.x, p.y, radius, 0, Math.PI * 2);
      ctx.fillStyle = isEndpoint || isSelected ? STYLE.ink : "#FFFFFF";
      ctx.fill();
      ctx.lineWidth = 1.5;
      ctx.strokeStyle = isEndpoint || isSelected ? "#FFFFFF" : "#D9D9DD";
      ctx.stroke();

      ctx.fillStyle = isEndpoint || isSelected ? "#FFFFFF" : STYLE.ink;
      ctx.font = `600 ${isEndpoint ? 12 : 10}px -apple-system, system-ui, sans-serif`;
      ctx.textAlign = "center"; ctx.textBaseline = "middle";
      ctx.fillText(MARKS[place.type] || "•", p.x, p.y + 0.5);

      // Корпуса и общежития подписаны всегда — по ним и ориентируются.
      const alwaysLabeled = place.type === "building" || place.type === "dormitory";
      if ((isSelected || isEndpoint || (alwaysLabeled && state.zoom >= 14)) && state.zoom >= 13) {
        ctx.font = `600 ${isSelected || isEndpoint ? 11 : 10}px -apple-system, system-ui, sans-serif`;
        const source = (isSelected || isEndpoint) ? place.name : (place.shortName || place.name);
        const label = source.length > 24 ? source.slice(0, 23) + "…" : source;
        const width = ctx.measureText(label).width + 14;
        // Держим плашку внутри карты, чтобы подпись не обрезалась краем.
        const left = Math.max(6, Math.min(w - width - 6, p.x - width / 2));
        const box = { x: left, y: p.y + radius + 5, w: width, h: 22 };
        // Выбранную точку и концы маршрута подписываем всегда, остальные — если место свободно.
        if (!isSelected && !isEndpoint && overlaps(box, takenLabels)) continue;
        takenLabels.push(box);
        ctx.fillStyle = "rgba(255,255,255,.95)";
        roundRect(ctx, left, box.y, width, 22, 8);
        ctx.fill();
        ctx.strokeStyle = "#E2E2E4"; ctx.lineWidth = 1; ctx.stroke();
        ctx.fillStyle = STYLE.ink;
        ctx.fillText(label, left + width / 2, p.y + radius + 16);
      }
    }
  }

  /// Сколько экранных точек в метре на этой широте (Web Mercator, тайл 256).
  function pixelsPerMeter(lat) {
    return scale() / (40075016.686 * Math.cos(lat * Math.PI / 180));
  }

  function drawPins(ctx) {
    state.pins.forEach((pin, i) => {
      const p = toScreen(pin.lat, pin.lon);
      if (state.pinRadius) {
        ctx.beginPath();
        ctx.arc(p.x, p.y, state.pinRadius * pixelsPerMeter(pin.lat), 0, Math.PI * 2);
        ctx.fillStyle = "rgba(20,20,20,.10)";
        ctx.fill();
        ctx.lineWidth = 1.5;
        ctx.strokeStyle = "rgba(20,20,20,.45)";
        ctx.setLineDash([5, 4]);
        ctx.stroke();
        ctx.setLineDash([]);
      }
      ctx.beginPath();
      ctx.arc(p.x, p.y, 13, 0, Math.PI * 2);
      ctx.fillStyle = "#2E7D5B";
      ctx.fill();
      ctx.lineWidth = 2.5;
      ctx.strokeStyle = "#FFFFFF";
      ctx.stroke();
      ctx.fillStyle = "#FFFFFF";
      ctx.font = "700 12px -apple-system, system-ui, sans-serif";
      ctx.textAlign = "center"; ctx.textBaseline = "middle";
      ctx.fillText(String(i + 1), p.x, p.y + 0.5);
    });
  }

  /// Экранная точка → координаты.
  function toLatLon(x, y) {
    const { w, h } = size();
    return { lat: unprojLat(projY(state.center.lat) + (y - h / 2)), lon: unprojLon(projX(state.center.lon) + (x - w / 2)) };
  }

  function roundRect(ctx, x, y, w, h, r) {
    ctx.beginPath();
    ctx.moveTo(x + r, y);
    ctx.arcTo(x + w, y, x + w, y + h, r);
    ctx.arcTo(x + w, y + h, x, y + h, r);
    ctx.arcTo(x, y + h, x, y, r);
    ctx.arcTo(x, y, x + w, y, r);
    ctx.closePath();
  }

  // ── Взаимодействие ───────────────────────────────────────────────────────
  function resize() {
    const rect = state.canvas.getBoundingClientRect();
    state.canvas.width = Math.round(rect.width * state.dpr);
    state.canvas.height = Math.round(rect.height * state.dpr);
  }

  /// Плавное изменение масштаба: анимируем к целевому значению, а не прыгаем.
  function zoomTo(target, animated = true) {
    const clamped = Math.max(11, Math.min(18, target));
    if (!animated) { state.zoom = clamped; draw(); return; }
    if (state.zoomAnimation) cancelAnimationFrame(state.zoomAnimation);
    const from = state.zoom;
    const start = performance.now();
    const duration = 220;
    const step = now => {
      const t = Math.min(1, (now - start) / duration);
      // easeOutCubic — быстрый старт, мягкая остановка.
      state.zoom = from + (clamped - from) * (1 - Math.pow(1 - t, 3));
      draw();
      if (t < 1) state.zoomAnimation = requestAnimationFrame(step);
      else state.zoomAnimation = null;
    };
    state.zoomAnimation = requestAnimationFrame(step);
  }

  function zoomBy(delta, animated = true) {
    zoomTo(state.zoom + delta, animated);
  }

  function hitTest(x, y) {
    let best = null, bestDistance = 26;
    for (const place of state.places) {
      const p = toScreen(place.lat, place.lon);
      const d = Math.hypot(p.x - x, p.y - y);
      if (d < bestDistance) { best = place; bestDistance = d; }
    }
    state.selected = best;
    draw();
    if (state.onSelect) state.onSelect(best);
  }

  function attach(canvas) {
    state.canvas = canvas;
    state.ctx = canvas.getContext("2d");
    resize();
    window.addEventListener("resize", () => { resize(); draw(); });

    // Позиция каждого указателя своя: одна общая last при щипке считала пан первого пальца от позиции второго,
    // и карта прыгала на разведение пальцев.
    const pointers = new Map();
    let pinch = null;
    canvas.addEventListener("pointerdown", e => {
      pointers.set(e.pointerId, { x: e.clientX, y: e.clientY });
      // Второй палец — начало щипка: это не тап, по поднятию ничего не выбираем.
      state.pointer = pointers.size > 1 ? "drag" : null;
      canvas.setPointerCapture(e.pointerId);
    });
    canvas.addEventListener("pointermove", e => {
      const last = pointers.get(e.pointerId);
      if (!last) return;
      const dx = e.clientX - last.x, dy = e.clientY - last.y;
      if (Math.abs(dx) + Math.abs(dy) < 1) return;
      last.x = e.clientX; last.y = e.clientY;
      // Несколько пальцев: карта идёт за серединой жеста — на долю каждого, а не на весь путь последнего.
      const share = 1 / pointers.size;
      state.center = {
        lat: unprojLat(projY(state.center.lat) - dy * share),
        lon: unprojLon(projX(state.center.lon) - dx * share),
      };
      state.pointer = "drag";
      draw();
    });
    canvas.addEventListener("pointerup", e => {
      pointers.delete(e.pointerId);
      // Щипок: остальной палец ещё держит канву — тапа нет.
      if (pointers.size) return;
      if (state.pointer === "drag") { state.pointer = null; return; }
      const rect = canvas.getBoundingClientRect();
      const x = e.clientX - rect.left, y = e.clientY - rect.top;
      if (state.onTap) {
        // Нажали на свою точку — сообщаем её номер (её можно убрать), иначе — координаты.
        const index = state.pins.findIndex(pin => { const p = toScreen(pin.lat, pin.lon); return Math.hypot(p.x - x, p.y - y) < 20; });
        state.onTap({ ...toLatLon(x, y), index });
        return;
      }
      hitTest(x, y);
    });
    canvas.addEventListener("pointercancel", e => { pointers.delete(e.pointerId); });
    canvas.addEventListener("wheel", e => { e.preventDefault(); zoomBy(e.deltaY < 0 ? 0.35 : -0.35, false); }, { passive: false });
    canvas.addEventListener("touchmove", e => {
      if (e.touches.length !== 2) return;
      const d = Math.hypot(e.touches[0].clientX - e.touches[1].clientX,
                           e.touches[0].clientY - e.touches[1].clientY);
      if (pinch) zoomBy((d - pinch) / 220, false);
      pinch = d;
    }, { passive: true });
    canvas.addEventListener("touchend", () => { pinch = null; });
  }

  return {
    state, attach, draw, zoomBy, zoomTo,
    setData({ features, places, city }) {
      if (features) {
        // Проекцию считаем один раз при загрузке: на кадре остаётся умножение и сдвиг.
        // Раньше sin/log вызывались для каждой точки каждого кадра — отсюда и подтормаживания.
        for (const f of features) {
          if (f.world) continue;
          const ring = f.geometry.type === "Polygon" ? f.geometry.coordinates[0] : f.geometry.coordinates;
          const world = new Float64Array(ring.length * 2);
          let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
          for (let i = 0; i < ring.length; i++) {
            const lon = ring[i][0], lat = ring[i][1];
            const x = (lon + 180) / 360;
            const s = Math.sin(lat * Math.PI / 180);
            const y = 0.5 - Math.log((1 + s) / (1 - s)) / (4 * Math.PI);
            world[i * 2] = x; world[i * 2 + 1] = y;
            if (x < minX) minX = x;
            if (x > maxX) maxX = x;
            if (y < minY) minY = y;
            if (y > maxY) maxY = y;
          }
          f.world = world;
          f.box = [minX, minY, maxX, maxY];
        }
        state.features = features;
      }
      if (places) state.places = places;
      if (city?.center) state.center = { lat: city.center[0], lon: city.center[1] };
      draw();
    },
    focus(lat, lon, zoom) {
      state.center = { lat, lon };
      if (zoom) state.zoom = zoom;
      draw();
    },
    fit(points, padding = 80) {
      if (!points.length || !state.canvas) return;
      resize();   // канва могла быть скрыта и иметь нулевой размер
      const lats = points.map(p => p[0]), lons = points.map(p => p[1]);
      const minLat = Math.min(...lats), maxLat = Math.max(...lats);
      const minLon = Math.min(...lons), maxLon = Math.max(...lons);
      state.center = { lat: (minLat + maxLat) / 2, lon: (minLon + maxLon) / 2 };
      const { w, h } = size();
      for (let z = 18; z >= 11; z -= 0.25) {
        state.zoom = z;
        const a = toScreen(minLat, minLon), b = toScreen(maxLat, maxLon);
        if (Math.abs(a.x - b.x) <= w - padding && Math.abs(a.y - b.y) <= h - padding) break;
      }
      draw();
    },
    setRoute(route) { state.route = route; draw(); },
    setPins(pins, radius = 0) { state.pins = pins || []; state.pinRadius = radius; draw(); },
    set onTap(handler) { state.onTap = handler; },
    setEndpoints(from, to) { state.from = from; state.to = to; draw(); },
    select(place) { state.selected = place; draw(); },
    set onSelect(handler) { state.onSelect = handler; },
    /// Превью: карта только для просмотра, без перетаскивания и выбора точек.
    attachStatic(canvas) {
      state.canvas = canvas;
      state.ctx = canvas.getContext("2d");
      resize();
      window.addEventListener("resize", () => { resize(); draw(); });
    },
  };
};

window.createTimoraMap = createTimoraMap;
window.TimoraMap = createTimoraMap();
