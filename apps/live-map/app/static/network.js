// What the map consists of: the stops, the lines between them, and what each stop has to say about itself.
// Coordinates are in the SVG's own units (1440 x 552). The drawing is in map.js.

// say: where an announcement about this stop fits, as the middle of its board.
// label: where the name goes. from/to: where lines meet the stop, so its plate always covers them.
export const STOPS = {
  riders: { x: 58, y: 225, name: "Riders", label: "above", kind: "people", count: "riders",
    about: "Simulated people who order a ride now and then. They come in through the internet, like a real phone." },
  drivers: { x: 58, y: 395, name: "Drivers", label: "below", kind: "people", count: "drivers",
    about: "Simulated drivers. Each one sends its position every 3 seconds, so most of the traffic is theirs." },

  cloudflare: { x: 195, y: 310, name: "Cloudflare", label: "above", kind: "edge", meta: "public name",
    about: "The only public address there is. It ends the visitor's TLS and passes the request into the tunnel." },
  cloudflared: { x: 292, y: 310, say: [320, 226], name: "Tunnel", label: "above", kind: "edge", pods: "cloudflared", meta: "cloudflared",
    about: "Two pods that connect out to Cloudflare. The network has no open port to the internet." },
  nlb: { x: 389, y: 310, name: "NLB", label: "above", kind: "edge", meta: "internal",
    about: "AWS's internal load balancer. The tunnel finds it by a name that only the private DNS zone knows." },
  kong: { x: 486, y: 310, say: [486, 226], name: "Kong", label: "above", kind: "edge", pods: "kong-gateway", meta: "gateway",
    about: "The gateway. It picks the service by path, checks the riders' API key and limits how often one phone may call." },

  pricing: { x: 690, y: 92, say: [822, 92], name: "pricing-service", label: "above", pods: "pricing-service", by: "HPA", store: "Valkey",
    about: "Says what a ride costs. rider-api asks it over gRPC and waits for the answer.", rate: s => s.rates.price },
  rider: { x: 690, y: 192, say: [690, 282], name: "rider-api", label: "below", pods: "rider-api", by: "HPA", store: "Postgres",
    about: "Takes the order, saves it, and leaves a message for whoever comes next.", rate: s => s.rates.rides },
  driver: { x: 690, y: 428, say: [572, 494], name: "driver-api", label: "below", pods: "driver-api", by: "KEDA",
    about: "Takes the drivers' positions and passes them on without waiting.", rate: s => s.rates.locations },

  matching: { x: 977, y: 150, say: [977, 66], name: "matching-service", label: "above", pods: "matching-service", by: "KEDA", store: "Valkey",
    about: "Finds the nearest free driver for each order.", rate: s => s.topics["ride.requested"].out },
  trip: { x: 1172, y: 150, say: [1172, 66], name: "trip-service", label: "above", pods: "trip-service", by: "HPA", store: "Postgres",
    about: "Runs the trip from pickup to drop-off.", rate: s => s.topics["ride.matched"].out },
  payment: { x: 1352, y: 150, say: [1346, 66], name: "payment-service", label: "above", pods: "payment-service", by: "HPA", store: "Postgres",
    about: "Charges the rider when the trip ends.", rate: s => s.topics["trip.completed"].out },
  location: { x: 977, y: 458, say: [804, 492], name: "location-service", label: "below", pods: "location-service", by: "KEDA", store: "Valkey",
    about: "Remembers where every driver was last seen.", rate: s => s.topics["driver.locations"].out },
  // The two stores aren't on a line: seven services use them, and seven more lines would hide the map.
  // Pick one and the map shows who uses it.
  valkey: { x: 338, y: 476, name: "Valkey", label: "above", kind: "store", unit: "lookups/s", users: ["pricing", "matching", "location"],
    about: "Short memory: where every driver is now, which drivers are busy, how many orders came from which area. It may forget; the drivers tell it again in 3 seconds.",
    rate: s => s.rates.price + s.topics["ride.requested"].out + s.topics["driver.locations"].out },
  postgres: { x: 478, y: 476, name: "Postgres", label: "above", kind: "store", unit: "saves/s", users: ["rider", "trip", "payment"],
    about: "What must never be lost: rides, trips and payments. One database for each of the three services, none of them can read another's.",
    rate: s => (s.journey.ordered + s.journey.matched + s.journey.finished + s.journey.charged) / 60 },

  notification: { x: 1352, y: 458, say: [1190, 490], name: "notification-service", label: "below", pods: "notification-service", by: "KEDA",
    about: "Tells the rider and the driver what's going on. With nothing to send it has no pods at all.", rate: s => s.topics["notification.requested"].out },
};

// Kafka's topics are platforms: messages arrive on one side and wait until a service picks them up.
// below: the name is under the line and the crowd above it, because that line leaves downwards.
export const PLATFORMS = {
  "ride.requested": { x: 880, y: 305, color: "rides" },
  "ride.matched": { x: 1075, y: 305, color: "rides" },
  "trip.completed": { x: 1270, y: 305, color: "rides" },
  "driver.locations": { x: 880, y: 376, color: "places", below: true },
  "notification.requested": { x: 1255, y: 376, color: "news", below: true },
};

const topic = (name, way) => s => s.topics[name][way];
const sent = (kind, fallback) => s => (s.load?.users ? s.load[kind].per_s : s.rates[fallback]); // the simulator knows first

// Drawn in this order. rate(state) = requests or messages per second on that stretch.
export const LINES = [
  { d: "M690,178 V92", color: "price", rate: s => s.rates.price },
  { d: "M58,225 H105 L180,300 H512 L620,192 H690", color: "rides", rate: sent("rides", "rides") },
  { d: "M58,395 H105 L180,320 H512 L620,428 H690", color: "places", rate: sent("pings", "locations") },
  { d: "M690,192 H722 L835,305 H880", color: "rides", rate: topic("ride.requested", "in") },
  { d: "M880,305 H922 L947,280 V150", color: "rides", rate: topic("ride.requested", "out") },
  { d: "M1007,150 V280 L1032,305 H1075", color: "rides", rate: topic("ride.matched", "in") },
  { d: "M1075,305 H1117 L1142,280 V150", color: "rides", rate: topic("ride.matched", "out") },
  { d: "M1202,150 V280 L1227,305 H1270", color: "rides", rate: topic("trip.completed", "in") },
  { d: "M1270,305 H1312 L1337,280 V150", color: "rides", rate: topic("trip.completed", "out") },
  { d: "M690,428 H758 L810,376 H880", color: "places", rate: topic("driver.locations", "in") },
  { d: "M880,376 H932 L957,401 V458", color: "places", rate: topic("driver.locations", "out") },
  { d: "M1172,150 V351 L1197,376 H1255", color: "news", rate: topic("notification.requested", "in") },
  { d: "M1255,376 H1335 L1360,401 V458", color: "news", rate: topic("notification.requested", "out") },
];

// Which line a service belongs to: the colour of its pods in the carriages.
export const COLOR = {
  "rider-api": "rides", "matching-service": "rides", "trip-service": "rides", "payment-service": "rides",
  "driver-api": "places", "location-service": "places", "notification-service": "news", "pricing-service": "price",
};
