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


def queries(window: str, namespaces: str) -> dict[str, str]:
    """name -> PromQL. A query returns one series per label value of its `by (...)`."""
    app = 'namespace="uber-lite"'
    pods = f'namespace=~"{namespaces}"'
    return {
        "http": f'sum by (job) (rate(http_requests_total{{{app}, job=~"rider-api|driver-api"}}[{window}]))',
        "http_errors": f'sum by (job) (rate(http_requests_total{{{app}, job=~"rider-api|driver-api", '
        f'status=~"5.."}}[{window}]))',
        "price": f'sum(rate(grpc_server_handled_total{{{app}, job="pricing-service"}}[{window}]))',
        "produced": f"sum by (topic) (rate(kafka_messages_produced_total{{{app}}}[{window}]))",
        "consumed": f'sum by (topic) (rate(kafka_messages_consumed_total{{{app}, result="ok"}}[{window}]))',
        "waiting": "sum by (topic) (kafka_consumergroup_lag)",
        "matched": f"sum(rate(rides_matched_total{{{app}}}[{window}])) * 60",
        "p95": f"histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket"
        f'{{{app}, job="rider-api"}}[{window}]))) * 1000',
        "wanted": f"sum by (deployment) (kube_deployment_spec_replicas{{{pods}}})",
        "ready": f"sum by (deployment) (kube_deployment_status_replicas_ready{{{pods}}})",
        "nodes": "count(kube_node_info)",
    }


def number(text: str) -> float:
    """Prometheus sends numbers as strings, and NaN for things like a quantile of nothing."""
    value = float(text)
    return value if math.isfinite(value) else 0.0


class Collector:
    def __init__(self, client: httpx.AsyncClient, prometheus: str, simulator: str, window: str, namespaces: str):
        self.client, self.prometheus, self.simulator = client, prometheus.rstrip("/"), simulator.rstrip("/")
        self.queries = queries(window, namespaces)
        self.events: deque[dict] = deque(maxlen=40)
        self.history: deque[list] = deque()
        self.state: dict = {"ok": False, "problem": "still starting"}
        self.last_ok = 0.0
        self._before: dict | None = None

    async def _query(self, promql: str) -> dict[str, float]:
        response = await self.client.get(f"{self.prometheus}/api/v1/query", params={"query": promql})
        response.raise_for_status()
        series = response.json()["data"]["result"]
        return {next(iter(s["metric"].values()), ""): number(s["value"][1]) for s in series}

    async def load(self) -> dict | None:
        """What the load generator is doing, or None when it doesn't run here."""
        try:
            response = await self.client.get(f"{self.simulator}/load", timeout=1.5)
            response.raise_for_status()
            return response.json()
        except httpx.HTTPError:
            return None

    async def refresh(self) -> None:
        names = list(self.queries)
        try:
            *results, load = await asyncio.gather(*(self._query(self.queries[n]) for n in names), self.load())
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

    def _picture(self, q: dict[str, dict[str, float]], load: dict | None, now: float) -> dict:
        one = {name: next(iter(q[name].values()), 0.0) for name in ("price", "matched", "p95", "nodes")}
        pods = {
            name: {"ready": int(q["ready"].get(name, 0)), "wanted": int(q["wanted"][name])}
            for name in SCALED_BY
            if name in q["wanted"]
        }
        topics = {
            t: {
                "in": round(q["produced"].get(t, 0), 2),
                "out": round(q["consumed"].get(t, 0), 2),
                "waiting": max(0, int(q["waiting"].get(t, 0))),
            }
            for t in TOPICS
        }
        requests = sum(q["http"].values())
        services = [name for name in pods if name not in ("kong-gateway", "cloudflared")]
        return {
            "ok": True,
            "problem": None,
            "at": now,
            "pods": pods,
            "topics": topics,
            "rates": {
                "rides": round(q["http"].get("rider-api", 0), 2),
                "locations": round(q["http"].get("driver-api", 0), 2),
                "price": round(one["price"], 2),
            },
            "totals": {
                "requests_per_s": round(requests, 1),
                "matched_per_min": round(one["matched"]),
                "waiting": sum(t["waiting"] for t in topics.values()),
                "pods": sum(pods[name]["ready"] for name in services),
                "nodes": int(one["nodes"]),
                "p95_ms": round(one["p95"]),
                "error_rate": round(sum(q["http_errors"].values()) / requests, 4) if requests else 0.0,
            },
            "load": load,
        }

    def _remember(self, state: dict, now: float) -> None:
        """The last 10 minutes for the chart, and a sentence for every change worth telling."""
        users = state["load"]["users"] if state["load"] else 0
        self.history.append([round(now), users, state["totals"]["waiting"], state["totals"]["pods"]])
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
        old_nodes, nodes = before["totals"]["nodes"], state["totals"]["nodes"]
        if nodes != old_nodes and old_nodes:
            self._tell(now, None, f"{old_nodes} to {nodes} nodes", "Karpenter" if nodes > old_nodes else "not needed")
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
            return f"{state['topics'][why]['waiting']:,} waiting"
        return "busy CPU" if why == "cpu" else ""

    def _tell(self, now: float, who: str | None, what: str, why: str) -> None:
        self.events.append({"at": round(now), "who": who, "what": what, "why": why})

    async def run(self, every_s: float) -> None:
        while True:
            started = time.monotonic()
            try:
                await self.refresh()
            except Exception:  # one bad answer must not end the loop
                log.exception("refresh failed")
            await asyncio.sleep(max(0.2, every_s - (time.monotonic() - started)))
