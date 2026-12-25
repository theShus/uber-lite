// Draws the map and moves the trains.
import { LINES, PLATFORMS, STOPS } from "./network.js";

const SPEED = 190; // map units a second
const NS = "http://www.w3.org/2000/svg";

function add(parent, tag, attrs = {}, text) {
  const node = document.createElementNS(NS, tag);
  for (const [name, value] of Object.entries(attrs)) node.setAttribute(name, value);
  if (text !== undefined) node.textContent = text;
  parent.append(node);
  return node;
}

export const short = n => (n >= 100 ? Math.round(n).toLocaleString("en") : n >= 10 ? Math.round(n) : Math.round(n * 10) / 10);

/** Trains a second for that many requests a second: more is always more, but 250 must not cover the line. */
const trains = rate => (rate < 0.02 ? 0 : rate <= 1 ? rate : Math.min(3.4, 1 + Math.log2(rate) * 0.3));

/** Two corners outside the VPC: what the colours mean, and what the signs mean. */
function legend(svg) {
  const row = (x, y, draw, text) => { draw(y); add(svg, "text", { x: x + 40, y: y + 5, class: "meta" }, text); };
  const title = (y, text) => add(svg, "text", { x: 16, y, class: "b small" }, text);
  title(30, "Lines");
  [["rides", "a ride, start to end"], ["places", "where the drivers are"], ["news", "notifications"], ["price", "what does it cost?"]]
    .forEach(([color, text], i) => row(16, 48 + i * 20, y => add(svg, "path", { d: `M20,${y} H44`, class: `line ${color} key` }), text));
  title(470, "Signs");
  row(16, 488, y => add(svg, "rect", { x: 25, y: y - 2.75, width: 14, height: 5.5, rx: 2, class: "train" }), "requests on their way");
  row(16, 507, y => { add(svg, "circle", { cx: 26, cy: y, r: 5, class: "pod" }); add(svg, "circle", { cx: 40, cy: y, r: 4.5, class: "pod starting still" }); }, "a pod, one starting");
  row(16, 526, y => [0, 1, 2].forEach(i => add(svg, "circle", { cx: 23 + i * 9, cy: y, r: 3.4, class: "places-dot" })), "messages waiting");
  row(16, 545, y => add(svg, "rect", { x: 21, y: y - 6, width: 24, height: 12, rx: 6, class: "plate asleep-key" }), "asleep, no pods");
}

export class ClusterMap {
  constructor(svg, onSelect) {
    this.onSelect = onSelect;
    this.running = true;
    add(svg, "rect", { x: 244, y: 14, width: 1188, height: 530, rx: 22, fill: "var(--ground)" });
    this.place = add(svg, "text", { x: 266, y: 44, class: "b" });
    this.placeNote = add(svg, "text", { x: 266, y: 64, class: "meta" });
    add(svg, "rect", { x: 822, y: 254, width: 508, height: 164, rx: 14, fill: "var(--hall)" });
    add(svg, "text", { x: 1060, y: 372, class: "big", "text-anchor": "middle" }, "Kafka");
    add(svg, "text", { x: 1060, y: 393, class: "meta", "text-anchor": "middle" }, "messages wait here");
    this.lines = LINES.map(line => this.#line(svg, line));
    this.trainLayer = add(svg, "g");
    this.links = add(svg, "g", { class: "links" });
    this.platforms = Object.entries(PLATFORMS).map(([name, p]) => this.#platform(svg, name, p));
    this.stops = Object.entries(STOPS).map(([id, s]) => this.#stop(svg, id, s));
    legend(svg);
    this.boards = add(svg, "g", { "aria-hidden": "true" }); // the event list says the same
    this.trains = [];
    this.last = performance.now();
    requestAnimationFrame(now => this.#frame(now));
  }

  #line(svg, line) {
    const path = add(svg, "path", { d: line.d, class: `line ${line.color}` });
    const length = path.getTotalLength();
    const steps = Math.ceil(length / 4);
    const points = Array.from({ length: steps + 1 }, (_, i) => path.getPointAtLength((length * i) / steps));
    return { ...line, length, points, perSecond: 0, due: Math.random() };
  }

  #platform(svg, name, p) {
    const group = add(svg, "g", { class: "queue" });
    add(group, "text", { x: p.x, y: p.below ? p.y + 22 : p.y - 14, "text-anchor": "middle", class: "b" }, name);
    const crowd = Array.from({ length: 20 }, (_, i) =>
      add(group, "circle", { cx: p.x - 41 + (i % 10) * 9.1, cy: p.y + (p.below ? -13 : 13) + Math.floor(i / 10) * (p.below ? -9 : 9), r: 3.4, class: p.color }));
    const count = add(group, "text", { x: p.x + 52, y: p.y + (p.below ? -12 : 23), class: "b" });
    return { name, crowd, count };
  }

  #stop(svg, id, s) {
    const group = add(svg, "g", { class: "stop", role: "button", tabindex: 0, "aria-label": s.name });
    const select = () => this.onSelect(id);
    group.addEventListener("click", select);
    group.addEventListener("keydown", e => {
      if (e.key === "Enter" || e.key === " ") { e.preventDefault(); select(); }
    });
    const tall = s.kind === "edge";
    const plate = add(group, "rect", { class: "plate", rx: s.kind === "store" ? 3 : 15 });
    const above = s.label === "above";
    const half = tall ? 27 : 15;
    const lines = tall ? 1 : 2;
    const nameY = s.kind === "store" ? s.y - 26 : above ? s.y - half - 10 - (tall ? 0 : (lines - 1) * 19) : s.y + half + 20;
    const name = add(group, "text", { x: s.x, y: nameY, "text-anchor": "middle", class: "b" }, s.name);
    const meta = add(group, "text", { x: s.x, y: tall ? s.y + half + 21 : s.kind === "store" ? s.y + 38 : nameY + 19, "text-anchor": "middle", class: "meta" }, s.meta);
    const node = { id, ...s, group, plate, name, meta, tall, dots: add(group, "g") };
    this.#pods(node, s.pods ? 1 : 0, s.pods ? 1 : 0);
    return node;
  }

  /** One dot in the plate per pod: solid when it takes traffic, hollow while it starts. The plate grows with them. */
  #pods(stop, ready, wanted) {
    const key = `${ready}/${wanted}`;
    if (stop.key === key) return;
    stop.key = key;
    const all = Math.max(ready, wanted), gap = 16;
    const [w, h] = stop.tall ? [30, Math.max(54, all * gap + 16)] : stop.kind === "people" ? [30, 30] : stop.kind === "store" ? [64, 32] : [Math.max(82, all * gap + 18), 30];
    for (const [name, value] of Object.entries({ x: stop.x - w / 2, y: stop.y - h / 2, width: w, height: h })) stop.plate.setAttribute(name, value);
    stop.dots.replaceChildren();
    for (let i = 0; i < all; i++) {
      const off = (i - (all - 1) / 2) * gap;
      add(stop.dots, "circle", {
        cx: stop.x + (stop.tall ? 0 : off), cy: stop.y + (stop.tall ? off : 0), r: 5.2, class: `pod${i < ready ? "" : " starting"}`,
      });
    }
  }

  select(id) {
    this.selected = id;
    for (const s of this.stops) s.group.classList.toggle("on", s.id === id);
    const picked = this.stops.find(s => s.id === id);
    this.light(picked?.users ? new Set([id, ...picked.users]) : null);
    this.links.replaceChildren();
    for (const user of picked?.users ?? []) {
      const { x, y } = STOPS[user];
      add(this.links, "line", { x1: picked.x, y1: picked.y, x2: x, y2: y });
    }
  }

  /** Shows only these stops at full strength; null: all of them. */
  light(ids) {
    for (const s of this.stops) s.group.classList.toggle("dim", Boolean(ids) && !ids.has(s.id));
  }

  /** A station board next to the stop, for a few seconds. */
  announce(app, title, why) {
    const stop = this.stops.find(s => s.pods === app);
    if (!stop?.say) return;
    this.boards.querySelector(`[data-stop=${stop.id}]`)?.remove();
    const [x, y] = stop.say, group = add(this.boards, "g", { class: "board", "data-stop": stop.id });
    const plate = add(group, "rect", { rx: 5 });
    const words = [add(group, "text", { x, y: why ? y - 3 : y + 6, "text-anchor": "middle", class: "b" }, title)];
    if (why) words.push(add(group, "text", { x, y: y + 16, "text-anchor": "middle", class: "why" }, why));
    const width = Math.max(...words.map(w => w.getComputedTextLength())) + 24, height = why ? 48 : 32;
    for (const [name, value] of Object.entries({ x: x - width / 2, y: y - height / 2, width, height })) plate.setAttribute(name, value);
    setTimeout(() => group.remove(), 7000);
  }

  update(state) {
    this.place.textContent = state.edge ? "VPC in eu-central-1" : "kind cluster";
    this.placeNote.textContent = state.edge ? "No public subnets" : "The copy for trying things out";
    for (const line of this.lines) line.perSecond = trains(line.rate(state) || 0);
    for (const p of this.platforms) {
      const waiting = state.topics[p.name].waiting;
      // up to 20 people on the platform; past that the number says how many
      p.crowd.forEach((dot, i) => dot.setAttribute("visibility", i < waiting ? "visible" : "hidden"));
      p.count.textContent = waiting > 3 ? short(waiting) : "";
    }
    for (const s of this.stops) {
      const pods = s.pods && state.pods[s.pods];
      if (pods) this.#pods(s, pods.ready, pods.wanted);
      const absent = s.kind === "edge" && !state.edge; // on dev the simulator calls the services directly
      s.group.classList.toggle("absent", absent);
      s.group.classList.toggle("asleep", Boolean(pods) && pods.wanted === 0 && pods.ready === 0);
      s.group.classList.toggle("trouble", Boolean(pods) && pods.wanted > 0 && pods.ready === 0);
      if (absent) s.meta.textContent = s.id === "kong" ? "skipped" : "prod only";
      if (s.count) s.meta.textContent = state.load ? `${short(state.load[s.count] ?? 0)} ${state.load[s.count] === 1 ? "person" : "people"}` : "";
      else if (s.kind === "store") {
        s.meta.textContent = `${short(s.rate(state))} ${s.unit}`;
        if (s.id === "postgres") s.name.textContent = state.edge ? "RDS Postgres" : "Postgres";
      } else if (s.rate) s.meta.textContent = [`${short(s.rate(state))}/s`, s.by, s.store === "Postgres" && state.edge ? "RDS" : s.store].filter(Boolean).join(", ");
    }
  }

  setRunning(on) {
    this.running = on;
    this.last = performance.now();
  }

  #frame(now) {
    const dt = Math.min(0.1, (now - this.last) / 1000);
    this.last = now;
    if (this.running) this.step(dt);
    requestAnimationFrame(next => this.#frame(next));
  }

  step(dt) {
    for (const line of this.lines) {
      line.due += line.perSecond * dt;
      while (line.due >= 1) {
        line.due -= 1;
        const small = line.color === "price";
        const node = add(this.trainLayer, "rect", { class: "train", x: small ? -4 : -7, y: small ? -2 : -2.75, width: small ? 8 : 14, height: small ? 4 : 5.5, rx: 2 });
        this.trains.push({ line, at: 0, node });
      }
    }
    this.trains = this.trains.filter(t => {
      t.at += SPEED * dt;
      const { points, length } = t.line;
      if (t.at >= length) { t.node.remove(); return false; }
      const exact = (t.at / length) * (points.length - 1), i = Math.floor(exact), part = exact - i;
      const a = points[i], b = points[i + 1];
      const x = a.x + (b.x - a.x) * part, y = a.y + (b.y - a.y) * part;
      t.node.setAttribute("transform", `translate(${x.toFixed(1)} ${y.toFixed(1)}) rotate(${(Math.atan2(b.y - a.y, b.x - a.x) * 57.296).toFixed(0)})`);
      return true;
    });
  }
}
