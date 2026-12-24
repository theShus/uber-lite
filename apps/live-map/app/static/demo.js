// The page without a cluster: open it with ?demo. The same shape as /api/state, with invented numbers that
// follow the same scaling rules. For trying the page out, and for the day the cluster is down during a demo.

const HPA = (cpu, min, max) => ({ min, max, want: () => Math.ceil(cpu()) });

export class Demo {
  constructor() {
    this.users = 100;
    this.now = Date.now() / 1000 - 600;
    this.waiting = { "ride.requested": 0, "ride.matched": 0, "trip.completed": 0, "driver.locations": 0, "notification.requested": 0 };
    this.lags = { rides: 0, trips: 0 };
    this.nodes = 5;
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
    for (const s of Object.values(this.services)) Object.assign(s, { ages: Array(Math.max(1, s.min)).fill(99), calm: 0, patience: 0 });
    for (let i = 0; i < 300; i++) {
      if (i === 90) this.users = 650;
      if (i === 200) this.users = 200;
      this.tick(2);
    }
  }

  tell(who, what, why) {
    this.events.unshift({ at: this.now, who, what, why });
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
      s.ages = s.ages.map(a => a + dt);
      const ready = s.ages.filter(a => a > 7).length;
      let want = s.topic ? 0 : s.want();
      if (s.topic) {
        const can = ready * s.each, before = this.waiting[s.topic];
        this.waiting[s.topic] = Math.max(0, before + (arriving[s.topic] - can) * dt);
        s.out = Math.min(can, arriving[s.topic] + before / dt);
        want = Math.max(Math.ceil(this.waiting[s.topic] / s.per), Math.ceil(arriving[s.topic] / s.each - 0.05));
        if (s.min === 0 && arriving[s.topic] > 0.05) want = Math.max(1, want);
      }
      want = Math.max(s.min, Math.min(s.max, want));
      const have = s.ages.length;
      if (want > have && (s.patience += dt) >= 4) {
        const next = Math.min(want, have + 2);
        while (s.ages.length < next) s.ages.push(0);
        this.tell(name, `${have} to ${next} pods`, s.topic ? `${Math.round(this.waiting[s.topic]).toLocaleString("en")} waiting` : name === "driver-api" ? `${Math.round(this.places())} requests/s` : "busy CPU");
        s.patience = s.calm = 0;
      } else if (want < have && (s.calm += dt) >= 24) {
        s.ages.pop();
        s.calm = 14;
        this.tell(name, `${have} to ${have - 1} pods`, have === 1 ? "idle" : "less work");
      } else if (want === have) s.patience = s.calm = 0;
    }
    const pods = this.podCount(), nodes = 3 + Math.max(1, Math.ceil(pods / 9));
    if (nodes !== this.nodes) this.tell(null, `${this.nodes} to ${nodes} nodes`, nodes > this.nodes ? "Karpenter" : "not needed");
    this.nodes = nodes;
    this.history.push([this.now, this.users, this.totalWaiting(), pods]);
    while (this.history[0][0] < this.now - 600) this.history.shift();
  }

  podCount() {
    return Object.entries(this.services).filter(([n]) => n !== "kong-gateway" && n !== "cloudflared")
      .reduce((sum, [, s]) => sum + s.ages.filter(a => a > 7).length, 0);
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
      pods: Object.fromEntries(Object.entries(this.services).map(([n, s]) => [n, { ready: s.ages.filter(a => a > 7).length, wanted: s.ages.length }])),
      topics: Object.fromEntries(Object.entries(flow).map(([t, [i, o]]) => [t, { in: i, out: o, waiting: Math.round(this.waiting[t]) }])),
      rates: { rides: this.rides(), locations: this.places(), price: this.rides() },
      totals: { requests_per_s: this.rides() + this.places(), matched_per_min: rides * 60, waiting: this.totalWaiting(), pods: this.podCount(),
        nodes: this.nodes, p95_ms: 38 + this.rides() * 3, error_rate: 0 },
      load: { users: this.users, max_users: 1000, stops_in_s: null, rides: { per_s: this.rides(), error_rate: 0 }, pings: { per_s: this.places(), error_rate: 0 } },
      events: this.events, history: this.history,
    };
  }
}
