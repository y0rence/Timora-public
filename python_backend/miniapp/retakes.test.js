const { readFileSync } = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const assert = require("node:assert/strict");
const { test } = require("node:test");

function setup(api) {
  const element = () => ({
    children: [],
    appendChild(node) { this.children.push(node); },
    replaceChildren() { this.children = []; },
    setAttribute() {},
    addEventListener(event, listener) { this[event] = listener; },
  });
  const root = element();
  const state = { institution: "sibsutis", group: "А" };
  const toasts = [];
  const scope = {
    document: { getElementById: () => root, createElement: element },
    window: {}, state, haptic() {}, toast: value => toasts.push(value), api,
  };
  vm.runInNewContext(readFileSync(path.join(__dirname, "retakes.js"), "utf8"), scope);
  const nodes = (node = root) => [node, ...node.children.flatMap(child => nodes(child))];
  return {
    load: scope.window.TimoraRetakes.load, state, toasts,
    bell: () => nodes().find(node => node.className?.startsWith("retake-bell")),
    texts: () => nodes().map(node => node.textContent).filter(Boolean),
  };
}

const retakes = group => ({ retakes: [{ key: "item", discipline: "Пересдача " + group }] });

test("ошибка подписки предыдущей группы не меняет колокольчик новой группы", async () => {
  let reject;
  const screen = setup((route, { group }) => {
    if (route === "retakes") return retakes(group);
    if (route === "retakes/subscriptions") return { keys: group === "Б" ? ["item"] : [] };
    return new Promise((resolve, fail) => { reject = fail; });
  });
  await screen.load();
  const changing = screen.bell().click();
  assert.equal(screen.bell().disabled, true);
  screen.state.group = "Б";
  await screen.load();
  reject(new Error("Сбой"));
  await changing;
  assert.equal(screen.bell().className, "retake-bell on");
  assert.deepEqual(screen.toasts, []);
});

test("после ошибки видна предыдущая копия расписания", async () => {
  let fail = false;
  const screen = setup((route, { group }) => {
    if (route !== "retakes") return { keys: [] };
    if (fail) throw new Error("Сбой");
    return retakes(group);
  });
  await screen.load();
  fail = true;
  await screen.load(true);
  assert.ok(screen.texts().includes("Пересдача А"));
  assert.ok(screen.texts().some(text => text.includes("Показана предыдущая копия")));
});
