// Asks for the state every 2 seconds and puts it on the page. The map itself is in map.js.
import { ClusterMap, short } from "./map.js";
import { STOPS } from "./network.js";
import { Yard, nodeFacts, nodeTitle } from "./yard.js";

const REFRESH_MS = 2000;
const $ = id => document.getElementById(id);
const demo = new URLSearchParams(location.search).has("demo") || window.DEMO ? new (await import("./demo.js")).Demo() : null;

let state = null;
let selected = null;
let sliding = false; // while you drag or right after, an answer from before must not move the slider back

function el(tag, props = {}, ...children) {
  const node = Object.assign(document.createElement(tag), props);
  node.append(...children);
  return node;
}

// `selected` is a stop on the map or the name of a node
function pick(what) {
  selected = selected === what ? null : what;
  const stop = STOPS[selected] ? selected : null;
  map.select(stop);
  yard.light(STOPS[stop]?.pods ? stop : null);
  yard.select(selected);
  showSide();
}
const map = new ClusterMap($("map"), pick);
const yard = new Yard($("yard"), map, pick);

// ---- numbers at the top ----
const percent = part => `${(part * 100).toFixed(part && part < 0.1 ? 1 : 0)}%`;
const count = (list, key) => Object.entries(Object.groupBy(list, key)).map(([name, items]) => [name, items.length]);

// key, label, and what opens when you point at it: rows and a sentence
const TOTALS = [
  ["requests_per_s", "requests a second", s => [[
    ["driver-api, positions", short(s.rates.locations)], ["rider-api, orders", short(s.rates.rides)], ["pricing-service, over gRPC", short(s.rates.price)],
    ["failed", percent(s.totals.error_rate)]], "The big number is the two public APIs together."]],
  ["matched_per_min", "rides a minute", s => [
    Object.entries(s.journey).map(([step, n]) => [step, short(n)]), "Each step is counted by the service that does it."]],
  ["waiting", "messages waiting", s => [
    Object.entries(s.topics).map(([name, t]) => [name, short(t.waiting)]),
    `Kafka itself says ${short(Object.values(s.topics).reduce((sum, t) => sum + t.lag, 0))}. Services report what they've done only every 5 seconds, so that part isn't really waiting.`]],
  ["pods", "service pods", s => [
    Object.entries(s.pods).map(([name, p]) => [name, s.scalers[name] ? `${p.ready}, up to ${s.scalers[name].max}` : p.ready]), "Kong and cloudflared aren't in the big number."]],
  ["nodes", "nodes", s => [[
    ...count(s.nodes, n => [n.type || "unknown type", n.karpenter && n.spot ? "spot" : ""].filter(Boolean).join(" ")),
    ["added by Karpenter", s.nodes.filter(n => n.karpenter).length],
    ...(s.totals.dollars_per_hour ? [["all together", `$${s.totals.dollars_per_hour.toFixed(2)} an hour`]] : [])],
    s.totals.dollars_per_hour ? "The servers only, at the prices Karpenter sees. No database, NAT or load balancer." : ""]],
  ["p95_ms", "ms per order (p95)", s => [[
    ["half of the orders", `${short(s.latency.p50)} ms`], ["95 of 100", `${short(s.latency.p95)} ms`], ["99 of 100", `${short(s.latency.p99)} ms`]],
    "How long rider-api takes to answer an order, at most."]],
];
const totals = Object.fromEntries(TOTALS.map(([key, label]) => {
  const big = el("b", { textContent: "0" }), more = el("div", { className: "more", role: "tooltip", id: `more-${key}` });
  const button = el("button", { type: "button" }, big, el("span", { textContent: label }));
  button.setAttribute("aria-describedby", more.id);
  $("totals").append(el("div", { className: "total" }, button, more));
  return [key, { big, more }];
}));

function showTotals() {
  for (const [key, , details] of TOTALS) {
    const [rows, sentence] = details(state);
    totals[key].big.textContent = short(state.totals[key]);
    totals[key].more.replaceChildren(
      el("table", {}, ...rows.map(([name, value]) => el("tr", {}, el("th", { textContent: name, scope: "row" }), el("td", { textContent: value })))),
      ...(sentence ? [el("p", { textContent: sentence })] : []));
  }
  const hours = state.totals.dollars_per_hour;
  $("yard-note").textContent = hours ? `$${hours.toFixed(2)} an hour` : `${state.nodes.length} running`;
}

function showStatus() {
  const failing = state.totals?.error_rate > 0.01;
  $("status").textContent = state.problem ?? (demo ? "Demo with invented numbers"
    : failing ? `Live from ${state.env}, ${Math.round(state.totals.error_rate * 100)}% of requests fail` : `Live from ${state.env}`);
  $("status").classList.toggle("bad", Boolean(state.problem) || failing);
}

// ---- the slider ----
const minutes = s => `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;

function note(text, bad = false) {
  $("load-note").textContent = text;
  $("load-note").classList.toggle("bad", bad);
}

function showLoad() {
  const { load } = state;
  for (const control of $("load").elements) control.disabled = !load;
  if (!load) return note("The load generator isn't running here.");
  $("users").max = load.max_users;
  if (sliding) return;
  $("users").value = load.users;
  $("users-out").textContent = short(load.users);
  const worst = Math.max(load.rides.error_rate, load.pings.error_rate);
  if (worst > 0.02) note(`${Math.round(worst * 100)}% of what people send is refused.`, true);
  else note(load.stops_in_s ? `Everyone goes home in ${minutes(load.stops_in_s)} unless you change this.` : load.users ? "" : "Nobody is using the app. Move the slider.");
}

let sending = 0;
async function setUsers(users) {
  sliding = true;
  $("users").value = users;
  $("users-out").textContent = short(users);
  const mine = ++sending;
  try {
    if (demo) demo.setUsers(users);
    else {
      const answer = await fetch("api/load", {
        method: "PUT", headers: { "Content-Type": "application/json", "X-Live-Map": "1" }, body: JSON.stringify({ users }),
      });
      if (!answer.ok) throw new Error((await answer.json()).detail);
    }
  } catch (error) {
    note(`Not changed: ${error.message}.`, true);
  }
  setTimeout(() => { if (mine === sending) sliding = false; }, REFRESH_MS);
}

$("users").addEventListener("input", e => { sliding = true; $("users-out").textContent = short(+e.target.value); });
$("users").addEventListener("change", e => setUsers(+e.target.value));
$("load").addEventListener("submit", e => e.preventDefault());
for (const button of document.querySelectorAll("[data-share]")) {
  button.addEventListener("click", () => setUsers(Math.round($("users").max * button.dataset.share)));
}

// ---- the last ten minutes: three rows on one time axis, so cause and effect line up ----
function showChart() {
  const history = state.history ?? [];
  if (history.length < 2) return;
  const width = $("chart").clientWidth, left = 124, right = width - 58, end = history.at(-1)[0], start = end - 600;
  const row = 34, parts = [];
  ["People", "Messages waiting", "Service pods", "Nodes"].forEach((name, i) => {
    const values = history.map(h => h[i + 1]), top = Math.max(...values, 1), base = i * row + 28;
    const d = history.map((h, n) => `${n ? "L" : "M"}${(left + ((h[0] - start) / 600) * (right - left)).toFixed(1)},${(base - (values[n] / top) * 24).toFixed(1)}`).join("");
    parts.push(`<line x1="${left}" x2="${right}" y1="${base + 2}" y2="${base + 2}"/><path d="${d}"/>
      <text x="0" y="${base}">${name}</text><text class="now" x="${right + 8}" y="${base}">${short(values.at(-1))}</text>`);
  });
  parts.push(`<text x="${left}" y="152">10 minutes ago</text><text x="${right}" y="152" text-anchor="end">now</text>`);
  $("chart").innerHTML = `<svg viewBox="0 0 ${width} 156" aria-hidden="true">${parts.join("")}</svg>`; // only numbers and our own words
}

// ---- announcements: every change becomes a board next to its stop ----
let heard = null;
function announce() {
  const events = state.events ?? [], fresh = heard === null ? [] : events.filter(e => e.id > heard);
  heard = Math.max(heard ?? 0, ...events.map(e => e.id));
  for (const e of fresh.reverse()) {
    if (e.who) map.announce(e.who, `${state.scalers[e.who]?.keda ? "KEDA" : "HPA"}: ${e.what}`, e.why);
  }
}

// ---- the side: what happened, or the stop or node you picked ----
const LOOKS_AT = {
  cpu: m => `Adds pods above ${m.target}% of the CPU they asked for. Now ${m.now === null ? "unknown" : `${short(m.now)}%`}.`,
  messages: m => `Adds a pod for every ${m.target} messages waiting. Now ${m.now === null ? "none" : short(m.now)} for each pod.`,
  requests: m => `Adds a pod for every ${m.target} requests a second. Now ${m.now === null ? "unknown" : short(m.now)} for each pod.`,
};

function aboutStop(stop) {
  const pods = state?.pods?.[stop.pods], scaler = state?.scalers?.[stop.pods], lines = [stop.about];
  if (stop.users) lines.push(`Used by ${stop.users.map(id => STOPS[id].name).join(", ")}.`);
  if (pods) {
    lines.push([
      pods.wanted === 0 ? "No pods right now" : pods.ready < pods.wanted ? `${pods.ready} of ${pods.wanted} pods are ready` : `${pods.ready} ${pods.ready === 1 ? "pod is" : "pods are"} ready`,
      scaler ? `, ${scaler.keda ? "KEDA" : "the HPA"} can go up to ${scaler.max}.` : "."].join(""));
  }
  for (const m of scaler?.looks_at ?? []) lines.push(LOOKS_AT[m.what](m));
  return lines;
}

function aboutNode(n) {
  const age = Math.max(0, Math.round((state.at - n.born) / 60));
  return [
    `${[n.name, nodeFacts(n), n.arch].filter(Boolean).join(", ")}. ${n.karpenter ? "Karpenter added it" : "Part of the cluster from the start,"} ${age < 1 ? "just now" : `${age} min ago`}.`,
    `${Math.round(n.cpu * 100)}% of its CPU is in use.${n.price ? ` It costs $${n.price.toFixed(3)} an hour.` : ""}`,
    `${count(n.pods, p => p.app).map(([app, k]) => (k > 1 ? `${k} ${app}` : app)).join(", ") || "None of our services"}, and ${n.others} platform pods.`,
  ];
}

let shown = "";
function showSide() {
  const stop = STOPS[selected], node = state?.nodes?.find(n => n.name === selected);
  const lines = stop ? aboutStop(stop) : node ? aboutNode(node) : null;
  const key = JSON.stringify(lines ?? state?.events?.slice(0, 4) ?? []) + selected;
  if (key === shown) return;
  shown = key;
  if (!lines) {
    $("side-title").replaceChildren("What just happened");
    const items = (state?.events ?? []).slice(0, 4).map(e => el("li", {},
      el("time", { textContent: new Date(e.at * 1000).toLocaleTimeString("en-GB") }),
      el("span", {}, el("b", { textContent: e.who ? `${e.who} ` : "" }), `${e.what} `, el("small", { textContent: e.why }))));
    $("side-body").replaceChildren(items.length ? el("ul", {}, ...items) : el("p", { textContent: "Nothing yet. Change how many people use the app." }));
    return;
  }
  const close = el("button", { type: "button", textContent: "Close" });
  close.addEventListener("click", () => pick(selected));
  $("side-title").replaceChildren(stop ? stop.name : nodeTitle(node), close);
  $("side-body").replaceChildren(...lines.map(textContent => el("p", { textContent })));
}
addEventListener("keydown", e => { if (e.key === "Escape" && selected) pick(selected); });

// ---- pause ----
function setRunning(on) {
  map.setRunning(on);
  document.body.classList.toggle("paused", !on);
  $("pause").textContent = on ? "Pause" : "Play";
}
$("pause").addEventListener("click", () => setRunning(!map.running));
if (matchMedia("(prefers-reduced-motion: reduce)").matches) setRunning(false);

// ---- the loop ----
async function refresh() {
  try {
    if (demo) { demo.tick(REFRESH_MS / 1000); state = demo.state(); }
    else {
      const answer = await fetch("api/state");
      if (!answer.ok || answer.redirected) throw new Error(`status ${answer.status}`);
      state = await answer.json();
    }
  } catch {
    state = { ...state, problem: "No answer from the server. Reload the page if this stays." };
  }
  showStatus();
  if (!state.pods) return; // nothing seen yet
  if (selected && !STOPS[selected] && !state.nodes.some(n => n.name === selected)) pick(selected); // that node is gone
  map.update(state);
  yard.update(state);
  if (selected) yard.light(STOPS[selected]?.pods ? selected : null);
  announce();
  showTotals();
  showLoad();
  showChart();
  showSide();
}
await refresh();
setInterval(refresh, REFRESH_MS);
