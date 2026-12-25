"""Turns Prometheus into one picture of the cluster, every REFRESH_SECONDS.

Everything on the map comes from metrics the services already export. Nothing here talks to the Kubernetes API,
so this service needs no permissions in the cluster.
"""

import asyncio
import logging
import math
import time
from collections import deque

import httpx

log = logging.getLogger("collector")

# Deployment on the map -> what decides how many pods it has. Only used for the sentences in the event list.
SCALED_BY = {
    "rider-api": "cpu",
    "pricing-service": "cpu",
    "trip-service": "cpu",
    "payment-service": "cpu",
    "kong-gateway": "cpu",
    "driver-api": "requests",
    "matching-service": "ride.requested",
    "location-service": "driver.locations",
    "notification-service": "notification.requested",
    "cloudflared": None,
}
TOPICS = ("ride.requested", "ride.matched", "trip.completed", "driver.locations", "notification.requested")
HISTORY_S = 600
# What happens to a ride, in order. The popup under "rides a minute".
JOURNEY = {
    "ordered": "rides_requested_total",
    "matched": "rides_matched_total",
    "no driver near": "rides_unmatched_total",
    "finished": "trips_completed_total",
    "charged": 'payments_total{result="charged"}',
    "payment failed": 'payments_total{result="failed"}',
}

# A consumer tells Kafka how far it got every 5 seconds (librdkafka's auto.commit.interval.ms). Until then Kafka counts
# messages that are already done as waiting: 6 a second look like a queue of 30. The map takes those off.
COMMIT_EVERY_S = 5


def queries(window: str, namespaces: str) -> dict[str, str]:
    """name -> PromQL. A query returns one series per label value of its `by (...)`."""
    app = 'namespace="uber-lite"'
    pods = f'namespace=~"{namespaces}"'
    return {
        "http": f'sum by (job) (rate(http_requests_total{{{app}, job=~"rider-api|driver-api"}}[{window}]))',
        "http_errors": f'sum by (job) (rate(http_requests_total{{{app}, job=~"rider-api|driver-api", '
        f'status=~"5.."}}[{window}]))',
        "grpc": f'sum(rate(grpc_server_handled_total{{{app}, job="pricing-service"}}[{window}]))',
        "produced": f"sum by (topic) (rate(kafka_messages_produced_total{{{app}}}[{window}]))",
        "consumed": f'sum by (topic) (rate(kafka_messages_consumed_total{{{app}, result="ok"}}[{window}]))',
        "waiting": "sum by (topic) (kafka_consumergroup_lag)",
        "matched": f"sum(rate(rides_matched_total{{{app}}}[{window}])) * 60",
        "p95": f"histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket"
        f'{{{app}, job="rider-api"}}[{window}]))) * 1000',
        "wanted": f"sum by (deployment) (kube_deployment_spec_replicas{{{pods}}})",
        "ready": f"sum by (deployment) (kube_deployment_status_replicas_ready{{{pods}}})",
        "nodes": "count(kube_node_info)",
        **{
            f"p{percent}": f"histogram_quantile({percent / 100}, sum by (le) (rate(http_request_duration_seconds_bucket"
            f'{{{app}, job="rider-api"}}[{window}]))) * 1000'
            for percent in (50, 99)
        },
        "journey": "sum by (step) ("
        + " or ".join(
            f'label_replace(rate({metric}[{window}]) * 60, "step", "{step}", "", "")'
            for step, metric in JOURNEY.items()
        )
        + ")",
    }


def table_queries(namespaces: str) -> dict[str, str]:
    """The same, for answers where more than one label matters."""
    metric = "horizontalpodautoscaler, metric_name, metric_target_type"
    pods = f'namespace=~"{namespaces}"'
    return {
        "node": "sum by (node, internal_ip) (kube_node_info)",
        "node_born": "max by (node) (kube_node_created)",
        "node_ready": 'max by (node) (kube_node_status_condition{condition="Ready", status="true"})',
        # Karpenter describes every node, its own and the others. Not there on dev.
        "node_type": "max by (node_name, instance_type, capacity_type, zone, arch) "
        '(karpenter_nodes_allocatable{resource_type="cpu"})',
        "node_cpu": '1 - avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[1m]))',  # scraped every 30 s
        "price": "max by (instance_type, capacity_type, zone) "
        "(karpenter_cloudprovider_instance_type_offering_price_estimate"
        " and on (instance_type) karpenter_nodes_allocatable)",
        "pod": f"max by (pod, node, namespace, created_by_name) (kube_pod_info{{{pods}}})",
        "pod_ready": f'max by (pod) (kube_pod_status_ready{{{pods}, condition="true"}})',
        "node_pods": 'count by (node) (kube_pod_info{created_by_kind!="Job"})',
        "hpa_now": f"max by ({metric}) (kube_horizontalpodautoscaler_status_target_metric{{{pods}}})",
        "hpa_target": f"max by ({metric}) (kube_horizontalpodautoscaler_spec_target_metric{{{pods}}})",
        "hpa_min": f"max by (horizontalpodautoscaler) (kube_horizontalpodautoscaler_spec_min_replicas{{{pods}}})",
        "hpa_max": f"max by (horizontalpodautoscaler) (kube_horizontalpodautoscaler_spec_max_replicas{{{pods}}})",
    }


def number(text: str) -> float:
    """Prometheus sends numbers as strings, and NaN for things like a quantile of nothing."""
    value = float(text)
    return value if math.isfinite(value) else 0.0


class Collector:
    def __init__(self, client: httpx.AsyncClient, prometheus: str, simulator: str, window: str, namespaces: str):
        self.client, self.prometheus, self.simulator = client, prometheus.rstrip("/"), simulator.rstrip("/")
        self.queries = queries(window, namespaces)
        self.tables = table_queries(namespaces)
        self.events: deque[dict] = deque(maxlen=40)
        self.history: deque[list] = deque()
        self.state: dict = {"ok": False, "problem": "still starting"}
        self.last_ok = 0.0
        self._before: dict | None = None
        self._told = 0

    async def _table(self, promql: str) -> list[tuple[dict[str, str], float]]:
        response = await self.client.get(f"{self.prometheus}/api/v1/query", params={"query": promql})
        response.raise_for_status()
        return [(s["metric"], number(s["value"][1])) for s in response.json()["data"]["result"]]

    async def _query(self, promql: str) -> dict[str, float]:
        return {next(iter(labels.values()), ""): value for labels, value in await self._table(promql)}

    async def load(self) -> dict | None:
        """What the load generator is doing, or None when it doesn't run here."""
        try:
            response = await self.client.get(f"{self.simulator}/load", timeout=1.5)
            response.raise_for_status()
            return response.json()
        except httpx.HTTPError:
            return None

    async def refresh(self) -> None:
        names = [*self.queries, *self.tables]
        try:
            *results, load = await asyncio.gather(
                *(self._query(promql) for promql in self.queries.values()),
                *(self._table(promql) for promql in self.tables.values()),
                self.load(),
            )
        except (httpx.HTTPError, KeyError, ValueError) as exc:
            log.warning("Prometheus didn't answer", extra={"error": f"{type(exc).__name__}: {exc}"})
            self.state = {**self.state, "ok": False, "problem": "Prometheus doesn't answer. The numbers are old."}
            return
        now = time.time()
        self.last_ok = time.monotonic()
        self.state = self._picture(dict(zip(names, results, strict=True)), load, now)
        self._remember(self.state, now)
        self.state["events"] = list(self.events)[::-1][:12]
        self.state["history"] = list(self.history)

    def _picture(self, q: dict, load: dict | None, now: float) -> dict:
        one = {name: next(iter(q[name].values()), 0.0) for name in ("grpc", "matched", "p50", "p95", "p99", "nodes")}
        pods = {
            name: {"ready": int(q["ready"].get(name, 0)), "wanted": int(q["wanted"][name])}
            for name in SCALED_BY
            if name in q["wanted"]
        }
        topics = {
            t: {
                "in": round(q["produced"].get(t, 0), 2),
                "out": round(q["consumed"].get(t, 0), 2),
                "waiting": max(0, round(q["waiting"].get(t, 0) - q["consumed"].get(t, 0) * COMMIT_EVERY_S)),
                "lag": max(0, int(q["waiting"].get(t, 0))),  # what Kafka says, and what KEDA counts
            }
            for t in TOPICS
        }
        requests = sum(q["http"].values())
        services = [name for name in pods if name not in ("kong-gateway", "cloudflared")]
        nodes, homeless = self._nodes(q)
        return {
            "ok": True,
            "problem": None,
            "at": now,
            "pods": pods,
            "nodes": nodes,
            "homeless": homeless,
            "scalers": self._scalers(q),
            "journey": {step: round(q["journey"].get(step, 0), 1) for step in JOURNEY},
            "latency": {p: round(one[p]) for p in ("p50", "p95", "p99")},
            "topics": topics,
            "rates": {
                "rides": round(q["http"].get("rider-api", 0), 2),
                "locations": round(q["http"].get("driver-api", 0), 2),
                "price": round(one["grpc"], 2),
            },
            "totals": {
                "requests_per_s": round(requests, 1),
                "matched_per_min": round(one["matched"]),
                "waiting": sum(t["waiting"] for t in topics.values()),
                "pods": sum(pods[name]["ready"] for name in services),
                "nodes": int(one["nodes"]),
                "dollars_per_hour": round(sum(n["price"] or 0 for n in nodes), 3),
                "p95_ms": round(one["p95"]),
                "error_rate": round(sum(q["http_errors"].values()) / requests, 4) if requests else 0.0,
            },
            "load": load,
        }

    @staticmethod
    def _nodes(q: dict) -> tuple[list[dict], list[str]]:
        """The servers with the pods on them, oldest first, and the pods that have no server yet."""
        born = {m["node"]: v for m, v in q["node_born"]}
        up = {m["node"]: v == 1 for m, v in q["node_ready"]}
        kind = {m["node_name"]: m for m, _ in q["node_type"]}
        cpu = {m["instance"].rsplit(":", 1)[0]: v for m, v in q["node_cpu"]}
        everything = {m.get("node", ""): v for m, v in q["node_pods"]}
        price = {(m["instance_type"], m["capacity_type"], m["zone"]): v for m, v in q["price"]}
        ready = {m["pod"] for m, v in q["pod_ready"] if v == 1}

        aboard: dict[str, list[dict]] = {}
        for m, _ in q["pod"]:
            # a ReplicaSet is called <deployment>-<hash>
            app = m.get("created_by_name", "").rpartition("-")[0]
            if app in SCALED_BY:
                pod = {"name": m["pod"], "app": app, "ready": m["pod"] in ready}
                aboard.setdefault(m.get("node", ""), []).append(pod)

        nodes = []
        for m, _ in q["node"]:
            name, k = m["node"], kind.get(m["node"], {})
            spot = k.get("capacity_type") == "spot"
            pods = sorted(aboard.get(name, []), key=lambda p: (list(SCALED_BY).index(p["app"]), p["name"]))
            paid = price.get((k.get("instance_type"), k.get("capacity_type") or "on-demand", k.get("zone")))
            nodes.append(
                {
                    "name": name.split(".")[0],
                    "type": k.get("instance_type", ""),
                    "zone": k.get("zone", ""),
                    "arch": k.get("arch", ""),
                    "spot": spot,
                    "karpenter": bool(k.get("capacity_type")),
                    "price": paid,
                    "ready": up.get(name, False),
                    "born": round(born.get(name, 0)),
                    "cpu": round(cpu.get(m.get("internal_ip", ""), 0), 3),
                    "pods": pods,
                    "others": max(0, int(everything.get(name, 0)) - len(pods)),
                }
            )
        nodes.sort(key=lambda n: (n["karpenter"], n["born"], n["name"]))
        return nodes, sorted(p["app"] for p in aboard.get("", []))

    @staticmethod
    def _scalers(q: dict) -> dict[str, dict]:
        """Deployment -> its autoscaler: the limits, and each number it looks at next to the one it aims for."""

        def key(m: dict) -> tuple:
            return m["horizontalpodautoscaler"], m["metric_name"], m["metric_target_type"]

        now = {key(m): v for m, v in q["hpa_now"]}
        low = {m["horizontalpodautoscaler"]: int(v) for m, v in q["hpa_min"]}
        scalers = {}
        for m, most in q["hpa_max"]:
            hpa = m["horizontalpodautoscaler"]
            app = hpa.removeprefix("keda-hpa-")
            if app not in SCALED_BY:
                continue
            looks_at = [
                {
                    "what": "cpu"
                    if k["metric_name"] == "cpu"
                    else "messages"
                    if "kafka" in k["metric_name"]
                    else "requests",
                    "now": now.get(key(k)),
                    "target": target,
                }
                for k, target in q["hpa_target"]
                if k["horizontalpodautoscaler"] == hpa
            ]
            scalers[app] = {"keda": hpa != app, "min": low.get(hpa, 0), "max": int(most), "looks_at": looks_at}
        return scalers

    def _remember(self, state: dict, now: float) -> None:
        """The last 10 minutes for the chart, and a sentence for every change worth telling."""
        users = state["load"]["users"] if state["load"] else 0
        self.history.append(
            [round(now), users, state["totals"]["waiting"], state["totals"]["pods"], state["totals"]["nodes"]]
        )
        while self.history and self.history[0][0] < now - HISTORY_S:
            self.history.popleft()

        before, self._before = self._before, {**state, "users": users}
        if before is None:
            return
        for name, count in state["pods"].items():
            old = before["pods"].get(name, count)["wanted"]
            if count["wanted"] != old:
                self._tell(
                    now, name, f"{old} to {count['wanted']} pods", self._reason(name, state, count["wanted"] > old)
                )
        old, new = ({n["name"]: n for n in x["nodes"]} for x in (before, state))
        for name in new.keys() - old.keys():
            n = new[name]
            self._tell(now, None, "a new node", " ".join(filter(None, [n["type"], "spot" if n["spot"] else ""])), name)
        for name in old.keys() - new.keys():
            self._tell(now, None, "a node left", old[name]["type"], name)
        if state["homeless"] and not before["homeless"]:
            pods = len(state["homeless"])
            self._tell(now, None, f"{pods} {'pod waits' if pods == 1 else 'pods wait'} for a node", "")
        if users != before["users"]:
            self._tell(now, None, f"{before['users']} to {users} people", "")

    @staticmethod
    def _reason(name: str, state: dict, up: bool) -> str:
        why = SCALED_BY[name]
        if not up:
            return "idle" if state["pods"][name]["wanted"] == 0 else "less work"
        if why == "requests":
            return f"{state['rates']['locations']:.0f} requests/s"
        if why in state["topics"]:
            return f"{state['topics'][why]['lag']:,} waiting"
        return "busy CPU" if why == "cpu" else ""

    def _tell(self, now: float, who: str | None, what: str, why: str, node: str | None = None) -> None:
        self._told += 1
        self.events.append({"id": self._told, "at": round(now), "who": who, "what": what, "why": why, "node": node})

    async def run(self, every_s: float) -> None:
        while True:
            started = time.monotonic()
            try:
                await self.refresh()
            except Exception:  # one bad answer must not end the loop
                log.exception("refresh failed")
            await asyncio.sleep(max(0.2, every_s - (time.monotonic() - started)))
