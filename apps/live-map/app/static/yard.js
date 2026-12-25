// The nodes under the map: each one is a carriage, its windows are the pods it carries.
import { COLOR, STOPS } from "./network.js";

const stopOf = app => Object.keys(STOPS).find(id => STOPS[id].pods === app);
const zone = name => name.replace(/^[a-z]+-[a-z]+-/, ""); // eu-central-1a -> 1a

function el(tag, props = {}, ...children) {
  const node = Object.assign(document.createElement(tag), props);
  node.append(...children);
  return node;
}

export const nodeTitle = n => n.type || n.name;
export const nodeFacts = n => [n.karpenter ? (n.spot ? "spot" : "on demand") : "", n.zone && zone(n.zone)].filter(Boolean).join(", ");

export class Yard {
  constructor(root, map, onSelect) {
    Object.assign(this, { root, map, onSelect, cars: new Map(), first: true });
    this.wait = el("div", { className: "car waiting", hidden: true });
    root.append(this.wait);
  }

  update(state) {
    const here = new Set(state.nodes.map(n => n.name));
    for (const [name, car] of this.cars) if (!here.has(name)) { car.remove(); this.cars.delete(name); }
    for (const n of state.nodes) {
      let car = this.cars.get(n.name);
      if (!car) {
        car = el("button", { type: "button", className: `car${n.karpenter ? " added" : ""}${this.first ? "" : " arriving"}` });
        car.addEventListener("click", () => this.onSelect(n.name));
        car.addEventListener("pointerenter", () => this.map.light(new Set(car.stops)));
        car.addEventListener("pointerleave", () => this.map.select(this.map.selected));
        this.cars.set(n.name, car);
        this.wait.before(car);
      }
      const key = JSON.stringify([n.pods, n.others, Math.round(n.cpu * 50), n.ready, n.type]);
      if (car.key === key) continue;
      car.key = key;
      car.stops = n.pods.map(p => stopOf(p.app));
      car.classList.toggle("broken", !n.ready);
      car.replaceChildren(
        el("span", { className: "windows" }, ...n.pods.map(p => {
          const dot = el("i", { className: `${COLOR[p.app] ?? "edge"}${p.ready ? "" : " starting"}`, title: p.name });
          dot.dataset.stop = stopOf(p.app);
          return dot;
        })),
        el("span", { className: "facts" }, el("b", { textContent: nodeTitle(n) }), ` ${nodeFacts(n)}`),
        el("span", { className: "cpu", title: `${Math.round(n.cpu * 100)}% of the CPU in use` }, el("u", { style: `width:${Math.min(100, n.cpu * 100)}%` })),
      );
    }
    const pods = state.homeless.length;
    this.wait.hidden = pods === 0;
    this.wait.replaceChildren(
      el("span", { className: "windows" }, ...state.homeless.map(app => el("i", { className: `${COLOR[app] ?? "edge"} starting`, title: app }))),
      el("span", { className: "facts" }, el("b", { textContent: `${pods} ${pods === 1 ? "pod waits" : "pods wait"} for a node` })),
    );
    this.first = false;
  }

  /** The pods of one stop, on all carriages. */
  light(id) {
    this.root.classList.toggle("picking", Boolean(id));
    for (const dot of this.root.querySelectorAll("i")) dot.classList.toggle("on", dot.dataset.stop === id);
  }

  select(name) {
    for (const [n, car] of this.cars) car.classList.toggle("on", n === name);
  }
}
