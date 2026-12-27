"use strict";
const root = document.getElementById("app"),
  send = (cmd, args = {}) =>
    window.ipc.postMessage(JSON.stringify({ cmd, ...args }));
const modes = ["Задержка", "Быстрый", "Полный", "Расширенный"],
  profiles = ["Баланс", "Игры", "Загрузка", "Звонки"];
const providers = [
    "BlancVPN",
    "Amnezia",
    "AmneziaWG",
    "WARP",
    "Happ",
    "INCY",
    "Без VPN",
    "Другой",
  ],
  isVPN = (x) => providers.slice(0, 6).includes(x);
const logos = {
  BlancVPN: "blanc",
  Amnezia: "amnezia",
  WARP: "warp",
  Happ: "happ",
};
logos.AmneziaWG = logos.Amnezia;
const services = {
  "www.youtube.com": "YouTube",
  "chatgpt.com": "ChatGPT",
  "telegram.org": "Telegram",
  "discord.com": "Discord",
  "open.spotify.com": "Spotify",
  "github.com": "GitHub",
};
const defaults = {
  auto: false,
  home: false,
  periodic: true,
  interval: 60,
  cap: 240,
  periodicMode: modes[1],
  changeMode: modes[2],
  delay: 3,
  skip: false,
  energy: true,
  limited: true,
  updates: true,
  notify: false,
  alerts: false,
  fallback: true,
  network: "",
  custom: [],
  tray: "Только щит",
  mode: modes[2],
  duration: 5,
  profile: profiles[0],
};
let cfg = { ...defaults },
  historyRows = [],
  issues = [],
  route = null,
  last = null,
  busy = "",
  stage = "",
  progress = 0,
  active = {},
  label = "",
  override = "Авто",
  edit = false,
  showIP = false;
let page = 0,
  kind = "panel",
  version = "",
  login = false,
  diagnostics = false,
  notice = "",
  updating = "",
  filter = "Все сети",
  rankMode = "Полный",
  confirmClear = false;
let traces = {},
  sites = {},
  samples = [],
  minuteEnd = 0,
  day = "",
  reserved = 0,
  rx = 0,
  tx = 0,
  next = 0,
  online = true,
  battery = false,
  metered = false,
  refreshAt = 0,
  updateAt = 0,
  when = 0,
  hideAt = 0,
  paused = false,
  waitStable = false;
const now = () => Date.now(),
  e = (x) =>
    String(x ?? "").replace(
      /[&<>"']/g,
      (k) =>
        ({
          "&": "&amp;",
          "<": "&lt;",
          ">": "&gt;",
          '"': "&quot;",
          "'": "&#39;",
        })[k],
    );
const time = (t) =>
    new Date(t).toLocaleTimeString("ru", {
      hour: "2-digit",
      minute: "2-digit",
    }),
  num = (x) =>
    x == null
      ? "—"
      : Number(x)
          .toFixed(x < 0.01 ? 3 : 2)
          .replace(".", ","),
  ms = (x) => (x == null ? "—" : Math.round(x));
const place = (iso) => {
  try {
    return new Intl.DisplayNames("ru", { type: "region" }).of(iso) || "Сеть";
  } catch {
    return "Сеть";
  }
};
const tagged = (r) =>
  r?.zapret
    ? r.client === "Без VPN"
      ? "Zapret"
      : r.client + " + Zapret"
    : r?.client;
const who = () =>
  override === "Авто" ? route?.client || "Не определён" : override;
function brand(x) {
  return (
    "--brand:linear-gradient(110deg," +
    ({
      Happ: "#bd9cff,#835fff",
      INCY: "#62e7ff,#347ded,#715eff",
      BlancVPN: "#64d5ff,#3677f0,#4658eb",
      WARP: "#ffca46,#fb7332,#ea5579",
      "Без VPN": "#45dcbc,#339ab9",
      Amnezia: "#78d9c8,#9386cf,#ff922e",
      AmneziaWG: "#78d9c8,#9386cf,#ff922e",
    }[x] || "#9399a2,#777e8a") +
    ")"
  );
}
const badge = (x) =>
  `<span class="logo" style="${brand(x)};background-image:${logos[x] ? "var(--" + logos[x] + ")" : "var(--brand)"}">${logos[x] ? "" : x === "INCY" ? "I" : x === "Без VPN" ? "⌂" : "◎"}</span>`;
const icons = {
  close: '<path d="m5 5 10 10M15 5 5 15"/>',
  compact:
    '<rect x="2.5" y="3.5" width="15" height="13" rx="2.2"/><rect x="9" y="9" width="6" height="4.5" rx=".8"/>',
  expand:
    '<path d="M10.5 3.5h6v6m0-6-8 8M8.5 5H5a1.5 1.5 0 0 0-1.5 1.5V15A1.5 1.5 0 0 0 5 16.5h8.5A1.5 1.5 0 0 0 15 15v-3.5"/>',
  export:
    '<path d="M10 13V3m-3.5 3.5L10 3l3.5 3.5M4 11v4.5A1.5 1.5 0 0 0 5.5 17h9a1.5 1.5 0 0 0 1.5-1.5V11"/>',
  check: '<path d="m4 10 4 4 8-9"/>',
  info: '<circle cx="10" cy="10" r="7.4"/><path d="M10 9v5m0-8v.1"/>',
  bolt: '<path d="m11.8 2-8 9h5.5l-1 7 8-10h-5.5Z"/>',
  bars: '<path d="M3 15v-3m4 3V9m4 6V6m4 9V3" stroke-width="2.2"/>',
  chevron: '<path d="m6 8 4 4 4-4"/>',
  eye: '<path d="M2 10s3-4.5 8-4.5 8 4.5 8 4.5-3 4.5-8 4.5S2 10 2 10Z"/><circle cx="10" cy="10" r="2"/>',
  eyeOff:
    '<path d="M3 3l14 14M8 5.7a9 9 0 0 1 2-.2c5 0 8 4.5 8 4.5a12 12 0 0 1-2.4 2.5m-2.4 1.5c-1 .4-2 .5-3.2.5-5 0-8-4.5-8-4.5s1-1.5 2.8-2.7"/>',
  refresh: '<path d="M16 4v4h-4m3.7 0a6 6 0 1 0 .1 4"/>',
  test: '<path d="M3.8 15.5a7 7 0 1 1 12.4 0ZM10 11.5l3-3"/>',
  history: '<path d="M3 4v4h4m-3.7-.5a7 7 0 1 1 .1 5M10 6.5v4l3 2"/>',
  monitor: '<path d="M2 10h3l2-5 3 10 3-7 2 2h3"/>',
  settings:
    '<path d="M3 5h14M3 10h14M3 15h14"/><circle cx="7" cy="5" r="1.7"/><circle cx="13" cy="10" r="1.7"/><circle cx="8.5" cy="15" r="1.7"/>',
  down: '<circle cx="10" cy="10" r="7"/><path d="M10 6.5v7m-3-3 3 3 3-3"/>',
  up: '<circle cx="10" cy="10" r="7"/><path d="M10 13.5v-7m-3 3 3-3 3 3"/>',
  clock: '<circle cx="10" cy="11" r="6.5"/><path d="M10 7.5v4l3 1.5M8 2h4"/>',
  play: '<path d="m7 4 9 6-9 6Z" fill="currentColor" stroke="none"/>',
  stop: '<rect x="6" y="6" width="8" height="8" rx="1" fill="currentColor" stroke="none"/>',
  warn: '<path d="m9 3.5-7 12a1 1 0 0 0 .9 1.5h14.2a1 1 0 0 0 .9-1.5l-7-12a1.15 1.15 0 0 0-2 0ZM10 8v3m0 3h.01"/>',
};
const icon = (name) =>
  `<svg class="ui-icon" aria-hidden="true" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round">${icons[name]}</svg>`;
const iconButton = (id, name, label, off = false) =>
  `<button type="button" class="icon icon-control" data-act="${id}" title="${label}" aria-label="${label}" ${off ? "disabled" : ""}>${icon(name)}</button>`;
const btn = (id, text, cls = "", off = false) =>
  `<button data-act="${e(id)}" class="${cls}" ${off ? "disabled" : ""}>${text}</button>`;
function pick(id, list, selected = cfg[id], off = false) {
  return `<select data-id="${id}" aria-label="${id}" ${off ? "disabled" : ""}>${list.map((x) => `<option ${x === selected ? "selected" : ""}>${e(x)}</option>`).join("")}</select>`;
}
const toggle = (id, title, disabled = false) =>
  `<label>${title}<input type="checkbox" data-id="${id}" ${(id === "login" ? login : cfg[id]) ? "checked" : ""} ${disabled ? "disabled" : ""}></label>`;
const section = (title, text) =>
  `<section class="box stack"><h3>${title}</h3>${text}</section>`;
const row = (a, b) => `<div class="between"><span>${a}</span>${b}</div>`;
function score(r) {
  const w =
    [
      [35, 15, 25, 15, 10],
      [5, 5, 48, 37, 5],
      [90, 0, 3, 2, 5],
      [10, 30, 20, 25, 15],
    ][profiles.indexOf(cfg.profile)] || [];
  const values = [
    r.down == null ? null : r.down / 12,
    r.up == null ? null : r.up / 3,
    (260 - r.ping) / 210,
    (70 - r.jitter) / 65,
    r.consistency,
  ];
  let a = 0,
    b = 0;
  values.forEach((x, i) => {
    if (x != null) {
      a += Math.min(1, Math.max(0, x)) * w[i];
      b += w[i];
    }
  });
  return Math.round((100 * a) / Math.max(1, b));
}
const eligible = (r) =>
  r?.verified && r.complete && r.client !== "Не определён";
function quality(r) {
  if (!eligible(r)) return "";
  const n = score(r),
    base =
      r.client !== "Без VPN" &&
      r.down != null &&
      historyRows.find(
        (b) =>
          eligible(b) &&
          b.client === "Без VPN" &&
          b.mode === r.mode &&
          b.down > 0 &&
          !!b.zapret === !!r.zapret &&
          b.source === r.source &&
          b.network === r.network &&
          Math.abs(r.date - b.date) < 86400000,
      );
  return `<div class="row" title="Оценка учитывает скорость, задержку, джиттер и стабильность блоков"><div class="ring" style="--n:${n};--t:var(--${n >= 75 ? "mint" : "gold"})"><b>${n}</b></div><div class="grow"><b>${n >= 90 ? "Отличное" : n >= 75 ? "Хорошее" : n >= 50 ? "Среднее" : "Слабое"} соединение</b><br><small>${cfg.profile} · ${r.mode}</small></div>${base ? `<div class="right"><b class="blue">${Math.round((r.down / base.down) * 100)}% от скорости без VPN</b><br><small>${num(base.down)} МБ/с · ${r.network ? "одна метка" : "сеть не сверена"}</small></div>` : ""}</div>`;
}
const reducedMotion = () =>
  window.matchMedia?.("(prefers-reduced-motion: reduce)").matches;
const runningCharts = new WeakMap();
const graphWidth = 153;
const points = 25;
function graphPoints(values) {
  if (!values?.length) return Array(points).fill(15);
  const max = Math.max(...values, 1);
  return Array.from({ length: points }, (_, i) => {
    const at = (i / (points - 1)) * (values.length - 1);
    const low = Math.floor(at);
    const sample =
      values[low] + (values[Math.ceil(at)] - values[low]) * (at - low);
    return 25 - (sample / max) * 21;
  });
}
function graphPath(values) {
  const step = (graphWidth - 6) / (points - 1);
  let path = `M3 ${values[0]}`;
  for (let i = 1; i < values.length; i++) {
    const x = 3 + i * step;
    const middle = x - step / 2;
    path += ` C${middle} ${values[i - 1]} ${middle} ${values[i]} ${x} ${values[i]}`;
  }
  return path;
}
function graph(values, color) {
  const ys = graphPoints(values),
    d = graphPath(ys);
  const palette = `var(--${color})`,
    empty = !values?.length;
  return `<svg class="spark" viewBox="0 0 153 30" preserveAspectRatio="none" aria-hidden="true" data-points="${ys.join(" ")}"><defs><linearGradient id="spark-${color}" x2="0" y2="1"><stop stop-color="${palette}" stop-opacity=".28"/><stop offset="1" stop-color="${palette}" stop-opacity="0"/></linearGradient></defs><path class="spark-fill" d="${d} V30 H3 Z" fill="url(#spark-${color})" opacity="${empty ? 0 : 1}"/><path class="spark-line" d="${d}" fill="none" stroke="${palette}" stroke-width="1.6" ${empty ? 'opacity=".34" stroke-dasharray="3 4"' : ""}/><circle cx="150" cy="${ys.at(-1)}" r="2.6" fill="${palette}" opacity="${empty ? 0 : 1}"/></svg>`;
}
function updateGraph(svg, values) {
  const target = graphPoints(values);
  const previous = svg.dataset.points.split(" ").map(Number);
  // A new sample continues from the currently drawn curve.
  window.cancelAnimationFrame?.(runningCharts.get(svg) || 0);
  const line = svg.querySelector(".spark-line"),
    fill = svg.querySelector(".spark-fill");
  const dot = svg.querySelector("circle");
  const visible = !!values?.length;
  if (visible) line.removeAttribute("stroke-dasharray");
  else line.setAttribute("stroke-dasharray", "3 4");
  line.setAttribute("opacity", visible ? 1 : 0.34);
  fill.setAttribute("opacity", visible ? 1 : 0);
  dot.setAttribute("opacity", visible ? 1 : 0);
  const draw = (ys) => {
    const path = graphPath(ys);
    line.setAttribute("d", path);
    fill.setAttribute("d", path + " V30 H3 Z");
    dot.setAttribute("cy", ys.at(-1));
    svg.dataset.points = ys.join(" ");
  };
  if (
    reducedMotion() ||
    !window.requestAnimationFrame ||
    previous.every((v, i) => v === target[i])
  ) {
    draw(target);
    return;
  }
  let started;
  const animate = (time) => {
    if (!svg.isConnected) return;
    started ??= time;
    const t = Math.min(1, (time - started) / 250);
    const progress = t * t * (3 - 2 * t);
    draw(previous.map((v, i) => v + (target[i] - v) * progress));
    if (t < 1) runningCharts.set(svg, requestAnimationFrame(animate));
  };
  runningCharts.set(svg, requestAnimationFrame(animate));
}

const digitSize = (v) =>
  v.length >= 7 ? "64%" : v.length === 6 ? "78%" : "100%";
const value = (v, u = "МБ/с") =>
  `<div class="value"><div class="digits"><span class="digit-current" style="font-size:${digitSize(v)}">${v}</span></div><span class="unit">${u}</span></div>`;
function updateDigits(cell, text) {
  const current = cell.querySelector(".digit-current");
  if (current.textContent === text) return;
  const previous = current.textContent;
  cell.querySelector(".digit-previous")?.remove();
  const roll =
    !reducedMotion() &&
    previous !== "—" &&
    text !== "—" &&
    typeof current.animate === "function";
  if (roll) {
    const outgoing = current.cloneNode(true);
    outgoing.className = "digit-previous";
    outgoing.setAttribute("aria-hidden", "true");
    cell.append(outgoing);
    const number = (v) => Number(v.replace(",", "."));
    const direction = number(text) >= number(previous) ? 1 : -1;
    outgoing.animate(
      [
        { opacity: 1 },
        { opacity: 0, transform: `translateY(${-direction * 68}%)` },
      ],
      { duration: 190, easing: "ease-out", fill: "forwards" },
    ).onfinish = () => outgoing.remove();
    current.getAnimations().forEach((anim) => anim.cancel());
    current.animate(
      [
        { opacity: 0.35, transform: `translateY(${direction * 68}%)` },
        { opacity: 1, transform: "translateY(0)" },
      ],
      { duration: 220, easing: "cubic-bezier(.18,.72,.26,1)" },
    );
  }
  current.textContent = text;
  current.style.fontSize = digitSize(text);
}
const liveMetric = (key) => {
  const rate = key === "down" || key === "up";
  const metric = last?.[key] ?? traces[key]?.at(-1);
  return rate ? num(metric) : String(ms(metric));
};
function hero() {
  const mode = busy === "test" ? active.mode : last?.mode || cfg.mode;
  const metric = (name, key, color, symbol) =>
    `<div class="metric" data-metric="${key}"><h3 class="${color}">${icon(symbol)}${name}</h3>${value(liveMetric(key), key === "down" || key === "up" ? "МБ/с" : "мс")}${graph(traces[key], color)}</div>`;
  const delay = metric("Задержка", "ping", "blue", "clock");
  const delayItem = (label, key, symbol) =>
    `<div><small>${icon(symbol)}${label}</small><b data-delay="${key}">${liveMetric(key)} мс</b></div>`;
  return `<div class="hero" style="${brand(who())}"><div class="metrics">${mode === modes[0] ? delay + metric("Джиттер", "jitter", "mint", "monitor") : metric("Загрузка", "down", "mint", "down") + (mode === modes[1] ? delay : metric("Отдача", "up", "blue", "up"))}</div>${mode === modes[0] ? "" : `<div class="delays">${mode === modes[1] ? "<div><small>Быстрый замер</small></div>" : delayItem("Задержка", "ping", "clock")}${delayItem("Джиттер", "jitter", "monitor")}</div>`}</div>`;
}
let pendingFrame = 0;
function queueLiveUpdate() {
  if (!window.requestAnimationFrame) return updateLiveTest();
  if (!pendingFrame) {
    pendingFrame = window.requestAnimationFrame(() => {
      pendingFrame = 0;
      if (!hidden && busy === "test" && (kind !== "panel" || page === 0))
        updateLiveTest();
    });
  }
  return true;
}
function updateLiveTest() {
  const hero = root.querySelector(".hero");
  if (hero) {
    for (const metric of hero.querySelectorAll("[data-metric]")) {
      const key = metric.dataset.metric;
      updateDigits(metric.querySelector(".digits"), liveMetric(key));
      const series = traces[key];
      const graph = metric.querySelector(".spark");
      const previous = runningFrames.get(graph);
      if (previous?.series !== series || previous?.count !== series?.length) {
        runningFrames.set(graph, { series, count: series?.length });
        updateGraph(graph, series);
      }
    }
    for (const delay of hero.querySelectorAll("[data-delay]"))
      {
        const text = liveMetric(delay.dataset.delay) + " мс";
        if (delay.textContent !== text) delay.textContent = text;
      }
    const bar = root.querySelector(".action [role=progressbar]");
    if (bar) {
      bar.style.setProperty("--progress", progress);
      bar.setAttribute("aria-valuenow", Math.round(progress * 100));
    }
    const name = root.querySelector(".action .stage");
    if (name && name.textContent !== stage) name.textContent = stage;
    return true;
  }
  if (kind === "speed") {
    const name = root.querySelector(".speed-stage");
    const rate = root.querySelector(".speed-rate");
    if (name && rate) {
      name.textContent = stage;
      rate.textContent = trayStatus();
      return true;
    }
  }
  return false;
}
const runningFrames = new WeakMap();
const modeIcons = ["clock", "bolt", "test", "bars"];
const modeDetails = [
  "5 проб без замера скорости",
  "Только загрузка · до 24 МБ",
  "Загрузка и отдача · до 80 МБ",
  "Длинный тест · до 240 МБ",
];
let modeMenu = null;
function requestMenuRefresh(restore) {
  // Let a pointer click on a different control finish before replacing the DOM.
  window.setTimeout(() => {
    if (modeMenu || busy || hidden || !root.querySelector(".mode-toggle")) return;
    render();
    if (restore) root.querySelector(".mode-toggle")?.focus({preventScroll:true});
  }, 180);
}
function closeModes(restore = false, refresh = true) {
  if (!modeMenu) return;
  const redraw = refresh && modeMenu.dataset.refresh;
  modeMenu.remove();
  modeMenu = null;
  if (redraw) requestMenuRefresh(restore);
  const trigger = root.querySelector(".mode-toggle");
  trigger?.setAttribute("aria-expanded", "false");
  if (restore) trigger?.focus({ preventScroll: true });
}
function positionModes() {
  const trigger = root.querySelector(".mode-toggle");
  if (!modeMenu || !trigger) return;
  const rect = trigger.getBoundingClientRect();
  const margin = 10, gap = 7;
  const below = window.innerHeight - rect.bottom - gap - margin;
  const above = rect.top - gap - margin;
  modeMenu.classList.remove("compact");
  if (Math.max(above, below) < modeMenu.scrollHeight + 2)
    modeMenu.classList.add("compact");
  const up = below < modeMenu.scrollHeight + 2 && above > below;
  const space = Math.max(0, up ? above : below);
  const overlay = space < modeMenu.scrollHeight + 2;
  const menu = modeMenu;
  menu.classList.toggle("upward", up);
  menu.style.maxHeight = (overlay ? window.innerHeight - 2 * margin : space) + "px";
  menu.style.left = Math.max(margin, Math.min(window.innerWidth - margin, rect.right) - menu.offsetWidth) + "px";
  menu.style.top = (overlay ? (window.innerHeight - menu.offsetHeight) / 2 :
    up ? rect.top - gap - menu.offsetHeight : rect.bottom + gap) + "px";
}
function toggleModes() {
  if (modeMenu) return closeModes(true);
  const trigger = root.querySelector(".mode-toggle");
  if (!trigger || busy || hidden) return;
  const menu = document.createElement("div");
  menu.className = "mode-list";
  menu.id = "measurement-modes";
  menu.setAttribute("role", "menu");
  menu.setAttribute("aria-label", "Режим замера");
  menu.innerHTML = modes.map((mode, i) =>
    `<button type="button" role="menuitemradio" aria-checked="${cfg.mode === mode}" tabindex="-1" data-mode="${i}"><span class="mode-symbol">${icon(modeIcons[i])}</span><span class="grow"><b>${mode}</b><small>${modeDetails[i]}</small></span>${cfg.mode === mode ? icon("check") : ""}</button>`
  ).join("");
  const options = [...menu.querySelectorAll("button")];
  menu.addEventListener("click", (ev) => {
    const item = ev.target.closest("[data-mode]");
    if (!item) return;
    const selected = modes[Number(item.dataset.mode)];
    closeModes(false, false);
    if (selected !== cfg.mode) {
      cfg.mode = selected;
      save();
      render();
    }
    root.querySelector(".mode-toggle")?.focus({preventScroll:true});
  });
  menu.addEventListener("keydown", (ev) => {
    const index = options.indexOf(document.activeElement);
    const jump = {
      ArrowUp: (index + modes.length - 1) % modes.length,
      ArrowDown: (index + 1) % modes.length,
      Home: 0, End: modes.length - 1,
    }[ev.key];
    if (jump !== undefined) {
      ev.preventDefault();
      options[jump].focus();
    } else if (ev.key === "Tab") {
      closeModes(true);
    }
  });
  trigger.setAttribute("aria-expanded","true");
  modeMenu = menu;
  document.body.append(menu);
  positionModes();
  const target = options.find(x => x.getAttribute("aria-checked") === "true") || options[0];
  target.focus({preventScroll:true});
  target.scrollIntoView?.({block:"nearest"});
}
document.addEventListener("pointerdown", (ev) => {
  if (modeMenu && !modeMenu.contains(ev.target) && !ev.target.closest(".mode-toggle"))
    closeModes();
}, true);
document.addEventListener("scroll", (ev) => {
  if (modeMenu && !modeMenu.contains(ev.target)) closeModes();
}, true);
window.addEventListener("resize", () => closeModes());
window.addEventListener("blur", () => closeModes());

function action() {
  if (busy) {
    return `<div class="row action running-action"><b class="stage">${e(stage)}</b><div class="track grow" role="progressbar" aria-label="Ход замера" aria-valuenow="${Math.round(progress * 100)}" style="--progress:${progress}"><span></span></div>${btn("stop", icon("stop") + "Стоп", "stop-button")}</div>`;
  }
  return `<div class="row action split-action">${btn("test", icon("play") + (cfg.mode === modes[0] ? "Измерить задержку" : "Измерить скорость"), "grow measure-button")}<button type="button" class="mode-toggle" aria-label="Режим замера, ${e(cfg.mode)}" aria-haspopup="menu" aria-expanded="false" data-act="modes"><span>${e(cfg.mode)}</span>${icon("chevron")}</button></div>`;
}
function measurementSources(r) {
  const phases = [
    ["Задержка", r.latencySource],
    ["Загрузка", r.downloadSource],
    ["Отдача", r.uploadSource],
  ].filter(([, name]) => name);
  if (phases.every(([, name]) => name === r.source)) return r.source;
  return phases.map(([phase, name]) => phase + " · " + name).join(", ");
}
function line(r, compact = false, explain = false) {
  const reason =
    r.note ||
    (!r.verified
      ? "Маршрут не подтверждён"
      : !r.complete
        ? "Замер неполный"
        : "");
  const details = [
    r.mode,
    measurementSources(r),
    r.trigger,
    r.rotated ? "Смена IP" : "",
    reason,
    new Date(r.date).toLocaleString("ru"),
  ]
    .filter(Boolean)
    .join(" · ");
  const speeds =
    r.down == null && r.up == null
      ? ""
      : `<span class="mint">↓</span> ${num(r.down)}  <span class="blue">↑</span> ${num(r.up)} <small>МБ/с</small>`;
  return `<div class="history" style="${brand(r.client)}" title="${e(details)}">${badge(r.client)}<div class="grow clip"><b>${eligible(r) ? "" : "⚠ "}${r.trigger === "Расписание" ? "◷ " : ""}${e(r.label || place(r.country))}</b>${compact ? "" : `<br><small>${e([tagged(r), r.node, time(r.date)].filter(Boolean).join(" · "))}</small>`}${explain && reason ? `<small class="history-reason">${e(reason)}</small>` : ""}</div><div class="right"><strong>${speeds}</strong>${compact && r.down != null ? "" : `<div class="sub">${ms(r.ping)} мс  ·  джиттер ${ms(r.jitter)} мс</div>`}</div></div>`;
}
const recent = () =>
  `<div class="list">${
    historyRows
      .slice(0, 3)
      .map((r) => line(r, kind === "widget"))
      .join("") || "<small>Здесь появятся результаты замеров.</small>"
  }</div>`;
function measurementNotice() {
  if (notice && last?.preview)
    return '<small class="notice estimate" role="status">' + icon("info") + '<span>' + e(notice) + "</span></small>";
  return notice
    ? '<small class="warn notice">' + icon("warn") + e(notice) + "</small>"
    : "";
}
function home() {
  const top = `<div class="row connection">${badge(who())}${btn("edit", `<div style="text-align:left"><h2>${e(who())}${icon("chevron")}</h2><small>${route ? e([place(route.country), route.node, label].filter(Boolean).join(" · ")) : "Определение сети…"}</small></div>`, "plain grow clip", !!busy)}${btn("ip", icon(showIP ? "eyeOff" : "eye") + (showIP ? "Скрыть IP" : "Показать IP"), "pill", !route?.ip)}${iconButton("refresh", "refresh", "Обновить подключение", !!busy)}</div>`;
  return (
    top +
    (route?.zapret
      ? '<small class="mint" title="Обнаружен winws или winws2. Тест измеряет общий канал до сервера замера.">● Zapret работает · скорость текущего подключения</small>'
      : "") +
    (showIP ? `<div class="ip">${e(route?.ip)}</div>` : "") +
    (edit
      ? `<div class="row">${pick("override", ["Авто", ...providers], override)}<input class="grow" id="label" maxlength="55" placeholder="Сервер" value="${e(label)}">${btn("edit", "Готово", "link")}</div>`
      : "") +
    hero() +
    (!busy ? quality(last) : "") +
    action() +
    (cfg.mode === modes[3] && !busy
      ? "<small>Загрузка 18 с · отдача 12 с · до 240 МБ</small>"
      : "") +
    measurementNotice() +
    toggle(
      "auto",
      `<b>При смене ${cfg.auto && !cfg.home ? "VPN" : "сети"}</b><small>${cfg.changeMode} · до ${[0, 24, 80, 240][modes.indexOf(cfg.changeMode)]} МБ</small>`,
    ) +
    '<div class="sep"></div>' +
    row("<h2>Последние замеры</h2>", btn("page1", "История  ›", "link")) +
    recent()
  );
}
function historyPage() {
  let seen = new Set(),
    rank = historyRows
      .filter((r) => {
        const k = JSON.stringify([r.country, r.label, r.client, !!r.zapret]);
        if (
          !eligible(r) ||
          r.client === "Без VPN" ||
          r.mode !== rankMode ||
          now() - r.date > 86400000 ||
          seen.has(k)
        )
          return false;
        seen.add(k);
        return true;
      })
      .sort((a, b) =>
        cfg.profile === "Загрузка" && a.down != null
          ? b.down - a.down
          : score(b) - score(a) || a.ping - b.ping,
      );
  let rows = historyRows.filter(
    (r) =>
      filter === "Все сети" ||
      (filter === "Zapret"
        ? r.zapret
        : filter === "Без VPN"
          ? r.client === "Без VPN" && !r.zapret
          : isVPN(r.client)),
  );
  return (
    section(
      "🏆  Рейтинг VPN",
      row(pick("rankMode", modes, rankMode), pick("profile", profiles)) +
        rank
          .map(
            (r, i) =>
              `<div class="row"><b>${i + 1}</b>${badge(r.client)}<div class="grow clip">${e(tagged(r))} · ${e(r.label || place(r.country))}<br><small>${time(r.date)} · ${ms(r.ping)} мс · джиттер ${ms(r.jitter)} мс</small></div>${num(r.down)} МБ/с<b class="mint">${score(r)}</b></div>`,
          )
          .join("") +
        "<small>Последний проверенный замер каждой локации за сутки</small>",
    ) +
    row(
      "<h2>Все замеры · " + rows.length + "</h2>",
      `<div class="row">${btn("csv", icon("export") + "CSV", "link export-csv")}${pick("filter", ["Все сети", "Только VPN", "Без VPN", "Zapret"], filter)}${btn("clear", "⌫", "icon", !!busy)}</div>`,
    ) +
    (confirmClear
      ? row(
          "Очистить всю историю?",
          btn("delete", "Удалить") + btn("clear", "Отмена"),
        )
      : "") +
    `<div class="list">${rows.map((r) => line(r, false, true)).join("")}</div>`
  );
}
function monitor() {
  let valid = samples.filter((x) => x != null),
    fail = samples.length - valid.length,
    chains = samples.filter(
      (x, i) => x == null && (!i || samples[i - 1] != null),
    ).length;
  let table = {
    ...services,
    ...Object.fromEntries(cfg.custom.map((x) => [x, x])),
  };
  return (
    section(
      "Скорость VPN",
      toggle("periodic", "Проверять по расписанию") +
        (cfg.periodic
          ? row(
              `<span class="blue">${!online ? "Нет сети" : metered && cfg.limited ? "Лимитная сеть" : reserved + (cfg.periodicMode === "Полный" ? 80 : 24) > cfg.cap ? "Лимит до завтра" : "Следующая проверка в " + time(next)}</span>`,
              btn("page3", "Настроить", "link"),
            ) +
            `<small>Бюджет · осталось ${Math.max(0, cfg.cap - reserved)} из ${cfg.cap} МБ</small>`
          : ""),
    ) +
    section(
      "Стабильность",
      row(
        pick("duration", [1, 5, 15]),
        btn(
          busy === "stability" ? "stop" : "stability",
          busy === "stability" ? "Стоп" : "Начать",
          "",
          !!busy && busy !== "stability",
        ),
      ) +
        (samples.length
          ? graph(
              samples.map((x) => x || 0),
              "mint",
            ) +
            `<small>Мин. / среднее / максимум · ${valid.length ? [Math.min(...valid), valid.reduce((a, b) => a + b, 0) / valid.length, Math.max(...valid)].map(ms).join(" / ") : "—"} мс<br>Сбой · ${fail} из ${samples.length} · серий сбоев ${chains}</small>`
          : "") +
        "<small>Длительность в минутах · HTTPS каждые 5 секунд</small>",
    ) +
    section(
      "Доступность сервисов",
      btn(
        busy === "sites" ? "stop" : "sites",
        busy === "sites" ? "Стоп" : "Проверить",
        "",
        !!busy && busy !== "sites",
      ) +
        `<div class="grid">${Object.entries(table)
          .map(
            ([k, v]) =>
              `<div class="site row"><span class="${!sites[k] ? "sub" : sites[k].ok ? "mint" : "warn"}">●</span><b class="grow clip">${e(v)}</b>${e(sites[k]?.text || "—")}${services[k] ? "" : btn("remove" + cfg.custom.indexOf(k), "×", "plain")}</div>`,
          )
          .join(
            "",
          )}</div><div class="row"><input id="host" class="grow" placeholder="Свой домен, например example.com">${btn("add", "Добавить")}</div><small>HTTPS HEAD · ответ сайта без входа в аккаунт</small>`,
    )
  );
}
function settings() {
  return (
    section(
      "Расписание VPN",
      toggle("periodic", "Проверять скорость VPN") +
        row("Интервал, мин", pick("interval", [15, 30, 60, 120])) +
        row("Режим", pick("periodicMode", modes.slice(1, 3))) +
        row("Бюджет за сутки, МБ", pick("cap", [240, 480, 960, 1920])) +
        "<small>Каждый запуск резервирует до 24 или 80 МБ. Лимит действует только для расписания.</small>",
    ) +
    section(
      "Автозамер",
      toggle("auto", "При смене сети") +
        toggle("home", "Измерять без VPN", !cfg.auto) +
        row("Режим", pick("changeMode", modes)) +
        row("Пауза после смены сети, с", pick("delay", [3, 5, 10])) +
        toggle("skip", "Пропускать повтор за 5 минут") +
        toggle("limited", "Пауза в лимитных сетях"),
    ) +
    section(
      "Приложение",
      toggle("login", "Запускать при входе в систему") +
        row(
          "Подсказка в трее",
          pick("tray", [
            "Только щит",
            "Загрузка",
            "Задержка",
            "Страна",
            "Оценка",
            "Страна и задержка",
          ]),
        ) +
        btn("widget", "Открыть компактный виджет") +
        "<small>Правый клик — замер. Alt + клик — история. Shift + клик — расширенный тест.</small>",
    ) +
    section(
      "Обновления · " + version,
      toggle("updates", "Обновлять автоматически") +
        btn(
          "check",
          "Проверить и установить обновление",
          "",
          updating === "Проверяю…",
        ) +
        `<small>${e(updating || "Проверка при запуске и раз в сутки")}</small>`,
    ) +
    section(
      "Уведомления",
      toggle("notify", "Результаты автозамеров") +
        toggle("alerts", "Обрывы и падение скорости"),
    ) +
    section(
      "Ресурсы и диагностика",
      toggle("fallback", "Резервные серверы LibreSpeed") +
        toggle("energy", "Энергосбережение от аккумулятора") +
        `<small>Сегодня ↓ ${num(rx / 1e6)}  ↑ ${num(tx / 1e6)} МБ · получено и запланировано к отправке без заголовков</small><details><summary>Журнал без IP · ${issues.length}</summary>${issues.map((v) => "<p>" + e(v) + "</p>").join("")}${btn("logClear", "Очистить журнал", "link")}</details>`,
    ) +
    section(
      "Сравнение без VPN",
      `<input id="network" value="${e(cfg.network)}" maxlength="60" placeholder="Метка домашней сети"><small>Одинаковая метка для прямого подключения и VPN</small>`,
    ) +
    (diagnostics
      ? section(
          "Диагностика Windows",
          "<small>Журнал хранится на этом ПК. В него входят события окна и замеров, размер окна и причины ошибок.</small>" +
            btn(
              "diagnostics",
              icon("export") + "Сохранить диагностический журнал",
              "export-log",
            ),
        )
      : "") +
    btn("exit", "Завершить VPN Meter", "quit")
  );
}

function trayStatus() {
  const r = last || {},
    down = r.down ?? traces.down?.at(-1),
    up = r.up ?? traces.up?.at(-1);
  if (busy === "test" && stage === "Отдача" && up != null)
    return "↑ " + num(up) + " МБ/с";
  if (down != null) return (busy ? "↓ " : "") + num(down) + " МБ/с";
  return stage || notice || (r.ping != null ? ms(r.ping) + " мс" : "VPN Meter");
}
let previousTip = "";
function tip() {
  const t = last?.ping != null ? ms(last.ping) + " мс" : "",
    p = route ? place(route.country) : "";
  const labels = {
    Страна: p,
    Задержка: t,
    Загрузка: last?.down != null ? trayStatus() : "",
    "Страна и задержка": p + " " + t,
    Оценка: eligible(last) ? score(last) + "/100" : "",
  };
  const text = "VPN Meter · " +
    (busy || kind === "speed"
      ? trayStatus()
      : labels[cfg.tray] || "Правый клик запускает замер");
  if (text === previousTip) return;
  previousTip = text;
  send("tip", { value: text });
}
// The borderless WebView can receive pointer events at an edge before Win32.
const resizeHandles = ["n", "s", "e", "w", "nw", "ne", "sw", "se"]
  .map(
    (side) =>
      `<div class="resize-zone resize-${side}" data-resize="${side}" aria-hidden="true"></div>`,
  )
  .join("");
let lastView = "";
let hidden = false;
function render() {
  closeModes(false, false);
  if (hidden) return;
  const scroll = root.querySelector("main")?.scrollTop || 0;
  root.className = kind;
  if (kind === "speed") {
    const caption = busy ? stage : last?.preview ? "Сменился IP · оценка" : last?.down != null ? "Загрузка · " + who()
      : last?.ping != null ? "Задержка · " + who() : "Замер · " + who();
    const status = !busy && last?.down == null
      ? last?.ping != null ? ms(last.ping) + " мс" : notice ? "Сбой замера" : "Остановлено"
      : trayStatus();
    root.innerHTML = `<div class="between">${badge(who())}<div class="grow"><small class="speed-stage">${e(caption)}</small><h1 class="clip speed-rate ${busy ? "running" : ""}" title="${e(notice || status)}">${e(status)}</h1></div>${iconButton("panel", "expand", "Открыть полную панель")}${iconButton(busy ? "stop" : "hide", busy ? "stop" : "close", busy ? "Остановить замер" : "Закрыть окно")}</div>`;
    return;
  }
  const widget = kind === "widget";
  const title = version.includes("-test.")
    ? "VPN Meter · Тест"
    : version.includes("-rc.")
      ? "VPN Meter · RC"
      : "VPN Meter";
  const connection = tagged({ client: who(), zapret: route?.zapret });
  const status = last?.date && !busy ? time(last.date) : "";
  const heading = widget
    ? `${badge(who())}<div class="widget-heading grow"><h1 class="clip" title="${e(connection)}">${e(connection)}</h1><small class="clip" title="${e(place(route?.country))}">${e(place(route?.country))}</small></div>`
    : `<h1 class="grow clip">${title}</h1>`;
  const stamp = widget ? status : status ? e(last.mode) + " · " + status : "";
  const header = `<header>${heading}${stamp ? `<small>${stamp}</small>` : ""}${iconButton(widget ? "panel" : "widget", widget ? "expand" : "compact", widget ? "Открыть полную панель" : "Открыть мини-окно")}${iconButton("hide", "close", "Скрыть панель")}</header>`;
  root.innerHTML =
    header +
    (widget
      ? ""
      : `<nav>${[
          ["test", "Замер"],
          ["history", "История"],
          ["monitor", "Монитор"],
          ["settings", "Настройки"],
        ]
          .map(([name, title], i) =>
            btn("page" + i, icon(name) + title, i === page ? "on" : ""),
          )
          .join("")}</nav>`) +
    `<main><div class="stack">${widget ? hero() + action() + measurementNotice() + toggle("auto", "Автозамер") + recent() : [home, historyPage, monitor, settings][page]()}</div></main>` +
    resizeHandles;
  const main = root.querySelector("main"),
    view = kind + page;
  if (lastView !== view) main.classList.add("enter");
  else main.scrollTop = scroll;
  if (!widget && lastView.startsWith("panel") && view !== lastView && !reducedMotion()) {
    const previous = Number(lastView.slice(5));
    const activeTab = root.querySelector("nav .on");
    const delta = previous - page;
    activeTab?.animate?.(
      [{transform: `translateX(calc(${100 * delta}% + ${2 * delta}px))`}, {transform: "translateX(0)"}],
      {duration: 210, easing: "cubic-bezier(.22,.76,.28,1)", pseudoElement: "::before"},
    );
  }
  lastView = view;
}
function save() {
  send("save", { data: { cfg, historyRows, issues, day, reserved, rx, tx } });
}
function log(s) {
  if (s)
    issues = [new Date().toLocaleString("ru") + " · " + s, ...issues].slice(
      0,
      30,
    );
}
// Kept in memory only. A failed trace must not erase the comparison point
// or cause an automatic test simply because the same IP becomes visible again.
let confirmedRoute = null;
let awaitingStableIP = false;
function change(r, { keepTraces = false } = {}) {
  if (!r) return false;
  const rotated =
    r.client === "BlancVPN" &&
    r.country &&
    !["XX", "T1"].includes(r.country) &&
    !r.warp;
  const clientChanged =
    route && (route.client !== r.client || !!r.zapret !== !!route.zapret);
  const sameLocation = confirmedRoute && !clientChanged &&
    confirmedRoute.country === r.country && confirmedRoute.warp === r.warp &&
    confirmedRoute.node === r.node;
  const changingIP = confirmedRoute && r.ip && confirmedRoute.ip !== r.ip;
  if (clientChanged || (r.ip && (!sameLocation || !changingIP)))
    awaitingStableIP = false;
  const switched =
    clientChanged ||
    (confirmedRoute && r.ip &&
      (confirmedRoute.country !== r.country ||
        confirmedRoute.warp !== r.warp ||
        (changingIP && !rotated && !awaitingStableIP)));
  if (clientChanged) confirmedRoute = null;
  if (r.ip) confirmedRoute = r;
  if (switched) {
    if (cfg.alerts && isVPN(route.client) && r.client === "Без VPN")
      send("notify", { body: "VPN отключён" });
    last = null;
    if (!keepTraces) traces = {};
    override = "Авто";
    label = "";
    showIP = false;
    notice = "";
    sites = {};
    samples = [];
  }
  if (!r.ip) showIP = false;
  route = r;
  return !!switched;
}
function start(mode, trigger = "Вручную", retry = false) {
  if (busy) return;
  if (trigger !== "Вручную" && (!online || paused || (cfg.limited && metered)))
    return;
  if (trigger === "Смена сети") {
    if (!cfg.auto || (!cfg.home && !isVPN(route?.client))) return;
    if (
      cfg.skip &&
      historyRows.some(
        (r) =>
          eligible(r) &&
          r.mode === mode &&
          r.country === route?.country &&
          r.client === who() &&
          !!r.zapret === !!route?.zapret &&
          now() - r.date < 300000,
      )
    )
      return;
  }
  if (trigger === "Расписание") {
    const cost = mode === "Полный" ? 80 : 24;
    if (
      !cfg.periodic ||
      !isVPN(route?.client) ||
      reserved + cost > cfg.cap ||
      now() - historyRows[0]?.date < 300000
    )
      return;
    reserved += cost;
    save();
  }
  when = 0;
  last = null;
  traces = {};
  progress = 0.04;
  notice = "";
  stage = "Подключение";
  busy = "test";
  scheduled = false;
  edit = false;
  active = { mode, trigger, retry };
  send("test", {
    mode,
    trigger,
    fallback: cfg.fallback,
    vpnOnly:
      trigger === "Расписание" || (trigger === "Смена сети" && !cfg.home),
  });
  render();
}
function schedule() {
  next = now() + cfg.interval * 60000 * (cfg.energy && battery ? 2 : 1);
}
function update() {
  if (updating === "Проверяю…") return;
  updating = "Проверяю…";
  updateAt = now() + 86400000;
  send("update", { install: true });
}
let scheduled = false;
let routeFailures = 0;
let refreshPending = false;
let recoveryRetries = 0;
function hideOldAddress() {
  showIP = false;
  if (route?.ip) route = {...route, ip: ""};
  // A tick doesn't normally redraw the panel. Remove sensitive text even
  // while an input has focus or a menu is open.
  root.querySelector(".ip")?.remove();
  const button = root.querySelector('[data-act="ip"]');
  if (button) {
    button.disabled = true;
    button.innerHTML = icon("eye") + "Показать IP";
  }
}
const routeUnavailable = "Не удалось проверить маршрут. Ручной замер доступен.";
function clock(v) {
  const d = new Date().toDateString();
  if (d !== day) {
    day = d;
    reserved = rx = tx = 0;
  }
  rx += v.rx;
  tx += v.tx;
  if (v.rx || v.tx) save();
  if (battery !== v.battery) {
    battery = v.battery;
    schedule();
  }
  const restored = !online && v.online;
  if (cfg.alerts && online !== v.online)
    send("notify", {
      body: v.online ? "Связь восстановлена" : "Нет подключения к сети",
    });
  online = v.online;
  metered = !!v.metered;
  if (
    busy &&
    active.trigger !== "Вручную" &&
    busy === "test" &&
    (!online || v.pathChange || (cfg.limited && metered))
  )
    send("stop");
  if (!online || v.pathChange || restored || v.resumed) {
    // A delayed change or schedule belongs to the old route. Recheck first.
    when = 0;
    waitStable = false;
    scheduled = false;
    if (showIP || route?.ip) hideOldAddress();
    refreshPending = true;
    recoveryRetries = 2;
    routeFailures = 0;
    refreshAt = now() + cfg.delay * 1000;
  }
  if (cfg.updates && !busy && online && !metered && now() >= updateAt) update();
  if (!busy && online && (!refreshPending || now() >= refreshAt)) {
    if (when && now() >= when) {
      when = 0;
      const retry = waitStable;
      waitStable = false;
      start(cfg.changeMode, "Смена сети", retry);
      return;
    }
    if (cfg.periodic && now() >= next) {
      schedule();
      scheduled = true;
    }
    if (
      scheduled ||
      (now() >= refreshAt &&
        (refreshPending || recoveryRetries > 0 ||
          cfg.auto ||
          cfg.alerts ||
          kind === "widget" ||
          cfg.tray !== "Только щит"))
    ) {
      refreshPending = false;
      refreshAt =
        now() +
        (battery && cfg.energy ? 90000 : routeFailures >= 2 ? 60000 : 30000);
      send("route");
    }
  }
  if (kind === "speed" && !busy && now() >= hideAt) show("hide");
}
function show(k) {
  closeModes();
  hidden = k === "hide";
  if (hidden) {
    showIP = false;
    kind = "panel";
    send("show", { kind: k });
    return;
  }
  kind = k;
  send("show", { kind: k });
  render();
}
function finish(v) {
  const wasTest = busy === "test";
  busy = stage = "";
  if (!wasTest && (v.cancelled || v.diagnosed)) {
    // Stopping monitoring must leave the latest speed result intact.
    tip();
    render();
    return;
  }
  progress = 0;
  notice = v.error || "";
  if (v.changed) {
    change(v.route, { keepTraces: !!v.preview });
    last = v.preview ? { ...v.preview, preview: true } : null;
    if (!v.preview) traces = {};
    if (v.preview) {
      // Wait for two equal traces before rearming an IP-only automatic test.
      awaitingStableIP = true;
      notice = "Сменился IP-адрес. Страна и узел прежние. Показана оценка без записи в историю и рейтинг.";
      waitStable = false;
    } else if (cfg.auto && !active.retry && (cfg.home || isVPN(route?.client))) {
      waitStable = true;
      notice = "Маршрут изменился. Повторю замер.";
      when = now() + cfg.delay * 1000;
    } else {
      waitStable = false;
      notice = "Маршрут изменился. Замер остановлен.";
    }
  } else if (v.reading) {
    // A successful final trace can supply the first known IP for this test.
    // Keep samples and the warning that belongs to the accepted result.
    change(v.route, { keepTraces: true });
    if (v.reading.verified) {
      routeFailures = 0;
      awaitingStableIP = false;
    }
    notice = v.error || "";
    const d = (traces.down || []).slice(1),
      mean = d.reduce((a, b) => a + b, 0) / d.length;
    const consistency =
      d.length >= 2 && mean > 0
        ? Math.max(
            0,
            1 -
              Math.sqrt(d.reduce((a, b) => a + (b - mean) ** 2, 0) / d.length) /
                mean,
          )
        : null;
    last = {
      ...v.reading,
      client: override === "Авто" ? v.reading.client : override,
      label,
      trigger: active.trigger,
      network: cfg.network,
      consistency,
    };
    const prev = historyRows.find(
      (r) =>
        eligible(r) &&
        r.client === last.client &&
        !!r.zapret === !!last.zapret &&
        r.country === last.country &&
        r.mode === last.mode,
    );
    if (
      cfg.alerts &&
      eligible(last) &&
      prev?.down &&
      prev.source === last.source &&
      last.down != null &&
      last.down < prev.down * 0.6
    )
      send("notify", { body: "Скорость снизилась более чем на 40%" });
    else if (cfg.notify && last.trigger !== "Вручную")
      send("notify", { body: last.client + " · " + trayStatus() });
    historyRows = [last, ...historyRows].slice(0, 100);
    const sources = measurementSources(last);
    if (sources && sources !== "Cloudflare")
      notice = [notice, sources === last.source ? "Резерв · " + sources : "Разные узлы · подробнее в истории"]
        .filter(Boolean).join(" · ");
    waitStable = false;
  } else if (!v.diagnosed) {
    last = null;
    traces = {};
    if (v.route) change(v.route);
  }
  if (notice && !last?.preview) log(notice);
  if (kind === "speed") hideAt = now() + 15000;
  save();
  tip();
  render();
}
window.receive = (v) => {
  if (v.ready) {
    if (v.smoke) {
      try {
        for (page = 0; page < 4; page++) render();
        kind = "widget";
        render();
        kind = "speed";
        render();
        send("smoke", { ok: true });
      } catch {
        send("smoke", { ok: false });
      }
      return;
    }
    hidden = !!v.background;
    const s = v.saved || {};
    cfg = { ...defaults, ...s.cfg };
    historyRows = s.historyRows || [];
    issues = s.issues || [];
    day = s.day;
    reserved = s.reserved || 0;
    rx = s.rx || 0;
    tx = s.tx || 0;
    version = v.version;
    login = v.login;
    diagnostics = v.diagnostics === true;
    schedule();
    recoveryRetries = 2;
    refreshAt = now() + 30000;
    send("route");
    // Let the first system tick report whether the network is metered.
    render();
    return;
  }
  if (v.hidden) {
    closeModes();
    hidden = true;
    showIP = false;
    kind = "panel";
    return;
  }
  if (v.tick) {
    clock(v);
    return;
  }
  if (v.click) {
    if (v.click === "panel" && v.visible && kind === "panel") {
      show("hide");
      return;
    }
    if (v.click === "test" || v.click === "extended") {
      if (busy && busy !== "test") {
        show("panel");
        return;
      }
      show("speed");
      start(
        v.click === "extended"
          ? modes[3]
          : cfg.mode === modes[0]
            ? modes[2]
            : cfg.mode,
      );
      return;
    }
    if (v.click === "history") page = 1;
    show("panel");
    send("route");
    return;
  }
  if (v.finished) {
    finish(v);
    return;
  }
  if ("login" in v) login = v.login;
  if ("update" in v) updating = v.update;
  if ("routeResult" in v) {
    if (busy || !online) {
      scheduled = false;
      return;
    }
    if (v.routeResult) {
      recoveryRetries = 0;
      routeFailures = 0;
      if (notice === routeUnavailable) notice = "";
    } else {
      if (showIP || route?.ip) hideOldAddress();
      routeFailures = Math.min(2, routeFailures + 1);
      if (recoveryRetries > 0) {
        recoveryRetries--;
        refreshAt = now() + (battery && cfg.energy ? 90000 : 30000);
      }
      // A background probe must not overwrite the explanation for a saved result.
      if (!notice) notice = routeUnavailable;
    }
    const changed = change(v.routeResult);
    if (changed && cfg.auto && !waitStable) {
      when = now() + cfg.delay * 1000;
    } else if (v.routeResult && !when) {
      waitStable = false;
      if (scheduled) start(cfg.periodicMode, "Расписание");
    }
    scheduled = false;
  }
  if (v.runningRoute) change(v.runningRoute);
  if (v.site) sites[v.site] = v.reply;
  if ("stability" in v) samples.push(v.stability);
  if (v.stage) {
    stage = v.stage;
    if (Number.isFinite(v.progress)) progress = Math.max(progress, v.progress);
  }
  if ("sample" in v) {
    const k = { Задержка: "ping", Загрузка: "down", Отдача: "up" }[stage];
    if (v.new || !traces[k]) traces[k] = [];
    traces[k].push(v.sample);
    if (k === "ping")
      traces.jitter = traces.ping
        .slice(1)
        .map((x, i) => Math.abs(x - traces.ping[i]));
  }
  if (v.clearLatency) {
    delete traces.ping;
    delete traces.jitter;
  }
  for (const k of ["ping", "jitter", "up", "down"])
    if (k in v) {
      last = last || {};
      last[k] = v[k];
    }
  tip();
  if (hidden) return;
  if (modeMenu) { modeMenu.dataset.refresh = "true"; return; }
  if (
    busy === "test" &&
    !v.runningRoute &&
    ("sample" in v ||
      "stage" in v ||
      "ping" in v ||
      "down" in v ||
      "up" in v) &&
    ((kind === "panel" && page !== 0) || queueLiveUpdate())
  )
    return;
  if (
    !document.activeElement?.matches(
      "input[type=text],input:not([type]),select",
    )
  )
    render();
};
function csv() {
  const cols = [
    "Время",
    "Подключение",
    "Страна",
    "Узел",
    "Метка",
    "Режим",
    "Загрузка МБ/с",
    "Отдача МБ/с",
    "Задержка мс",
    "Джиттер мс",
    "Запуск",
    "Сервер",
    "Zapret",
    "Проверен",
  ];
  const quote = (x) =>
    '"' +
    String(x ?? "")
      .replace(/^(\s*[=+@-])/, "'$1")
      .replaceAll('"', '""') +
    '"';
  send("csv", {
    text:
      "\uFEFF" +
      [
        cols,
        ...historyRows.map((r) => [
          new Date(r.date).toISOString(),
          r.client,
          r.country,
          r.node,
          r.label,
          r.mode,
          num(r.down),
          num(r.up),
          r.ping,
          r.jitter,
          r.trigger,
          measurementSources(r),
          r.zapret ? "Да" : "Нет",
          eligible(r) ? "Да" : "Нет",
        ]),
      ]
        .map((a) => a.map(quote).join(";"))
        .join("\r\n"),
  });
}
root.addEventListener("mousedown", (ev) => {
  if (ev.button !== 0) return;
  const edge = ev.target.closest("[data-resize]")?.dataset.resize;
  if (edge && kind !== "speed") {
    ev.preventDefault();
    send("resize", { edge });
    return;
  }
  if (ev.target.closest("header") && !ev.target.closest("button")) send("drag");
});
root.addEventListener("input", (ev) => {
  if (ev.target.id === "host") ev.target.setCustomValidity("");
  if (ev.target.id === "label") label = ev.target.value;
  if (ev.target.id === "network") {
    cfg.network = ev.target.value;
    save();
  }
});
root.addEventListener("change", (ev) => {
  const id = ev.target.dataset.id;
  if (!id) return;
  const v = ev.target.type === "checkbox" ? ev.target.checked : ev.target.value;
  if (id === "override") override = v;
  else if (id === "filter") filter = v;
  else if (id === "rankMode") rankMode = v;
  else if (id === "login") send("login", { enable: v });
  else if (id in cfg) {
    cfg[id] = typeof defaults[id] === "number" ? Number(v) : v;
    if (["periodic", "interval", "energy"].includes(id)) schedule();
    if (id === "updates" && v) update();
    if (id === "auto") {
      when = 0;
      waitStable = false;
      send("route");
    }
    if (
      busy === "test" &&
      ((!cfg.periodic && active.trigger === "Расписание") ||
        (active.trigger === "Смена сети" &&
          (!cfg.auto || (!cfg.home && !isVPN(route?.client)))))
    )
      send("stop");
  }
  save();
  tip();
  render();
});
root.addEventListener("click", (ev) => {
  const id = ev.target.closest("[data-act]")?.dataset.act;
  if (!id) return;
  if (id === "modes") return toggleModes();
  if (id.startsWith("page")) {
    page = Number(id.slice(-1));
    if (diagnostics) send("tab", { index: page });
    root.querySelector("main").scrollTop = 0;
    edit = showIP = confirmClear = false;
  }
  if (id === "exit" || id === "stop" || id === "diagnostics") {
    send(id);
    return;
  }
  if (["panel", "hide", "widget"].includes(id)) {
    if (id === "panel") page = 0;
    show(id);
    return;
  }
  if (id === "ip") showIP = !showIP;
  if (id === "edit") edit = !edit;
  if (id === "test") {
    start(cfg.mode);
    return;
  }
  if (id === "refresh") send("route");
  if (id === "clear") confirmClear = !confirmClear;
  if (id === "delete" && confirmClear && !busy) {
    historyRows = [];
    last = null;
    traces = {};
    confirmClear = false;
  }
  if (id === "logClear") issues = [];
  if (id === "csv") csv();
  if (id === "check") update();
  if (id === "sites" && !busy) {
    sites = {};
    busy = "sites";
    stage = "Проверка сайтов";
    send("sites", { hosts: Object.keys(services).concat(cfg.custom) });
  }
  if (id === "stability" && !busy) {
    samples = [];
    busy = "stability";
    stage = "Стабильность";
    send("stability", { minutes: cfg.duration });
  }
  if (id === "add") {
    let box = document.getElementById("host"),
      h = box.value
        .trim()
        .toLowerCase()
        .replace(/^https:\/\//, "")
        .replace(/\/$/, "");
    if (
      !/^(?:[a-z0-9-]+\.)+[a-z]{2,}$/.test(h) ||
      h in services ||
      cfg.custom.includes(h) ||
      cfg.custom.length >= 10
    ) {
      box.setCustomValidity(
        "Укажи уникальный домен. Максимум 10 дополнительных сайтов.",
      );
      box.reportValidity();
      return;
    }
    cfg.custom.push(h);
  }
  if (id.startsWith("remove")) cfg.custom.splice(Number(id.slice(6)), 1);
  save();
  render();
});
document.addEventListener("keydown", (ev) => {
  if (ev.key === "Escape") {
    if (modeMenu) closeModes(true);
    else show("hide");
  } else if (ev.target.closest?.(".mode-toggle") &&
             (ev.key === "ArrowUp" || ev.key === "ArrowDown")) {
    ev.preventDefault();
    if (!modeMenu) toggleModes();
  }
});
window.addEventListener("error", () => send("ui-error", { promise: false }));
window.addEventListener("unhandledrejection", () =>
  send("ui-error", { promise: true }),
);
send("ready");
