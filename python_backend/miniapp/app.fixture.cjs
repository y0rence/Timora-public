const { readFileSync } = require("node:fs");
const vm = require("node:vm");

const source = readFileSync(`${__dirname}/app.js`, "utf8").replace(/boot\(\);\s*$/, "");
const markup = readFileSync(`${__dirname}/index.html`, "utf8");

function app(fetchImpl = async () => new Response("{}"), options = {}) {
  const elements = new Map();
  const storage = new Map(Object.entries(options.storage || {}));
  const writes = [];
  const frames = [];
  function element(id = "") {
    const classes = new Set();
    const el = {
      id, value: "", textContent: "", disabled: false, dataset: {}, style: {}, children: [], handlers: {},
      classList: { add: x => classes.add(x), remove: x => classes.delete(x), contains: x => classes.has(x),
        toggle(x, on) { if (on ?? !classes.has(x)) classes.add(x); else classes.delete(x); } },
      attributes: {}, setAttribute(k, v) { this.attributes[k] = v; },
      removeAttribute(k) { delete this.attributes[k]; }, hasAttribute(k) { return k in this.attributes; },
      getAttribute(k) { return this.attributes[k] || null; },
      addEventListener(name, handler) { this.handlers[name] = handler; },
      dispatchEvent(event) { return this.handlers[event.type]?.(event); },
      querySelectorAll() { return []; }, querySelector() { return null; }, focus() {}, appendChild() {}, remove() {},
      set innerHTML(html) {
        for (const child of this.children) elements.delete(child);
        this.children = [...html.matchAll(/id="([^"]+)"/g)].map(m => m[1]);
        for (const child of this.children) elements.set(child, element(child));
        this.html = html;
      },
      get innerHTML() { return this.html || ""; },
    };
    return el;
  }
  for (const [, id] of markup.matchAll(/id="([^"]+)"/g)) elements.set(id, element(id));
  elements.get("screen-home").classList.add("active");
  const document = {
    getElementById: id => elements.get(id) || null,
    querySelectorAll: selector => selector === ".screen" ? [...elements.values()].filter(e => e.id.startsWith("screen-")) : [],
    querySelector: () => null,
    createElement: element, body: element(), documentElement: element(), scripts: [],
    addEventListener() {}, hidden: false,
  };
  const context = vm.createContext({
    document, location: { search: options.search || "", hash: "", hostname: "timora.example", protocol: "https:" },
    // Статистика экранов — фоновый запрос; тестам, которые считают запросы, он не нужен.
    fetch: (url, ...rest) => String(url).endsWith("/api/mini/screen") ? Promise.resolve(new Response('{"ok":true}')) : fetchImpl(url, ...rest), Response, AbortController, URLSearchParams, Event, console, navigator: {},
    Intl: options.Intl || Intl,
    Date: options.now === undefined ? Date : class extends Date {
      constructor(...args) { super(...(args.length ? args : [options.now])); }
      static now() { return options.now; }
    },
    setTimeout: () => 1, clearTimeout() {}, setInterval: () => 1, clearInterval() {}, addEventListener() {},
    requestAnimationFrame: fn => frames.push(fn), scrollTo() {},
    localStorage: { getItem: k => storage.get(k) ?? null, removeItem: k => storage.delete(k),
      setItem: (k, v) => { storage.set(k, v); writes.push(k); } },
    vkBridge: options.vkBridge,
    Telegram: { WebApp: { initData: "test-signed-data" } },
  });
  context.window = context;
  vm.runInContext(options.source || source, context);
  vm.runInContext("state.weekStart = mondayOf(state.selectedDate); initMapPreview = () => {};", context);
  return { context, elements, storage, writes, frames, run: code => vm.runInContext(code, context) };
}

const json = data => new Response(JSON.stringify(data), { status: 200 });


module.exports = { app, json };
