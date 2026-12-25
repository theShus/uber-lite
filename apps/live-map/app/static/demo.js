// The page without a cluster: open it with ?demo. The same shape as /api/state, with invented numbers that
// follow the same scaling rules. For trying the page out, and for the day the cluster is down during a demo.

const isReady = pod => pod.age > 7;
const HPA = (cpu, min, max) => ({ min, max, want: () => Math.ceil(cpu()) });

export class Demo {
  constructor() {
    this.users = 100;
    this.now = Date.now() / 1000 - 600;
    this.waiting = { "ride.requested": 0, "ride.matched": 0, "trip.completed": 0, "driver.locations": 0, "notification.requested": 0 };
    this.lags = { rides: 0, trips: 0 };
    this.told = 0;
    this.made = 0;
    this.empty = 0;
    this.arriving = 0;
    this.nodes = ["a", "b", "c"].map(z => this.node("t4g.large", z, false));
    this.nodes.push(this.node("c7g.large", "a", true));
    this.history = [];
    this.events = [];
    const rides = () => (this.users * 0.25) / 30, places = () => (this.users * 0.75) / 3;
    this.rides = rides;
    this.places = places;
    this.services = {
      "rider-api": HPA(() => rides() / 2.2, 2, 5),
      "pricing-service": HPA(() => rides() / 3, 2, 5),
      "trip-service": HPA(() => rides() / 3.4, 2, 5),
      "payment-service": HPA(() => rides() / 4.5, 2, 5),
      "driver-api": { min: 2, max: 5, want: () => Math.ceil(places() / 50) },
      "matching-service": { min: 1, max: 6, topic: "ride.requested", per: 20, each: 1.9 },
      "location-service": { min: 1, max: 12, topic: "driver.locations", per: 200, each: 34 },
      "notification-service": { min: 0, max: 3, topic: "notification.requested", per: 10, each: 9 },
      "kong-gateway": { min: 2, max: 4, want: () => Math.ceil((places() + rides()) / 90) },
      cloudflared: { min: 2, max: 2, want: () => 2 },
    };
    for (const s of Object.values(this.services)) Object.assign(s, { pods: [], calm: 0, patience: 0 });
    for (const [name, s] of Object.entries(this.services)) for (let i = 0; i < Math.max(1, s.min); i++) this.pod(name, s, 99);
    this.place(0);
    for (let i = 0; i < 300; i++) {
      if (i === 90) this.users = 650;
      if (i === 200) this.users = 200;
      this.tick(2);
    }
  }

  node(type, zone, karpenter) {
    const n = ++this.made;
    return { name: `ip-10-0-${50 + n * 7}-${(n * 83) % 250}`, type, zone: `eu-central-1${zone}`, arch: "arm64", spot: karpenter, karpenter,
      price: karpenter ? 0.031 : 0.077, ready: true, born: this.now ?? 0, pods: [], others: karpenter ? 7 : 22 };
  }

  pod(app, s, age) {
    s.pods.push({ name: `${app}-${(++this.made * 7919).toString(36)}`, app, age, node: null });
  }

  /** Gives every pod a node. When the nodes are full, a new one comes after a while, as with Karpenter. */
  place(dt) {
    const all = Object.values(this.services).flatMap(s => s.pods);
    const room = n => (n.karpenter ? 11 : 0) - all.filter(p => p.node === n).length;
    for (const p of all.filter(p => !p.node)) {
      const own = p.app === "kong-gateway" || p.app === "cloudflared";
      p.node = own ? this.nodes[all.indexOf(p) % 3] : this.nodes.filter(n => room(n) > 0).sort((a, b) => room(b) - room(a))[0] ?? null;
    }
    const homeless = all.filter(p => !p.node).length;
    if (homeless && !this.arriving) this.tell(null, `${homeless} ${homeless === 1 ? "pod waits" : "pods wait"} for a node`, "");
    this.arriving = homeless ? this.arriving + dt : 0;
    if (this.arriving >= 12) {
      const n = this.node(["c7g.large", "c6gd.large", "m7g.large"][this.made % 3], "bca"[this.made % 3], true);
      this.nodes.push(n);
      this.tell(null, "a new node", `${n.type} spot`);
      this.arriving = 0;
    }
    const idle = this.nodes.slice(4).find(n => !all.some(p => p.node === n));
    this.empty = idle ? this.empty + dt : 0;
    if (this.empty >= 20) {
      this.nodes = this.nodes.filter(n => n !== idle);
      this.tell(null, "a node left", idle.type);
      this.empty = 0;
    }
    for (const n of this.nodes) n.pods = all.filter(p => p.node === n);
    this.homeless = all.filter(p => !p.node).map(p => p.app);
  }

  tell(who, what, why) {
    this.events.unshift({ id: ++this.told, at: this.now, who, what, why });
    this.events.length = Math.min(this.events.length, 12);
  }

  setUsers(users) {
    if (users !== this.users) this.tell(null, `${this.users} to ${users} people`, "");
    this.users = users;
  }

  tick(dt) {
    this.now += dt;
    this.lags.rides += (this.rides() - this.lags.rides) * Math.min(1, dt / 4);
    this.lags.trips += (this.lags.rides - this.lags.trips) * Math.min(1, dt / 8);
    const arriving = { "ride.requested": this.rides(), "driver.locations": this.places(), "notification.requested": this.lags.rides * 2 };
    for (const [name, s] of Object.entries(this.services)) {
      for (const p of s.pods) if (p.node) p.age += dt;
      const ready = s.pods.filter(isReady).length;
      let want = s.topic ? 0 : s.want();
      if (s.topic) {
        const can = ready * s.each, before = this.waiting[s.topic];
        this.waiting[s.topic] = Math.max(0, before + (arriving[s.topic] - can) * dt);
        s.out = Math.min(can, arriving[s.topic] + before / dt);
        want = Math.max(Math.ceil(this.waiting[s.topic] / s.per), Math.ceil(arriving[s.topic] / s.each - 0.05));
        if (s.min === 0 && arriving[s.topic] > 0.05) want = Math.max(1, want);
      }
      want = Math.max(s.min, Math.min(s.max, want));
      const have = s.pods.length;
      if (want > have && (s.patience += dt) >= 4) {
        const next = Math.min(want, have + 2);
        while (s.pods.length < next) this.pod(name, s, 0);
        this.tell(name, `${have} to ${next} pods`, s.topic ? `${Math.round(this.waiting[s.topic]).toLocaleString("en")} waiting` : name === "driver-api" ? `${Math.round(this.places())} requests/s` : "busy CPU");
        s.patience = s.calm = 0;
      } else if (want < have && (s.calm += dt) >= 24) {
        s.pods.pop();
        s.calm = 14;
        this.tell(name, `${have} to ${have - 1} pods`, have === 1 ? "idle" : "less work");
      } else if (want === have) s.patience = s.calm = 0;
    }
    this.place(dt);
    this.history.push([this.now, this.users, this.totalWaiting(), this.podCount(), this.nodes.length]);
    while (this.history[0][0] < this.now - 600) this.history.shift();
  }

  scaler(name, s) {
    const looks_at = s.topic ? [{ what: "messages", now: this.waiting[s.topic] / Math.max(1, s.pods.length), target: s.per }]
      : name === "driver-api" ? [{ what: "requests", now: this.places() / s.pods.length, target: 50 }]
      : [{ what: "cpu", now: (Math.max(0.1, s.want ? s.want() : 0) / s.pods.length) * 62, target: 70 }];
    return { keda: Boolean(s.topic) || name === "driver-api", min: s.min, max: s.max, looks_at };
  }

  podCount() {
    return Object.entries(this.services).filter(([n]) => n !== "kong-gateway" && n !== "cloudflared")
      .reduce((sum, [, s]) => sum + s.pods.filter(isReady).length, 0);
  }

  totalWaiting() {
    return Object.values(this.waiting).reduce((a, b) => a + Math.round(b), 0);
  }

  state() {
    const { rides, trips } = this.lags, out = name => this.services[name].out;
    const flow = { "ride.requested": [this.rides(), out("matching-service")], "ride.matched": [rides, rides], "trip.completed": [trips, trips],
      "driver.locations": [this.places(), out("location-service")], "notification.requested": [rides * 2, out("notification-service")] };
    return {
      ok: true, problem: null, demo: true, edge: true, env: "demo",
      pods: Object.fromEntries(Object.entries(this.services).map(([n, s]) => [n, { ready: s.pods.filter(isReady).length, wanted: s.pods.length }])),
      topics: Object.fromEntries(Object.entries(flow).map(([t, [i, o]]) => [t, { in: i, out: o, waiting: Math.round(this.waiting[t]), lag: Math.round(this.waiting[t] + o * 2.5) }])),
      rates: { rides: this.rides(), locations: this.places(), price: this.rides() },
      totals: { requests_per_s: this.rides() + this.places(), matched_per_min: rides * 60, waiting: this.totalWaiting(), pods: this.podCount(),
        nodes: this.nodes.length, dollars_per_hour: this.nodes.reduce((sum, n) => sum + n.price, 0), p95_ms: 38 + this.rides() * 3, error_rate: 0 },
      nodes: this.nodes.map(n => ({ ...n, cpu: Math.min(0.96, (n.karpenter ? 0.05 : 0.17) + n.pods.length * 0.02 + (n.karpenter ? n.pods.filter(isReady).length * this.users * 0.00006 : this.users * 0.0002)),
        pods: n.pods.map(p => ({ name: p.name, app: p.app, ready: isReady(p) })) })),
      homeless: this.homeless,
      scalers: Object.fromEntries(Object.entries(this.services).filter(([n]) => n !== "cloudflared").map(([n, s]) => [n, this.scaler(n, s)])),
      journey: { ordered: this.rides() * 60, matched: rides * 60, "no driver near": 0, finished: trips * 60, charged: trips * 58.8, "payment failed": trips * 1.2 },
      latency: { p50: 14 + this.rides(), p95: 38 + this.rides() * 3, p99: 70 + this.rides() * 9 },
      at: this.now,
      load: { users: this.users, riders: Math.round(this.users * 0.25), drivers: this.users - Math.round(this.users * 0.25), max_users: 1000, stops_in_s: null, rides: { per_s: this.rides(), error_rate: 0 }, pings: { per_s: this.places(), error_rate: 0 } },
      events: this.events, history: this.history,
    };
  }
}
