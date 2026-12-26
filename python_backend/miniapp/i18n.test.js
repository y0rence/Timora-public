// Языки мини-аппа (i18n.js): имена буквами языка совпадают с ботом (translit.py), словари и шаблоны работают.
// node --test python_backend/miniapp/i18n.test.js
const test = require("node:test");
const assert = require("node:assert");
const fs = require("fs");
const path = require("path");
const vm = require("vm");
const { execFileSync } = require("child_process");

const SOURCE = fs.readFileSync(path.join(__dirname, "i18n.js"), "utf8");
const BACKEND = path.join(__dirname, "..");

const NAMES = ["Иванов И. И.", "доц. Петров Сергей Николаевич", "ст. преп. Смирнова Елена Викторовна",
  "Наталья Щукина", "проф., д.т.н. Ильин А.В.", "Бондаренко Юлия Андреевна", "Павлов Олег Игоревич, Тимофеев В.В.",
  "Ерёменко Игорь Олегович", "ЖУКОВ", "Объедков Щ.Ю.", "Әлібек Нұрлан", "Зав. каф. Чернышёв А.А., к.ф.-м.н.",
  "Мария Ивановна", "Э.Р. Хабибуллин", "Кулагина-Петрова Ж.Ж.", "Максимов Борисович", "Романова Антоновна", "Вакансия"];

function load(lang) {
  const store = {};
  const window = { TIMORA_LANG: lang };
  const context = {
    window, Intl, Date, setTimeout() {}, location: { search: "" }, document: {},
    localStorage: { getItem: key => store[key] ?? null, setItem(key, value) { store[key] = String(value); } },
  };
  window.window = window;
  vm.createContext(context);
  vm.runInContext(SOURCE, context);
  return window.I18N;
}

function python(code) {
  return JSON.parse(execFileSync("python3", ["-c", code], { cwd: BACKEND, encoding: "utf8" }));
}

test("names are written the same way as the bot writes them (translit.py)", () => {
  const expected = python(`import json, translit
names = ${JSON.stringify(NAMES)}
print(json.dumps({lang: {"tables": translit.tables(lang), "cases": {n: translit.person(n, lang) for n in names}}
                  for lang in translit.LANGS}, ensure_ascii=False))`);
  for (const [lang, data] of Object.entries(expected)) {
    const I18N = load(lang);
    I18N.names(lang, data.tables);
    for (const [name, want] of Object.entries(data.cases)) assert.strictEqual(I18N.person(name), want, `${lang}: ${name}`);
  }
});

test("dictionary keys, name and room placeholders, plural forms", () => {
  const I18N = load("en");
  const tables = python(`import json, translit; print(json.dumps(translit.tables("en"), ensure_ascii=False))`);
  I18N.add("en", { "Доброе утро, {}": "Good morning, {1|p}", "студент": "student", "{} · ауд. {}": "{1} · room {2|r}",
    "минута": "minute", "минут": "minutes", "Лекция": "Lecture", "re:^(\\d+) из (\\d+)$": "{1} of {2}" });
  I18N.names("en", tables);
  assert.strictEqual(I18N.t("Доброе утро, Иван"), "Good morning, Ivan");
  assert.strictEqual(I18N.t("Доброе утро, студент"), "Good morning, student");     // слово, а не имя
  assert.strictEqual(I18N.t("12:20 · ауд. а.422 (К.5)"), "12:20 · room a.422 (K.5)");
  assert.strictEqual(I18N.t("3 из 25"), "3 of 25");
  assert.strictEqual(I18N.t("Не переведено"), "Не переведено");
  assert.strictEqual(I18N.plural(1, "минута", "минуты", "минут"), "minute");
  assert.strictEqual(I18N.plural(5, "минута", "минуты", "минут"), "minutes");
  assert.strictEqual(I18N.locale, "en-GB");
});

test("Russian stays untouched", () => {
  const I18N = load("ru");
  assert.strictEqual(I18N.t("Доброе утро, Иван"), "Доброе утро, Иван");
  assert.strictEqual(I18N.person("Иванов И. И."), "Иванов И. И.");
  assert.strictEqual(I18N.plural(3, "минута", "минуты", "минут"), "минуты");
});
