/* Значки как в приложении для iOS (11.11.2026): линейные, в цвет текста, вместо эмодзи в строках «modeicon».
   SF Symbols за пределы платформ Apple выносить нельзя, поэтому те же по смыслу значки нарисованы здесь SVG:
   doc.text, person, graduationcap, bell, lock, tray, megaphone, note.text, tablecells, pin, chart.bar, person.2,
   sparkles, circle.lefthalf.filled, globe, hourglass, keyboard, map. Строки создаются и скриптами —
   поэтому слежу за появлением новых «modeicon». */
(function () {
  "use strict";
  const P = {
    doc: '<path d="M7 3h7l4 4v14H7z"/><path d="M14 3v4h4M9.5 12h5M9.5 16h5"/>',
    person: '<circle cx="12" cy="8" r="3.6"/><path d="M5 20c1.2-3.5 3.8-5 7-5s5.8 1.5 7 5"/>',
    cap: '<path d="M2.5 9 12 4.5 21.5 9 12 13.5z"/><path d="M6.5 11.3v4.4c0 1.5 2.5 3 5.5 3s5.5-1.5 5.5-3v-4.4M21.5 9v5.5"/>',
    bell: '<path d="M6 17V11a6 6 0 0 1 12 0v6l1.5 2h-15z"/><path d="M10 21.5h4"/>',
    lock: '<rect x="5" y="10.5" width="14" height="10" rx="2.5"/><path d="M8 10.5V8a4 4 0 0 1 8 0v2.5"/>',
    mail: '<rect x="3" y="5.5" width="18" height="13" rx="3"/><path d="m4 8 8 6 8-6"/>',
    megaphone: '<path d="M4 10v4h3l8 4V6L7 10z"/><path d="M18 9.5a3.5 3.5 0 0 1 0 5"/>',
    note: '<rect x="4" y="3.5" width="16" height="17" rx="3"/><path d="M8 9h8M8 13h8M8 17h4"/>',
    table: '<rect x="3.5" y="4.5" width="17" height="15" rx="2.5"/><path d="M3.5 10h17M3.5 15h17M10 4.5v15"/>',
    book: '<path d="M4 5.5A2.5 2.5 0 0 1 6.5 3H12v18H6.5A2.5 2.5 0 0 1 4 18.5z"/><path d="M20 5.5A2.5 2.5 0 0 0 17.5 3H12v18h5.5a2.5 2.5 0 0 0 2.5-2.5z"/>',
    pin: '<path d="M12 21s6.5-5.6 6.5-11a6.5 6.5 0 0 0-13 0c0 5.4 6.5 11 6.5 11z"/><circle cx="12" cy="10" r="2.3"/>',
    chart: '<path d="M5 20V12M12 20V5M19 20v-6"/>',
    people: '<circle cx="9" cy="8.5" r="3.2"/><path d="M3 19c.9-3 3.1-4.4 6-4.4s5.1 1.4 6 4.4"/><circle cx="17" cy="9.5" r="2.5"/><path d="M17 14.5c2.2.1 3.7 1.3 4.4 3.6"/>',
    sparkles: '<path d="M12 3.5l1.8 5.2 5.2 1.8-5.2 1.8L12 17.5l-1.8-5.2L5 10.5l5.2-1.8z"/><path d="M19 15.5l.7 1.8 1.8.7-1.8.7-.7 1.8-.7-1.8-1.8-.7 1.8-.7z"/>',
    theme: '<circle cx="12" cy="12" r="8.5"/><path d="M12 3.5v17a8.5 8.5 0 0 0 0-17z" fill="currentColor"/>',
    globe: '<circle cx="12" cy="12" r="8.5"/><path d="M3.5 12h17M12 3.5c2.5 2.6 3.7 5.4 3.7 8.5s-1.2 5.9-3.7 8.5c-2.5-2.6-3.7-5.4-3.7-8.5S9.5 6.1 12 3.5z"/>',
    hourglass: '<path d="M7 3.5h10M7 20.5h10M8 3.5c0 4 4 5 4 8.5s-4 4.5-4 8.5M16 3.5c0 4-4 5-4 8.5s4 4.5 4 8.5"/>',
    keyboard: '<rect x="3" y="6.5" width="18" height="11" rx="2.5"/><path d="M7 10.5h.01M11 10.5h.01M15 10.5h.01M7.5 14h9"/>',
    coffee: '<path d="M4 9h13v5a5 5 0 0 1-5 5H9a5 5 0 0 1-5-5z"/><path d="M17 10.5h1.5a2.5 2.5 0 0 1 0 5H17M8 3.5v2M12 3.5v2"/>',
    calendar: '<rect x="3" y="5" width="18" height="16" rx="3"/><path d="M8 3v4M16 3v4M3 10h18"/>',
    key: '<circle cx="8" cy="15" r="4"/><path d="m11 12 8-8M16 7l2.5 2.5M14 9l2 2"/>',
    map: '<path d="M9 4 3 6.5v13L9 17l6 3 6-2.5v-13L15 7z"/><path d="M9 4v13M15 7v13"/>',
  };
  const MAP = {
    "📄": "doc", "🧑‍🏫": "person", "🧑‍🎓": "cap", "🎓": "cap", "🔔": "bell", "🔐": "lock", "📬": "mail",
    "📣": "megaphone", "📝": "note", "📗": "table", "📘": "book", "📌": "pin", "📊": "chart", "👥": "people",
    "🎉": "sparkles", "🌗": "theme", "🌐": "globe", "⏳": "hourglass", "⌨": "keyboard", "🗺": "map", "📅": "calendar", "🔑": "key", "☕": "coffee",
  };

  function svg(name) {
    return `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${P[name] || ""}</svg>`;
  }

  function upgradeOne(node) {
    if (node.dataset.icon) return;
    const name = MAP[node.textContent.replace(/️/g, "").trim()];
    if (!name) return;
    node.innerHTML = svg(name);
    node.dataset.icon = name;
  }

  function upgrade(root) {
    if (root.classList && root.classList.contains("modeicon")) upgradeOne(root);
    if (root.querySelectorAll) root.querySelectorAll(".modeicon").forEach(upgradeOne);
  }

  upgrade(document);
  new MutationObserver(records => {
    for (const record of records) for (const node of record.addedNodes) if (node.nodeType === 1) upgrade(node);
  }).observe(document.documentElement, { childList: true, subtree: true });
  window.TimoraIcon = svg;
})();
