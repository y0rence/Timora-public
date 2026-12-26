/* Демо-режим мини-аппа: подменяет сетевые ответы учебными данными, чтобы
   страницу можно было открыть в обычном браузере (localhost или ?dev=1).
   Вынесен из app.js отдельным файлом — обычным пользователям он не отдаётся.
   Подключается из boot.js только когда демо-режим действительно нужен. */
// ── Локальный демо-режим ─────────────────────────────────────────────────────
// Мини-апп рассчитан на запуск внутри Telegram/ВК (там есть подписанный initData).
// Чтобы открыть и проверить его в обычном браузере (локально), включаем демо-режим:
// подменяем сетевые ответы правдоподобными учебными данными. Ничего не уходит наружу.
// Включается на localhost / 127.0.0.1 / file:// или при ?dev=1, когда нет initData.

// Демо-состояние рассылки «расписание в чат».
let demoDigest = false;
// Демо-состояние кнопок расписания в чате с ботом.
let demoBotKeys = false;

// Демо-реклама: картинки рисуем SVG, чтобы не тащить файлы в репозиторий.
function demoBannerImage(w, h, from, to, title, note) {
  const big = h > 300;
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}"><defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="${from}"/><stop offset="1" stop-color="${to}"/></linearGradient></defs><rect width="${w}" height="${h}" fill="url(#g)"/><text x="60" y="${big ? 300 : 118}" font-family="system-ui" font-size="${big ? 84 : 64}" font-weight="700" fill="#fff">${title}</text>${big ? `<text x="60" y="390" font-family="system-ui" font-size="44" fill="#fff" opacity=".85">${note}</text>` : ""}</svg>`;
  return "data:image/svg+xml;charset=utf-8," + encodeURIComponent(svg);
}
const DEMO_BANNERS = [
  { id: "top1", place: "top", image: demoBannerImage(1200, 200, "#FF7A45", "#E6386E", "Кофейня у корпуса · −20%"), link: "https://example.com/coffee" },
  { id: "main1", place: "main", slot: 1, image: demoBannerImage(1200, 600, "#3867FF", "#7A3CFF", "Курсы английского", "Первое занятие бесплатно"), link: "https://t.me/TimoraTable" },
  { id: "main2", place: "main", slot: 2, image: demoBannerImage(1200, 600, "#17A673", "#0E7A5F", "Стажировка в ИТ", "Набор до конца сентября"), link: "https://example.com/intern" },
];
let demoAdsOff = false;
let demoChats = [];

// Демо посещаемости: вы — староста ИП-514, у вас две заявки одногруппников.
const demoRoles = { available: true, number: 1042, enabled: false, consent: false, badge: "none", verified: false,
  role: "student", request: "", note: "", lastName: "", firstName: "", middleName: "", group: "", blocked: false,
  approvers: 1, supportUrl: "https://t.me/timora_support" };
const demoInvite = code => ({ code, group: "ИП-514", createdAt: Date.now() / 1000,
  telegramLink: `https://t.me/TimoraTable_bot?start=join-${code}`, vkLink: `https://vk.com/app54758038#join=${code}` });
let demoCabinet = { group: "ИП-514", role: "starosta", invite: demoInvite("482915"),
  requests: [
    { userId: "u-2", number: 1043, fullName: "Петров Пётр Петрович", role: "student", badge: "none", request: "student", duplicate: false, self: false, inRoster: true },
    { userId: "u-4", number: 1045, fullName: "Кузнецов Олег Ильич", role: "student", badge: "none", request: "student", duplicate: false, self: false, inRoster: true },
    { userId: "u-3", number: 1044, fullName: "Сидорова Анна Сергеевна", role: "student", badge: "none", request: "student", duplicate: true, self: false, inRoster: true },
  ],
  members: [
    { userId: "u-1", number: 1042, fullName: "Иванов Иван Иванович", role: "starosta", badge: "gold", request: "", duplicate: false, self: true },
    { userId: "u-5", number: 1046, fullName: "Орлова Мария Андреевна", role: "student", badge: "blue", request: "", duplicate: false, self: false, method: "code" },
  ] };
let demoGroupNotes = [];
let demoCerts = [
  { id: "5512", text: "По месту требования", amount: "2", created: "20.09.2026", updated: "22.09.2026", status: "Готова к выдаче", stage: "ready" },
  { id: "5401", text: "Результаты сессии", amount: "1", created: "12.09.2026", updated: "13.09.2026", status: "В работе", stage: "processing" },
  { id: "5170", text: "В органы соцзащиты", amount: "1", created: "01.09.2026", updated: "03.09.2026", status: "Выдана", stage: "issued" },
];
// Демо журнала посещаемости: список группы, три предмета, отметки за прошедшие пары.
const demoAtt = {
  scheme: "plus_minus",
  roster: [
    { id: 1, fullName: "Иванов Иван Иванович", subgroup: "Подгруппа 1", linked: true, badge: "gold" },
    { id: 2, fullName: "Петров Пётр Петрович", subgroup: "Подгруппа 1", linked: true, badge: "blue" },
    { id: 3, fullName: "Сидорова Анна Сергеевна", subgroup: "Подгруппа 2", linked: false, badge: "none" },
    { id: 4, fullName: "Кузнецов Олег Ильич", subgroup: "Подгруппа 2", linked: false, badge: "none" },
    { id: 5, fullName: "Орлова Мария Андреевна", subgroup: "", linked: false, badge: "none" },
  ],
  subjects: [
    { id: 11, discipline: "Программирование на Python", type: "Лабораторные работы", subgroup: "Подгруппа 1", tracked: true, held: 4, total: 16 },
    { id: 12, discipline: "Программирование на Python", type: "Лабораторные работы", subgroup: "Подгруппа 2", tracked: true, held: 4, total: 16 },
    { id: 13, discipline: "Математический анализ", type: "Лекционные занятия", subgroup: "", tracked: true, held: 7, total: 17 },
  ],
  marks: {},
};
// Сегодняшние пары демо-группы: окно отметки считается от текущего времени, чтобы кнопка была видна.
function demoNow() {
  const p = new Intl.DateTimeFormat("ru-RU", { timeZone: "Asia/Novosibirsk", year: "numeric", month: "2-digit", day: "2-digit",
    hour: "2-digit", minute: "2-digit", hour12: false }).formatToParts(new Date());
  const v = Object.fromEntries(p.filter(x => x.type !== "literal").map(x => [x.type, x.value]));
  return { date: `${v.year}-${v.month}-${v.day}`, minutes: Number(v.hour) * 60 + Number(v.minute) };
}
function demoTime(minutes) { return `${String(Math.floor(minutes / 60) % 24).padStart(2, "0")}:${String(minutes % 60).padStart(2, "0")}`; }
const demoCheckins = {};
let demoNotes = [];            // личные заметки к парам (в демо — в памяти вкладки)
let demoNoteId = 1;
function demoMyClasses() {
  const now = demoNow();
  const list = [
    { subjectId: 11, name: "Английский язык", type: "Практические занятия", subgroup: "Подгруппа 1", start: demoTime(now.minutes - 5), mode: "geo",
      room: "а.422 (К.5)", place: "корпуса №5 (Б. Богаткова, 51)", radius: 75 },
    { subjectId: 13, name: "Математический анализ", type: "Лекционные занятия", subgroup: "", start: demoTime(now.minutes + 90), mode: "code" },
  ];
  return list.map(c => {
    const [h, m] = c.start.split(":").map(Number);
    const start = h * 60 + m;
    return { ...c, date: now.date, end: demoTime(start + 95), opens: `${now.date}T${demoTime(start - 10)}`,
      closes: `${now.date}T${demoTime(start + 20)}`, open: now.minutes >= start - 10 && now.minutes <= start + 20,
      status: demoCheckins[c.subjectId] || "", markedBy: "", markedAt: null };
  });
}
function demoOverview() {
  const today = demoMyClasses().map(c => ({ subjectId: c.subjectId, discipline: c.name, type: c.type, subgroup: c.subgroup,
    date: c.date, start: c.start, end: c.end, mode: c.subjectId === 11 ? "code" : c.mode, open: c.open, opens: c.opens,
    closes: c.closes, present: c.subjectId === 11 ? 1 : 0, total: 3 }));
  return { group: "ИП-514", role: "starosta", isStarosta: true, scheme: demoAtt.scheme, mode: demoAtt.mode || "tap",
    modes: { tap: "Просто отметиться", code: "Код в аудитории", geo: "По геолокации", geo_code: "Геолокация и код",
      starosta: "Отмечает только староста" }, today, radius: demoAtt.radius || 75, radii: [50, 75, 100],
    points: demoAtt.points || [], maxPoints: 3,
    schemes: { plus_minus: "+ был, − не был", n: "«н» у отсутствующих", check: "✓ у присутствующих" },
    subjects: demoAtt.subjects, roster: demoAtt.roster, members: demoCabinet.members,
    subgroups: ["Подгруппа 1", "Подгруппа 2"] };
}
function demoJournal(subjectId) {
  const subject = demoAtt.subjects.find(s => s.id === subjectId);
  const dates = ["2026-09-02", "2026-09-09", "2026-09-16", "2026-09-23", "2026-09-30", "2026-10-07", "2026-10-14"].slice(0, subject.held);
  const columns = dates.map(date => ({ date, start: subject.type.startsWith("Лек") ? "08:00" : "10:15", end: "" }));
  const students = demoAtt.roster.filter(p => !subject.subgroup || !p.subgroup || p.subgroup === subject.subgroup).map(p => {
    const marks = columns.map((c, i) => demoAtt.marks[`${subjectId}|${c.date}|${p.id}`] ?? (i < columns.length - 1 ? (p.id + i) % 5 ? "present" : "absent" : ""));
    const present = marks.filter(m => m === "present").length, absent = marks.filter(m => m === "absent").length;
    const via = marks.map((m, i) => m === "present" && (p.id + i) % 3 === 0 ? `geo:${20 + (p.id * 7 + i * 11) % 50}` : "");
    return { ...p, marks, via, percent: present + absent ? Math.round(present * 100 / (present + absent)) : null };
  });
  return { subject, scheme: demoAtt.scheme, columns, students, upcoming: subject.total - subject.held };
}
function demoAttAnswer(u, body) {
  if (u.endsWith("/att/overview")) return demoOverview();
  if (u.endsWith("/att/me")) return { state: "ok", group: "ИП-514", classes: demoMyClasses() };
  if (u.endsWith("/att/checkin")) {
    const target = demoMyClasses().find(c => c.subjectId === body.subjectId);
    if (target && target.mode.startsWith("geo") && body.lat == null) {
      return { __error: "Нужна геолокация: разрешите Timora доступ к местоположению и попробуйте ещё раз." };
    }
    demoCheckins[body.subjectId] = "present";
    return { status: "present" };
  }
  if (u.endsWith("/att/my")) return { state: "ok", group: "ИП-514", scheme: demoAtt.scheme, subjects: [
    { subjectId: 11, discipline: "Программирование на Python", type: "Лабораторные работы", subgroup: "Подгруппа 1", held: 4, total: 16,
      present: 3, absent: 1, excused: 0, percent: 75, classes: [{ date: "2026-09-02", start: "10:15", status: "present" },
        { date: "2026-09-09", start: "10:15", status: "absent" }, { date: "2026-09-16", start: "10:15", status: "present" },
        { date: "2026-09-23", start: "10:15", status: "present" }] },
    { subjectId: 13, discipline: "Математический анализ", type: "Лекционные занятия", subgroup: "", held: 7, total: 17,
      present: 4, absent: 3, excused: 0, percent: 57, classes: [] }] };
  if (u.endsWith("/att/code")) {
    const left = 30 - Math.floor(Date.now() / 1000) % 30;
    return { code: String(1000 + Math.floor(Date.now() / 30000) % 9000), secondsLeft: left, period: 30, present: 1, total: 3, open: true,
      closes: `${demoNow().date}T23:59` };
  }
  if (u.endsWith("/att/journal")) return demoJournal(body.subjectId);
  if (u.endsWith("/att/mark")) {
    const column = body.date;
    demoAtt.marks[`${body.subjectId}|${column}|${body.studentId}`] = body.status;
    const row = demoJournal(body.subjectId).students.find(p => p.id === body.studentId);
    return { status: body.status, percent: row ? row.percent : null };
  }
  if (u.endsWith("/att/column")) {
    const journal = demoJournal(body.subjectId);
    journal.students.forEach((p, r) => {
      const c = journal.columns.findIndex(col => col.date === body.date);
      if (!journal.students[r].marks[c]) demoAtt.marks[`${body.subjectId}|${body.date}|${p.id}`] = "present";
    });
    return demoJournal(body.subjectId);
  }
  if (u.endsWith("/att/settings")) {
    if (body.scheme) demoAtt.scheme = body.scheme;
    if (body.mode) demoAtt.mode = body.mode;
    if (body.radius) demoAtt.radius = body.radius;
    if (body.subjectId && body.subjectMode !== undefined) demoAtt.subjects = demoAtt.subjects.map(s => s.id === body.subjectId ? { ...s, mode: body.subjectMode } : s);
    if (body.subjectId && body.tracked !== undefined) demoAtt.subjects = demoAtt.subjects.map(s => s.id === body.subjectId ? { ...s, tracked: body.tracked } : s);
    return demoOverview();
  }
  if (u.endsWith("/att/roster/preview")) {
    const lines = String(body.text || "Новиков Никита 1\nСмирнова Ольга 2").split("\n").filter(Boolean);
    const rows = lines.map(line => ({ fullName: line.replace(/\s+\d$/, "").trim(), subgroup: /\d$/.test(line) ? `Подгруппа ${line.trim().slice(-1)}` : "" }));
    return { rows, skipped: [], subgroups: { "Подгруппа 1": rows.filter(r => r.subgroup === "Подгруппа 1").length } };
  }
  if (u.endsWith("/att/roster/save")) {
    demoAtt.roster = body.rows.map((r, i) => ({ id: 100 + i, fullName: r.fullName, subgroup: r.subgroup, linked: false, badge: "none" }));
    return { counts: { added: body.rows.length, updated: 0, removed: 5, total: body.rows.length }, ...demoOverview() };
  }
  if (u.endsWith("/att/roster/student")) {
    demoAtt.roster = body.remove ? demoAtt.roster.filter(p => p.id !== body.studentId)
      : demoAtt.roster.map(p => p.id === body.studentId ? { ...p, subgroup: body.subgroup } : p);
    return demoOverview();
  }
  if (u.endsWith("/att/deputy")) return demoOverview();
  if (u.endsWith("/att/points")) {
    demoAtt.points = (body.points || []).map((pt, i) => ({ lat: +pt.lat.toFixed(6), lon: +pt.lon.toFixed(6), title: pt.title || `Точка ${i + 1}` }));
    return demoOverview();
  }
  if (u.endsWith("/att/export")) return { url: "data:text/plain,demo", fileName: "demo.xlsx", sent: true };
  return null;
}
function demoRolesAnswer(u, body) {
  if (u.endsWith("/roles/settings")) {
    if (body.enabled && !demoRoles.consent && !body.consent) return { error: "Нужно согласие" };
    Object.assign(demoRoles, { enabled: !!body.enabled, consent: demoRoles.consent || !!body.consent });
    return demoRoles;
  }
  if (u.endsWith("/roles/apply")) {
    Object.assign(demoRoles, { lastName: body.lastName, firstName: body.firstName, middleName: body.middleName,
      group: (body.group || "ИП-514").toUpperCase(), request: body.role });
    if (body.code === "482915") {
      Object.assign(demoRoles, { request: "", verified: true, badge: "blue", role: "student" });
      return { ...demoRoles, joined: true };
    }
    if (body.code) return { error: "Код группы не подошёл" };
    // Демо: заявка старосты сразу «одобрена», чтобы посмотреть жёлтую галочку и кабинет.
    if (body.role === "starosta") Object.assign(demoRoles, { request: "", verified: true, role: "starosta", badge: "gold" });
    return demoRoles;
  }
  if (u.endsWith("/roles/group")) return demoCabinet;
  if (u.endsWith("/roles/invite")) {
    if (body.reset) demoCabinet = { ...demoCabinet, invite: demoInvite(String(100000 + Math.floor(Math.random() * 900000))) };
    return demoCabinet;
  }
  if (u.endsWith("/roles/approve_roster")) {
    const ok = demoCabinet.requests.filter(p => p.inRoster && !p.duplicate);
    demoCabinet = { ...demoCabinet, requests: demoCabinet.requests.filter(p => !ok.includes(p)),
      members: [...demoCabinet.members, ...ok.map(p => ({ ...p, badge: "blue", request: "" }))] };
    return { ...demoCabinet, approved: ok.length };
  }
  if (u.endsWith("/roles/revoke")) {
    demoCabinet = { ...demoCabinet, members: demoCabinet.members.filter(p => p.userId !== body.userId) };
    return demoCabinet;
  }
  if (u.endsWith("/roles/decide")) {
    const person = demoCabinet.requests.find(p => p.userId === body.userId);
    demoCabinet = { ...demoCabinet, requests: demoCabinet.requests.filter(p => p.userId !== body.userId),
      members: body.approve && person ? [...demoCabinet.members, { ...person, badge: "blue", request: "" }] : demoCabinet.members };
    return demoCabinet;
  }
  if (u.endsWith("/roles")) return demoRoles;
  return null;
}


function installDemoBackend() {
  const today = startOfToday();
  const future = n => ddmmyyyy(addDays(today, n));

  const GROUPS = [
    { name: "ИП-514", institute: "Институт информатики и вычислительной техники", course: 4 },
    { name: "ИП-513", institute: "Институт информатики и вычислительной техники", course: 4 },
    { name: "ИВТ-311", institute: "Институт информатики и вычислительной техники", course: 3 },
    { name: "МРМ-221", institute: "Институт радиотехники и связи", course: 2 },
    { name: "ЭК-118", institute: "Институт экономики и менеджмента", course: 1 },
  ];

  const T = {
    1: [ // Пн
      { start: "08:30", end: "10:05", name: "Математический анализ", type: "Лекция", room: "315", teachers: ["Иванова А. П."] },
      { start: "10:15", end: "11:50", name: "Программирование на Python", type: "Практика", room: "401", teachers: ["Петров С. В."] },
      { start: "12:20", end: "13:55", name: "Базы данных", type: "Лабораторная", room: "210", teachers: ["Сидорова М. И."] },
    ],
    2: [ // Вт
      { start: "10:15", end: "11:50", name: "Операционные системы", type: "Лекция", room: "312", teachers: ["Кузнецов Д. А."] },
      { start: "12:20", end: "13:55", name: "Физика", type: "Лабораторная", room: "118", teachers: ["Орлов В. Н."] },
    ],
    3: [ // Ср
      { start: "08:30", end: "10:05", name: "Сети и телекоммуникации", type: "Лекция", room: "405", teachers: ["Морозова Е. К."] },
      // Пара по подгруппам: у каждой свой преподаватель и кабинет (как присылает сервер).
      { start: "10:15", end: "11:50", name: "Программирование на Python", type: "Лабораторная", room: "а.422 (К.5) / а.419 (К.1)",
        teachers: ["Петров С. В.", "Орлов В. Н."], subgroups: [
          { subgroup: "Подгруппа 1", teachers: ["Петров С. В."], room: "а.422 (К.5)" },
          { subgroup: "Подгруппа 2", teachers: ["Орлов В. Н."], room: "а.419 (К.1)" },
        ] },
      { start: "12:20", end: "13:55", name: "Английский язык", type: "Практика", room: "207", teachers: ["Волкова Н. С."] },
    ],
    4: [ // Чт
      { start: "10:15", end: "11:50", name: "Дискретная математика", type: "Лекция", room: "315", teachers: ["Иванова А. П."] },
      { start: "12:20", end: "13:55", name: "Базы данных", type: "Практика", room: "210", teachers: ["Сидорова М. И."] },
    ],
    5: [ // Пт
      { start: "08:30", end: "10:05", name: "Операционные системы", type: "Практика", room: "312", teachers: ["Кузнецов Д. А."] },
      { start: "10:15", end: "11:50", name: "Физическая культура", type: "Практика", room: "Спортзал", teachers: [] },
    ],
  };
  const lessonsFor = dateStr => {
    const [d, m, y] = String(dateStr || "").split(".").map(Number);
    if (!d) return [];
    return (T[new Date(y, m - 1, d).getDay()] || []).map(x => ({ ...x }));
  };

  const EXAMS = [
    { date: future(9), time: "09:00", discipline: "Математический анализ", kind: "preexam", room: "315", status: "upcoming" },
    { date: future(11), time: "10:00", discipline: "Математический анализ", kind: "exam", room: "315", status: "upcoming" },
    { date: future(18), time: "09:00", discipline: "Операционные системы", kind: "exam", room: "312", status: "upcoming" },
    { date: future(25), time: "13:00", discipline: "Базы данных", kind: "retake", room: "210", status: "upcoming" },
  ];

  // Как в зачётке СибГУТИ: шкала 0–2, контрольные точки и итоговые оценки, период контроля.
  const GRADES = [
    { discipline: "Программирование на Python", controlType: "Контрольная точка", value: "1", sourceTitle: "1 семестр 2025/2026" },
    { discipline: "Программирование на Python", controlType: "Экзамен", value: "2", sourceTitle: "1 семестр 2025/2026" },
    { discipline: "Базы данных", controlType: "Контрольная точка", value: "1", sourceTitle: "1 семестр 2025/2026" },
    { discipline: "Математический анализ", controlType: "Экзамен", value: "1", sourceTitle: "1 семестр 2025/2026" },
    { discipline: "Сети и телекоммуникации", controlType: "Экзамен", value: "2", sourceTitle: "2 семестр 2025/2026" },
    { discipline: "Английский язык", controlType: "Зачёт", value: "зачтено", sourceTitle: "2 семестр 2025/2026" },
    { discipline: "Физика", controlType: "Экзамен", value: "0", sourceTitle: "2 семестр 2024/2025" },
  ];

  // СибГУТИ, Новосибирск — корпуса и службы рядом (учебные координаты).
  const PLACES = [
    { id: "guk", name: "Главный корпус (ГУК)", type: "building", typeTitle: "Учебный корпус", address: "ул. Кирова, 86", lat: 54.9846, lon: 82.9157 },
    { id: "k2", name: "Корпус №2", type: "building", typeTitle: "Учебный корпус", address: "ул. Кирова, 86/1", lat: 54.9853, lon: 82.9176 },
    { id: "lab", name: "Лабораторный корпус", type: "building", typeTitle: "Учебный корпус", address: "ул. Бориса Богаткова, 63", lat: 54.9861, lon: 82.9192 },
    { id: "dorm3", name: "Общежитие №3", type: "dormitory", typeTitle: "Общежитие", address: "ул. Кирова, 84", lat: 54.9838, lon: 82.9149 },
    { id: "voenkom", name: "Военно-учётный стол", type: "service", typeTitle: "Служба", address: "ул. Кирова, 86, каб. 105", lat: 54.9844, lon: 82.9161 },
    { id: "social", name: "Отдел соцподдержки", type: "service", typeTitle: "Служба", address: "ул. Кошурникова, 29", lat: 54.9902, lon: 82.9271 },
  ];

  const demoRoute = body => {
    const R = 6371000, rad = x => x * Math.PI / 180;
    const dLat = rad(body.to_lat - body.from_lat), dLon = rad(body.to_lon - body.from_lon);
    const a = Math.sin(dLat / 2) ** 2 + Math.cos(rad(body.from_lat)) * Math.cos(rad(body.to_lat)) * Math.sin(dLon / 2) ** 2;
    const distance = Math.round(R * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a)) * 1.3);
    const speed = body.mode === "car" ? 8.3 : body.mode === "transit" ? 5.0 : 1.4; // м/с
    const geometry = Array.from({ length: 9 }, (_, i) => {
      const t = i / 8;
      return [body.from_lat + (body.to_lat - body.from_lat) * t, body.from_lon + (body.to_lon - body.from_lon) * t];
    });
    const ll = `${body.to_lat},${body.to_lon}`;
    return {
      distance, duration: Math.round(distance / speed), engine: "straight", geometry,
      links: {
        twogis: `https://2gis.ru/directions/points/${body.from_lon},${body.from_lat};${body.to_lon},${body.to_lat}`,
        yandex: `https://yandex.ru/maps/?rtext=${body.from_lat},${body.from_lon}~${ll}`,
        google: `https://www.google.com/maps/dir/${body.from_lat},${body.from_lon}/${ll}`,
        apple: `https://maps.apple.com/?saddr=${body.from_lat},${body.from_lon}&daddr=${ll}`,
      },
    };
  };

  const json = obj => new Response(JSON.stringify(obj), { status: 200, headers: { "Content-Type": "application/json" } });
  const realFetch = window.fetch.bind(window);
  window.fetch = (url, opts = {}) => {
    const u = String(url);
    let body = {};
    try { body = opts.body ? JSON.parse(opts.body) : {}; } catch (e) { /* не-JSON тело */ }
    if (u.includes("/api/mini/att/")) {
      const answer = demoAttAnswer(u, body);
      if (answer?.__error) return new Promise(r => setTimeout(() => r(new Response(JSON.stringify({ detail: answer.__error }),
        { status: 400, headers: { "Content-Type": "application/json" } })), 250));
      if (answer) return new Promise(r => setTimeout(() => r(json(answer)), 250));
    }
    if (u.includes("/api/mini/retakes")) {
      // Демо пересдач: обе сессии, одна уже прошла, у одной ещё нет даты.
      const later = obj => new Promise(r => setTimeout(() => r(json(obj)), 300));
      const subs = window.__demoRetakeSubs || (window.__demoRetakeSubs = new Set());
      if (u.endsWith("/retakes/subscriptions")) return later({ keys: [...subs] });
      if (u.endsWith("/retakes/subscribe")) { if (body.on) subs.add(body.key); else subs.delete(body.key); return later({ ok: true, on: body.on }); }
      const summer = "Летняя сессия 2025/2026", winter = "Зимняя сессия 2025/2026";
      const retakes = [
        { key: "r1", discipline: "Физика", control: "Экзамен", date: "30.10.2026, 17:25", day: "2026-10-30", time: "17:25", room: "1-301", teacher: "Лубский В. В.", department: "Физики", session: summer, sessionKind: "summer" },
        { key: "r2", discipline: "Математика", control: "Зачёт с оценкой", date: "05.11.2026, 15:30", day: "2026-11-05", time: "15:30", room: "1-648", teacher: "Трофимов В. К.", department: "ВМ", session: summer, sessionKind: "summer" },
        { key: "r3", discipline: "История", control: "Зачёт", date: "", day: "", time: "", room: "", teacher: "", department: "ИиП", note: "Дату кафедра сообщит позже", session: winter, sessionKind: "winter" },
        { key: "r4", discipline: "Физика", control: "Экзамен", date: "16.10.2026, 17:25", day: "2026-10-16", time: "17:25", room: "1-301", teacher: "Лубский В. В.", department: "Физики", session: winter, sessionKind: "winter", past: true },
      ];
      return later({ retakes, sessions: [{ title: summer, kind: "summer", count: 2 }, { title: winter, kind: "winter", count: 2 }] });
    }
    if (u.includes("/api/mini/sheets/")) {
      // Демо «Мои таблицы»: ведомость, где студент Иван Иванов — в 14-й строке.
      const demoSheets = window.__demoSheets || (window.__demoSheets = [{ id: "demo1", title: "Физика — лабораторные", match: "" }]);
      const later = obj => new Promise(r => setTimeout(() => r(json(obj)), 300));
      if (u.endsWith("/sheets/list")) return later({ sheets: demoSheets });
      if (u.endsWith("/sheets/add")) { const sheet = { id: "demo" + (demoSheets.length + 1), title: body.title || "Таблица", match: body.match || "" }; demoSheets.push(sheet); return later({ sheet }); }
      if (u.endsWith("/sheets/remove")) { window.__demoSheets = demoSheets.filter(s => s.id !== body.id); return later({ ok: true }); }
      if (u.endsWith("/sheets/update")) return later({ ok: true });
      if (u.endsWith("/sheets/view")) {
        const names = ["Алексеев Артём", "Белова Дарья", "Васильев Глеб", "Григорьева Ева", "Дмитриев Жан", "Егорова Злата",
          "Жуков Илья", "Зайцева Кира", "Ильин Лев", "Ковалёва Мила", "Лебедев Никита", "Морозова Ольга", "Новиков Павел",
          "Иванов Иван", "Орлова Рита", "Петров Семён", "Романова Таня", "Смирнов Устин"];
        const rows = names.map((n, i) => [String(i + 1), n, String(3 + (i % 3)), String(5 - (i % 2)), i % 4 ? "зачёт" : "", (3.5 + (i % 3) / 2).toFixed(1)]);
        // Демо: у таблицы два листа — переключатель виден и работает.
        const tabs = [{ gid: "1", name: "Осень 2026" }, { gid: "2", name: "Весна 2026" }];
        const gid = body.gid || "1";
        const current = tabs.some(t => t.gid === gid) ? gid : "1";
        return later({ id: body.id, title: demoSheets.find(s => s.id === body.id)?.title || "Таблица",
          preamble: [current === "1" ? "Ведомость по физике, ИП-514, осень 2026" : "Ведомость по физике, ИП-514, весна 2026"],
          header: ["№", "ФИО", "Лаб 1", "Лаб 2", "Допуск", "Средний"],
          rows, mine: [13], matchedBy: "Иванов Иван", truncated: false, fetchedAt: Date.now() / 1000,
          tabs: tabs.map(t => ({ ...t, current: t.gid === current })), gid: current });
      }
    }
    if (u.includes("/api/mini/sync/")) {
      if (u.endsWith("/sync/settings")) return Promise.resolve(json({ settings: {} }));
      if (u.endsWith("/sync/avatar")) return Promise.resolve(json({ avatar: null }));
      return Promise.resolve(json({ ok: true, updated: false, version: 0 }));
    }
    if (u.includes("/api/mini/notes/")) {
      let answer = { ok: true };
      if (u.endsWith("/notes/list")) answer = { notes: demoNotes, groupNotes: body.withGroup ? demoGroupNotes : undefined,
        canShare: demoRoles.badge === "gold", groupMember: demoRoles.verified };
      if (u.endsWith("/notes/save") && body.shared) {
        const note = { id: body.id || demoNoteId++, date: body.date, start: body.start, name: body.name, type: body.type,
          text: String(body.text || "").trim(), updatedAt: Date.now() / 1000, shared: true, author: "Староста · Иванов И." };
        demoGroupNotes = demoGroupNotes.filter(n => n.id !== note.id).concat(note);
        return new Promise(r => setTimeout(() => r(json({ note })), 200));
      }
      if (u.endsWith("/notes/delete") && body.shared) {
        demoGroupNotes = demoGroupNotes.filter(n => n.id !== body.id);
        return new Promise(r => setTimeout(() => r(json({ ok: true })), 200));
      }
      if (u.endsWith("/notes/save")) {
        const note = { id: body.id || demoNoteId++, date: body.date, start: body.start, name: body.name, type: body.type,
          text: String(body.text || "").trim(), updatedAt: Date.now() / 1000 };
        demoNotes = demoNotes.filter(n => n.id !== note.id).concat(note);
        answer = { note };
      }
      if (u.endsWith("/notes/delete")) demoNotes = demoNotes.filter(n => n.id !== body.id);
      return new Promise(r => setTimeout(() => r(json(answer)), 200));
    }
    if (u.includes("/api/mini/certificates")) {
      if (u.endsWith("/certificates/order")) {
        demoCerts = [{ id: String(6000 + demoCerts.length), text: body.type, amount: String(body.amount || 1),
          created: new Date().toLocaleDateString("ru-RU"), updated: "", status: "Новая", stage: "submitted" }, ...demoCerts];
        return new Promise(r => setTimeout(() => r(json({ ok: true, items: demoCerts })), 900));
      }
      return new Promise(r => setTimeout(() => r(json({ items: demoCerts, maxAmount: 4,
        types: ["В Пенсионный фонд", "По месту требования", "Результаты сессии", "История приказов", "В органы соцзащиты"] })), 500));
    }
    if (u.includes("/api/mini/roles")) {
      const answer = demoRolesAnswer(u, body);
      if (answer) return new Promise(r => setTimeout(() => r(json(answer)), 250));
    }
    if (u.includes("/api/mini/session")) return Promise.resolve(json({
      platform: "telegram",
      profile: { firstName: "Иван", lastName: "Петров", email: "", group: "ИП-514", hasAvatar: false },
      eios: { login: "ip514@sibsutis", saved: true },
      user: { id: 1, firstName: "Иван", lastName: "Петров", username: "ivan_petrov", photoUrl: "" },
      link: { state: "linked", username: "ivan_petrov", name: "Иван Петров", channelUrl: "https://t.me/TimoraTable" },
      group: "ИП-514", linkedDevice: false,
      digest: { enabled: demoDigest, hour: 7 },
      botKeyboard: { enabled: demoBotKeys },
      roles: demoRoles,
      notesCount: demoNotes.length,
      sync: { institution: "sibsutis", settings: {}, avatar: { version: 0, source: "" } },
      connected: { app: true },
      banners: demoAdsOff ? [] : DEMO_BANNERS, adsOff: demoAdsOff, rotateSeconds: 5,
    }));
    if (u.includes("/api/mini/ads")) return new Promise(r => setTimeout(() => {
      demoAdsOff = !!body.off;
      r(json({ adsOff: demoAdsOff, banners: demoAdsOff ? [] : DEMO_BANNERS, rotateSeconds: 5 }));
    }, 300));
    if (u.includes("/api/mini/banner/event")) return Promise.resolve(json({ ok: true }));
    if (u.includes("/api/mini/botkeys")) return new Promise(r => setTimeout(() => {
      demoBotKeys = !!body.enabled;
      r(json({ enabled: demoBotKeys }));
    }, 400));
    if (u.includes("/api/mini/digest")) return new Promise(r => setTimeout(() => {
      demoDigest = !!body.enabled;
      r(json({ enabled: demoDigest, hour: 7 }));
    }, 400));
    if (u.includes("/api/mini/institutions")) return Promise.resolve(json({ items: [
      { id: "sibsutis", short: "СибГУТИ", name: "Сибирский государственный университет телекоммуникаций и информатики", features: ["schedule", "exams", "teachers", "groups", "grades", "certificates"], coming_soon: [] },
      { id: "nstu", short: "НГТУ", name: "Новосибирский государственный технический университет", features: ["schedule", "groups"], coming_soon: ["exams", "teachers", "grades", "certificates"] },
      { id: "nsuada", short: "НГУАДИ", name: "Новосибирский государственный университет архитектуры, дизайна и искусств", features: ["schedule", "groups"], coming_soon: ["exams", "teachers", "grades", "certificates"] },
    ] }));
    if (u.includes("/api/mini/groups")) return Promise.resolve(json({ groups: GROUPS }));
    // Раньше общего «/api/mini/schedule»: includes() иначе перехватил бы и неделю.
    if (u.includes("/api/mini/schedule/range")) {
      const [d, m, y] = String(body.start).split(".").map(Number);
      const [ed, em, ey] = String(body.end || body.start).split(".").map(Number);
      const span = Math.min(140, Math.round((new Date(ey, em - 1, ed) - new Date(y, m - 1, d)) / 86400000) + 1) || 7;
      const days = {};
      for (let i = 0; i < span; i++) {
        const date = new Date(y, m - 1, d + i);
        const label = `${String(date.getDate()).padStart(2, "0")}.${String(date.getMonth() + 1).padStart(2, "0")}.${date.getFullYear()}`;
        days[label] = lessonsFor(label);
      }
      return new Promise(r => setTimeout(() => r(json({ days })), 250));
    }
    if (u.includes("/api/mini/schedule")) return Promise.resolve(json({ lessons: lessonsFor(body.date) }));
    // Раньше общего «/api/mini/chats»: includes() иначе перехватил бы и эти адреса.
    if (u.includes("/api/mini/chats/invite")) {
      const chat = { chatId: -1000 - demoChats.length, title: "Группа ИП-514 · общий чат", institution: body.institution, group: body.group,
        daily: body.daily, time: body.time, changes: body.changes, ads: body.ads };
      setTimeout(() => demoChats.push(chat), 4000);          // «бот добавлен» через пару секунд
      return Promise.resolve(json({ link: "https://t.me/TimoraTable_bot?startgroup=gDEMO", expiresIn: 1800 }));
    }
    if (u.includes("/api/mini/chats/update")) {
      const index = demoChats.findIndex(c => c.chatId === body.chatId);
      if (index >= 0) demoChats[index] = { ...demoChats[index], ...body, chatId: demoChats[index].chatId };
      return Promise.resolve(json({ chat: demoChats[index] }));
    }
    if (u.includes("/api/mini/chats/remove")) {
      demoChats = demoChats.filter(c => c.chatId !== body.chatId);
      return Promise.resolve(json({ ok: true }));
    }
    if (u.includes("/api/mini/chats")) return new Promise(r => setTimeout(() => r(json({ chats: demoChats })), 200));
    if (u.includes("/api/mini/teacher-schedule")) {
      const titles = ["Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота"];
      const days = titles.map((title, i) => ({ title, date: "", lessons: i % 2 ? [] : [
        { start: "08:00", end: "09:35", name: "Дискретная математика", type: "Лекция", room: "315", teachers: [body.teacher], groups: ["ИП-511", "ИП-512", "ИП-514"] },
        { start: "10:15", end: "11:50", name: "Дискретная математика", type: "Практика", room: "412", teachers: [body.teacher], groups: ["ИП-514"] },
      ] }));
      return new Promise(r => setTimeout(() => r(json({ days })), 300));
    }
    if (u.includes("/api/mini/teachers")) return Promise.resolve(json({ teachers: [
      { name: "Иванова Анна Петровна", subjects: ["Дискретная математика", "Теория графов"] },
      { name: "Сидоров Михаил Игоревич", subjects: ["Базы данных"] },
      { name: "Петров Олег Сергеевич", subjects: ["Физика"] },
    ] }));
    if (u.includes("/api/mini/vk/status")) return Promise.resolve(json({ state: "notLinked", linked: false }));
    if (u.includes("/api/mini/subscription")) return Promise.resolve(json({ state: "linked", username: "ivan_petrov" }));
    if (u.includes("/api/mini/exams")) return Promise.resolve(json({ exams: EXAMS }));
    if (u.includes("/api/mini/grades")) return Promise.resolve(json({ grades: GRADES }));
    if (u.includes("/api/mini/group")) return Promise.resolve(json({ ok: true, group: body.group }));
    if (u.includes("/api/mini/profile")) return Promise.resolve(json({ ok: true, profile: { firstName: "Иван", lastName: "Петров", email: body.email || "", group: "ИП-514" } }));
    if (u.includes("/api/mini/unlink")) return Promise.resolve(json({ ok: true }));
    if (u.includes("/api/mini/places")) return Promise.resolve(json({ items: PLACES, city: null }));
    if (u.includes("/api/mini/route")) return Promise.resolve(json(demoRoute(body)));
    if (u.includes("novosibirsk.geojson")) return Promise.resolve(json({ type: "FeatureCollection", features: [] }));
    return realFetch(url, opts);
  };

  if (document.body) {
    const badge = document.createElement("div");
    badge.textContent = "Демо-режим · учебные данные";
    badge.style.cssText = "position:fixed;left:50%;top:8px;transform:translateX(-50%);z-index:200;background:#141414;color:#fff;font:600 12px/1 system-ui,-apple-system,sans-serif;padding:7px 14px;border-radius:999px;opacity:.9;box-shadow:0 6px 20px rgba(0,0,0,.25)";
    document.body.appendChild(badge);
    setTimeout(() => badge.remove(), 4500);
  }
}
