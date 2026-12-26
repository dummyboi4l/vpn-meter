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
const logos = { BlancVPN: "blanc", Amnezia: "amnezia", WARP: "warp" };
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
  `<span class="logo" style="${brand(x)};background-image:${logos[x] ? "var(--" + logos[x] + ")" : "var(--brand)"}">${logos[x] ? "" : x === "Happ" ? "H" : x === "INCY" ? "I" : x === "Без VPN" ? "⌂" : "◎"}</span>`;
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
function graph(values, color) {
  const vals = values || [],
    max = Math.max(...vals, 1),
    p = vals.map((x, i) => [
      3 + (147 * i) / Math.max(1, vals.length - 1),
      26 - (22 * x) / max,
    ]),
    c = "var(--" + color + ")";
  if (!p.length)
    return `<svg><path d="M2 14 H146" stroke="${c}" opacity=".4" stroke-dasharray="3 4"/></svg>`;
  let d = "M" + p[0];
  for (let i = 1; i < p.length; i++) {
    let [a, b] = p[i - 1],
      [x, y] = p[i],
      m = (a + x) / 2;
    d += ` C${m} ${b} ${m} ${y} ${x} ${y}`;
  }
  const [x, y] = p.at(-1);
  return `<svg viewBox="0 0 153 30" preserveAspectRatio="none"><defs><linearGradient id="${color}" x2="0" y2="1"><stop stop-color="${c}" stop-opacity=".3"/><stop offset="1" stop-color="${c}" stop-opacity="0"/></linearGradient></defs><path d="${d} V30 H3 Z" fill="url(#${color})"/><path d="${d}" fill="none" stroke="${c}" stroke-width="1.7"/><circle cx="${x}" cy="${y}" r="2.7" fill="${c}"/></svg>`;
}
const value = (v, u = "МБ/с") =>
  `<div class="value"><div class="digits"><span style="font-size:${v.length > 5 ? "80%" : "100%"}">${v}</span></div><span>${u}</span></div>`;
function hero() {
  const r = last || {},
    mode = busy === "test" ? active.mode : r.mode || cfg.mode;
  const metric = (name, key, color, lat = false) =>
    `<div class="metric"><h3 class="${color}">${name}</h3>${value(lat ? String(ms(r[key] ?? traces[key]?.at(-1))) : num(r[key] ?? traces[key]?.at(-1)), lat ? "мс" : "МБ/с")}${graph(traces[key], color)}</div>`;
  const delay = metric("◷  Задержка", "ping", "blue", true);
  return `<div class="hero" style="${brand(who())}"><div class="metrics">${mode === modes[0] ? delay + metric("∿  Джиттер", "jitter", "mint", true) : metric("↓  Загрузка", "down", "mint") + (mode === modes[1] ? delay : metric("↑  Отдача", "up", "blue"))}</div>${mode === modes[0] ? "" : `<div class="delays"><div><small>◷  Задержка</small>${ms(r.ping)} мс</div><div><small>∿  Джиттер</small>${ms(r.jitter)} мс</div></div>`}</div>`;
}
function action() {
  return `<div class="row action">${busy ? `<b>${e(stage)}</b><progress class="grow" max="1" value="${progress}"></progress>${btn("stop", "■  Стоп")}` : btn("test", "▶  Измерить " + (cfg.mode === modes[0] ? "задержку" : "скорость"), "grow") + pick("mode", modes)}</div>`;
}
function line(r, compact = false) {
  return `<div class="history" style="${brand(r.client)}" title="${e([r.mode, r.source, r.trigger, r.rotated ? "Смена IP" : "", new Date(r.date).toLocaleString("ru")].filter(Boolean).join(" · "))}">${badge(tagged(r))}<div class="grow clip"><b>${eligible(r) ? "" : "⚠ "}${r.trigger === "Расписание" ? "◷ " : ""}${e(r.label || place(r.country))}</b>${compact ? "" : `<br><small>${e(tagged(r))} · ${e(r.node)} · ${time(r.date)}</small>`}</div><div class="right"><strong>${r.down == null && r.up == null ? "" : `<span class="mint">↓</span> ${num(r.down)}  <span class="blue">↑</span> ${num(r.up)} <small>МБ/с</small>`}</strong>${compact && r.down != null ? "" : `<div class="sub">${ms(r.ping)} мс  ·  джиттер ${ms(r.jitter)} мс</div>`}</div></div>`;
}
const recent = () =>
  `<div class="list">${
    historyRows
      .slice(0, 3)
      .map((r) => line(r, kind === "widget"))
      .join("") || "<small>Здесь появятся результаты замеров.</small>"
  }</div>`;
function home() {
  const top = `<div class="row">${badge(who())}${btn("edit", `<div style="text-align:left"><h2>${e(who())} ﹀</h2><small>${route ? e([place(route.country), route.node, label].filter(Boolean).join(" · ")) : "Определение сети…"}</small></div>`, "plain grow clip", !!busy)}${btn("ip", showIP ? "Скрыть IP" : "◉  Показать IP", "pill", !route?.ip)}${btn("refresh", "↻", "icon", !!busy)}</div>`;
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
    (notice ? `<small class="warn">${e(notice)}</small>` : "") +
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
              `<div class="row"><b>${i + 1}</b>${badge(tagged(r))}<div class="grow clip">${e(tagged(r))} · ${e(r.label || place(r.country))}<br><small>${time(r.date)} · ${ms(r.ping)} мс · джиттер ${ms(r.jitter)} мс</small></div>${num(r.down)} МБ/с<b class="mint">${score(r)}</b></div>`,
          )
          .join("") +
        "<small>Последний проверенный замер каждой локации за сутки</small>",
    ) +
    row(
      "<h2>Все замеры · " + rows.length + "</h2>",
      `<div class="row">${btn("csv", "↑ CSV", "link")}${pick("filter", ["Все сети", "Только VPN", "Без VPN", "Zapret"], filter)}${btn("clear", "⌫", "icon", !!busy)}</div>`,
    ) +
    (confirmClear
      ? row(
          "Очистить всю историю?",
          btn("delete", "Удалить") + btn("clear", "Отмена"),
        )
      : "") +
    `<div class="list">${rows.map((r) => line(r)).join("")}</div>`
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
        `<small>Сегодня ↓ ${num(rx / 1e6)}  ↑ ${num(tx / 1e6)} МБ · данные HTTP без заголовков</small><details><summary>Журнал без IP · ${issues.length}</summary>${issues.map((v) => "<p>" + e(v) + "</p>").join("")}${btn("logClear", "Очистить журнал", "link")}</details>`,
    ) +
    section(
      "Сравнение без VPN",
      `<input id="network" value="${e(cfg.network)}" maxlength="60" placeholder="Метка домашней сети"><small>Одинаковая метка для прямого подключения и VPN</small>`,
    ) +
    btn("exit", "Завершить VPN Meter")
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
  send("tip", {
    value:
      "VPN Meter · " +
      (busy || kind === "speed"
        ? trayStatus()
        : labels[cfg.tray] || "Правый клик запускает замер"),
  });
}
let lastView = "";
function render() {
  const scroll = root.querySelector("main")?.scrollTop || 0;
  root.className = kind;
  if (kind === "speed") {
    root.innerHTML = `<div class="between"><div class="grow"><small>${e(busy ? stage : "Загрузка · " + who())}</small><h1 class="clip ${busy ? "running" : ""}">${e(trayStatus())}</h1></div>${btn("panel", "↗", "icon")}${btn(busy ? "stop" : "hide", busy ? "■" : "×", "icon")}</div>`;
    return;
  }
  const widget = kind === "widget",
    title = widget
      ? tagged({ client: who(), zapret: route?.zapret }) +
        " · " +
        place(route?.country)
      : "VPN Meter";
  const header = `<header><h1 class="grow clip">${e(title)}</h1><small>${last?.date && !busy ? e(last.mode) + " · " + time(last.date) : ""}</small>${btn(widget ? "panel" : "widget", widget ? "↗" : "▣", "icon")}${btn("hide", "×", "icon")}</header>`;
  root.innerHTML =
    header +
    (widget
      ? ""
      : `<nav>${["◴  Замер", "↶  История", "∿  Монитор", "⚙  Настройки"].map((x, i) => btn("page" + i, x, i === page ? "on" : "")).join("")}</nav>`) +
    `<main><div class="stack">${widget ? hero() + action() + toggle("auto", "Автозамер") + recent() : [home, historyPage, monitor, settings][page]()}</div></main>`;
  const main = root.querySelector("main"),
    view = kind + page;
  if (lastView !== view) main.classList.add("enter");
  else main.scrollTop = scroll;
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
function change(r) {
  if (!r) return false;
  const switched =
    route &&
    (route.client !== r.client ||
      !!r.zapret !== !!route.zapret ||
      route.country !== r.country ||
      r.warp !== route.warp ||
      (route.ip !== r.ip &&
        !(
          r.client === "BlancVPN" &&
          r.country !== "XX" &&
          r.country !== "T1" &&
          !r.warp
        )));
  if (switched) {
    if (cfg.alerts && isVPN(route.client) && r.client === "Без VPN")
      send("notify", { body: "VPN отключён" });
    last = null;
    traces = {};
    override = "Авто";
    label = "";
    showIP = false;
    notice = "";
    sites = {};
    samples = [];
  }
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
  edit = false;
  active = { mode, trigger, retry };
  send("test", {
    mode,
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
    cfg.limited &&
    metered
  )
    send("stop");
  if (v.pathChange) refreshAt = now() + cfg.delay * 1000;
  if (cfg.updates && !busy && online && !metered && now() >= updateAt) update();
  if (!busy && online) {
    if (when && now() >= when) {
      when = 0;
      start(cfg.changeMode, "Смена сети", waitStable);
      return;
    }
    if (cfg.periodic && now() >= next) {
      schedule();
      scheduled = true;
    }
    if (
      scheduled ||
      (now() >= refreshAt &&
        (cfg.auto ||
          cfg.alerts ||
          kind === "widget" ||
          cfg.tray !== "Только щит"))
    ) {
      refreshAt = now() + (battery && cfg.energy ? 90000 : 30000);
      send("route");
    }
  }
  if (kind === "speed" && !busy && now() >= hideAt) show("hide");
}
function show(k) {
  if (k === "hide") {
    kind = "panel";
    send("show", { kind: k });
    return;
  }
  kind = k;
  send("show", { kind: k });
  render();
}
function finish(v) {
  busy = stage = "";
  progress = 0;
  notice = v.error || "";
  if (v.changed) {
    change(v.route);
    if (cfg.auto && !active.retry) {
      waitStable = true;
      when = now() + cfg.delay * 1000;
    } else notice = "Маршрут изменился. Замер остановлен.";
  } else if (v.reading) {
    change(v.route);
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
      prev?.down &&
      last.down != null &&
      last.down < prev.down * 0.6
    )
      send("notify", { body: "Скорость снизилась более чем на 40%" });
    else if (cfg.notify && last.trigger !== "Вручную")
      send("notify", { body: last.client + " · " + trayStatus() });
    historyRows = [last, ...historyRows].slice(0, 100);
    if (last.source !== "Cloudflare") notice += " · " + last.source;
    waitStable = false;
  } else if (!v.diagnosed) {
    last = null;
    traces = {};
    if (v.route) change(v.route);
  }
  if (notice) log(notice);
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
    schedule();
    refreshAt = now() + 30000;
    send("route");
    // Let the first system tick report whether the network is metered.
    render();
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
    if (busy) {
      scheduled = false;
      return;
    }
    let changed = change(v.routeResult);
    if (!v.routeResult)
      notice = "Не удалось проверить IP. Ручной замер доступен.";
    else if (changed && cfg.auto && !waitStable) {
      when = now() + cfg.delay * 1000;
    } else if (!changed) {
      waitStable = false;
      if (scheduled && v.routeResult) start(cfg.periodicMode, "Расписание");
    }
    scheduled = false;
  }
  if (v.runningRoute) change(v.runningRoute);
  if (v.site) sites[v.site] = v.reply;
  if ("stability" in v) samples.push(v.stability);
  if (v.stage) {
    stage = v.stage;
    progress = v.progress;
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
  for (const k of ["ping", "jitter", "up", "down"])
    if (k in v) {
      last = last || {};
      last[k] = v[k];
    }
  tip();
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
          r.source,
          r.zapret ? "Да" : "Нет",
          eligible(r) ? "Да" : "Нет",
        ]),
      ]
        .map((a) => a.map(quote).join(";"))
        .join("\r\n"),
  });
}
root.addEventListener("mousedown", (ev) => {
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
  if (id.startsWith("page")) {
    page = Number(id.slice(-1));
    root.querySelector("main").scrollTop = 0;
    edit = showIP = confirmClear = false;
  }
  if (id === "exit" || id === "stop") {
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
  if (id === "delete" && confirmClear) {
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
  if (ev.key === "Escape") show("hide");
});
send("ready");
