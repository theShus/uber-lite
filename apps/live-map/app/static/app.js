// Asks for the state every 2 seconds and puts it on the page. The map itself is in map.js.
import { ClusterMap, short } from "./map.js";
import { STOPS } from "./network.js";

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

const map = new ClusterMap($("map"), id => { selected = selected === id ? null : id; map.select(selected); showSide(); });

// ---- numbers at the top ----
const TOTALS = [
  ["requests_per_s", "requests a second"],
  ["matched_per_min", "rides a minute"],
  ["waiting", "messages waiting"],
  ["pods", "service pods"],
  ["nodes", "nodes"],
  ["p95_ms", "ms per order (p95)"],
];
const totals = Object.fromEntries(TOTALS.map(([key, label]) => {
  const dd = el("dd", { textContent: "0" });
  $("totals").append(el("div", {}, el("dt", { textContent: label }), dd));
  return [key, dd];
}));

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
  const row = 44, parts = [];
  ["People", "Messages waiting", "Service pods"].forEach((name, i) => {
    const values = history.map(h => h[i + 1]), top = Math.max(...values, 1), base = i * row + 36;
    const d = history.map((h, n) => `${n ? "L" : "M"}${(left + ((h[0] - start) / 600) * (right - left)).toFixed(1)},${(base - (values[n] / top) * 28).toFixed(1)}`).join("");
    parts.push(`<line x1="${left}" x2="${right}" y1="${base + 2}" y2="${base + 2}"/><path d="${d}"/>
      <text x="0" y="${base}">${name}</text><text class="now" x="${right + 8}" y="${base}">${short(values.at(-1))}</text>`);
  });
  parts.push(`<text x="${left}" y="148">10 minutes ago</text><text x="${right}" y="148" text-anchor="end">now</text>`);
  $("chart").innerHTML = `<svg viewBox="0 0 ${width} 150" aria-hidden="true">${parts.join("")}</svg>`; // only numbers and our own words
}

// ---- the side: what happened, or the stop you picked ----
let shown = "";
function showSide() {
  const stop = STOPS[selected];
  const key = stop ? `${selected} ${JSON.stringify(state?.pods?.[stop.pods])}` : JSON.stringify(state?.events?.slice(0, 4));
  if (key === shown) return;
  shown = key;
  if (!stop) {
    $("side-title").replaceChildren("What just happened");
    const items = (state?.events ?? []).slice(0, 4).map(e => el("li", {},
      el("time", { textContent: new Date(e.at * 1000).toLocaleTimeString("en-GB") }),
      el("span", {}, el("b", { textContent: e.who ? `${e.who} ` : "" }), `${e.what} `, el("small", { textContent: e.why }))));
    $("side-body").replaceChildren(items.length ? el("ul", {}, ...items) : el("p", { textContent: "Nothing yet. Change how many people use the app." }));
    return;
  }
  const close = el("button", { type: "button", textContent: "Close" });
  close.addEventListener("click", () => { selected = null; map.select(null); showSide(); });
  $("side-title").replaceChildren(stop.name, close);
  const pods = state?.pods?.[stop.pods], lines = [stop.about];
  if (stop.scale) lines.push(stop.scale);
  if (pods) lines.push(pods.wanted === 0 ? "No pods right now." : pods.ready < pods.wanted ? `${pods.ready} of ${pods.wanted} pods are ready.` : `${pods.ready} ${pods.ready === 1 ? "pod is" : "pods are"} ready.`);
  $("side-body").replaceChildren(...lines.map(textContent => el("p", { textContent })));
}
addEventListener("keydown", e => { if (e.key === "Escape" && selected) { selected = null; map.select(null); showSide(); } });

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
  map.update(state);
  for (const [key] of TOTALS) totals[key].textContent = short(state.totals[key]);
  showLoad();
  showChart();
  showSide();
}
await refresh();
setInterval(refresh, REFRESH_MS);
