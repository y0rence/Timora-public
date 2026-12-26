const assert = require("node:assert/strict");
const { test } = require("node:test");
const { app } = require("./app.fixture.cjs");

// GRADES: зачёт — положительная оценка. Раньше отметка («зачёт», «зачтено», «зач.») не была числом и
// выпадала из среднего балла: предмет с одним зачётом показывал «—», зачёты не входили в «N предметов»
// и не поднимали средний балл, а плашка уровня могла оставаться красной «Низкой».
// Все проверки — на реальной разметке, которую рендерят renderAverageCard и renderGradesScreen.

const grade = (discipline, controlType, value) => ({ discipline, controlType, value });

/** Открыть «Учёбу» с зачёткой: карточка среднего балла и экран «Оценки» за всё время. */
function showGrades(institution, grades) {
  const a = app();
  a.run(`state.institution = ${JSON.stringify(institution)}; state.grades = ${JSON.stringify(grades)}; renderStudy();`);
  return a;
}

/** Разметка строки предмета на экране «Оценки» — то, что видит студент справа от названия. */
function subjectRow(a, name) {
  const rows = a.elements.get("study-subjects").innerHTML.split('<div class="card compact row between">').slice(1);
  const row = rows.find(html => html.includes(`data-tr="s">${name}</div>`));
  assert.ok(row, `на экране «Оценки» нет строки предмета «${name}»`);
  return row;
}

const shownAverage = row => row.match(/font-weight:700">([^<]*)<\/div>/)[1];

test("GRADES: зачёт входит в средний балл пятёркой: «Математика: 4» и «Физкультура: зачёт» дают 4.50", () => {
  const a = showGrades("ngmu", [grade("Математика", "Экзамен", "4"), grade("Физкультура", "Зачёт", "зачёт")]);
  // (4 + 5) / 2 = 4.5 из 5.
  assert.equal(a.elements.get("study-average").textContent, "4.50");
  assert.equal(a.elements.get("study-average-note").textContent, "из 5");
  assert.match(a.elements.get("grades-subtitle").textContent, /Средний балл 4\.50 из 5/);
  assert.equal(a.elements.get("study-avg-pills").innerHTML, "<span>2 оценки</span><span>2 предмета</span>");
  assert.equal(shownAverage(subjectRow(a, "Математика")), "4.0");
  assert.equal(shownAverage(subjectRow(a, "Физкультура")), "5.0");
});

test("GRADES: в шкале СибГУТИ зачёт — это «2»: «2» + «зачёт» дают 2.00 и уровень «Отличный»", () => {
  const a = showGrades("sibsutis", [grade("Сети и телекоммуникации", "Экзамен", "2"),
    grade("Английский язык", "Зачёт", "зачтено")]);
  // (2 + 2) / 2 = 2 из 2.
  assert.equal(a.elements.get("study-average").textContent, "2.00");
  assert.equal(a.elements.get("study-average-note").textContent, "из 2");
  assert.equal(a.elements.get("study-level").textContent, "Отличный");
  assert.equal(a.elements.get("study-avg-pills").innerHTML, "<span>2 оценки</span><span>2 предмета</span>");
  assert.equal(shownAverage(subjectRow(a, "Английский язык")), "2.0");
});

test("GRADES: зачёт поднимает средний балл — плашка уровня перестаёт быть красной и становится зелёной", () => {
  const sibsutis = showGrades("sibsutis", [grade("Математический анализ", "Экзамен", "1"),
    grade("Английский язык", "Зачёт", "зачёт")]);
  // (1 + 2) / 2 = 1.5 из 2 — «Средний», а не красный «Низкий» (было 1.00).
  assert.equal(sibsutis.elements.get("study-average").textContent, "1.50");
  assert.equal(sibsutis.elements.get("study-level").textContent, "Средний");
  assert.equal(sibsutis.elements.get("study-level").className, "level-pill mid");
  assert.equal(sibsutis.elements.get("study-level-dot").className, "mid");

  const ngmu = showGrades("ngmu", [grade("Математика", "Экзамен", "3"), grade("Физкультура", "Зачёт", "зачёт")]);
  // (3 + 5) / 2 = 4 из 5 — зелёный «Хороший», а не жёлтый «Средний» (было 3.00).
  assert.equal(ngmu.elements.get("study-average").textContent, "4.00");
  assert.equal(ngmu.elements.get("study-level").textContent, "Хороший");
  assert.equal(ngmu.elements.get("study-level").className, "level-pill high");
  assert.equal(ngmu.elements.get("study-level-dot").className, "high");
});

test("GRADES: любую запись зачёта — «зачёт», «Зачтено», «зач.», «зачт.», «зачтено (пересдача)» — средний считает высшим баллом", () => {
  const a = showGrades("ngmu", ["зачёт", "Зачтено", "зач.", "зачт.", "ЗАЧЕТ", "зачтено (пересдача)"]
    .map((value, i) => grade(`Дисциплина ${i + 1}`, "Зачёт", value)));
  // Зачётка из одних зачётов — не «нет данных», а 5.00 из 5.
  assert.equal(a.elements.get("study-average").textContent, "5.00");
  assert.equal(a.elements.get("study-average-note").textContent, "из 5");
  assert.equal(a.elements.get("study-level").textContent, "Отличный");
  assert.equal(a.elements.get("study-avg-pills").innerHTML, "<span>6 оценок</span><span>6 предметов</span>");
  [1, 2, 3, 4, 5, 6].forEach(i => assert.equal(shownAverage(subjectRow(a, `Дисциплина ${i}`)), "5.0", `Дисциплина ${i}`));
});

test("GRADES: незачёт, пересдача и неявка — не зачёт: в среднее не входят и остаются без балла", () => {
  const a = showGrades("ngmu", [grade("Математика", "Экзамен", "4"), grade("Физкультура", "Зачёт", "незачёт"),
    grade("Химия", "Зачёт", "Не зачтено"), grade("Биология", "Экзамен", "пересдача"), grade("История", "Экзамен", "неявка")]);
  // Средний — только по Математике: провалы не считаются ни баллом, ни предметом с баллом.
  assert.equal(a.elements.get("study-average").textContent, "4.00");
  assert.equal(a.elements.get("study-avg-pills").innerHTML, "<span>5 оценок</span><span>1 предмет</span>");
  ["Физкультура", "Химия", "Биология", "История"].forEach(name => assert.equal(shownAverage(subjectRow(a, name)), "—", name));

  const failed = showGrades("ngmu", [grade("Физкультура", "Зачёт", "незачёт")]);
  assert.equal(failed.elements.get("study-average").textContent, "—");
  assert.equal(failed.elements.get("study-average-note").textContent, "нет данных");
});

test("GRADES: «н/я», «неявка на зачёт», «пересдача зачёта», «не допущен к зачёту», «зачёт не сдан» — не зачёт", () => {
  const a = showGrades("ngmu", [grade("Математика", "Экзамен", "4"), grade("Физкультура", "Зачёт", "н/я"),
    grade("Химия", "Зачёт", "Не допущен к зачёту"), grade("Биология", "Зачёт", "зачёт не сдан"),
    grade("География", "Зачёт", "неявка на зачёт"), grade("Литература", "Зачёт", "пересдача зачёта")]);
  // Одно лишь слово «зачёт» в строке балла не даёт: средний — только по Математике.
  assert.equal(a.elements.get("study-average").textContent, "4.00");
  assert.equal(a.elements.get("study-avg-pills").innerHTML, "<span>6 оценок</span><span>1 предмет</span>");
  ["Физкультура", "Химия", "Биология", "География", "Литература"]
    .forEach(name => assert.equal(shownAverage(subjectRow(a, name)), "—", name));
});

test("GRADES: зачёт с оценкой сохраняет свою оценку", () => {
  const a = showGrades("ngmu", [grade("Математика", "Дифференцированный зачёт", "4"),
    grade("Физика", "Зачёт с оценкой", "хорошо"), grade("Химия", "Зачёт с оценкой", "удовлетв.")]);
  // 4, 4 и 3 — среднее 3.67, а не 5.00, если бы считались зачётами.
  assert.equal(a.elements.get("study-average").textContent, "3.67");
  assert.equal(shownAverage(subjectRow(a, "Математика")), "4.0");
  assert.equal(shownAverage(subjectRow(a, "Физика")), "4.0");
  assert.equal(shownAverage(subjectRow(a, "Химия")), "3.0");
});

test("GRADES: зачёт — итоговая оценка: контрольные точки предмета с зачётом в среднее не входят", () => {
  const a = showGrades("sibsutis", [grade("Базы данных", "Контрольная точка", "1"), grade("Базы данных", "Зачёт", "зачёт"),
    grade("Физика", "Контрольная точка", "1")]);
  // Базы данных: есть итог (зачёт = 2) → точка не учитывается; Физика: итога нет → берётся точка 1.
  assert.equal(a.elements.get("study-average").textContent, "1.50");
  assert.equal(shownAverage(subjectRow(a, "Базы данных")), "2.0");
  assert.equal(shownAverage(subjectRow(a, "Физика")), "1.0");
});
