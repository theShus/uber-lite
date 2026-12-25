"""The map's backend against a fake Prometheus and a fake simulator (httpx.MockTransport)."""

import json
import re

import httpx
import pytest

from app.collector import TOPICS, Collector, number, queries, table_queries
from app.main import create_app


class Cluster:
    """Answers PromQL by looking at which metric a query is about."""

    def __init__(self):
        self.up = True
        self.users = 0
        self.nodes = 3
        self.wanted = {"rider-api": 2, "matching-service": 1, "notification-service": 0, "kong-gateway": 2}
        self.waiting = {"ride.requested": 0}
        first = {"node": "ip-0.internal"}
        self.pods = [("rider-api-abc", first), ("matching-service-def", first), ("simulator-xyz", first)]

    def tables(self, q: str) -> list[tuple[dict, str]] | None:
        names = [f"ip-{n}.internal" for n in range(self.nodes)]
        if "kube_node_info)" in q and "internal_ip" in q:
            return [({"node": n, "internal_ip": f"10.0.0.{i}"}, "1") for i, n in enumerate(names)]
        if "kube_node_created" in q:
            return [({"node": n}, str(100 + i)) for i, n in enumerate(names)]
        if "kube_node_status_condition" in q:
            return [({"node": n}, "1") for n in names]
        if "offering_price" in q:
            return [({"instance_type": "c6a.large", "capacity_type": "spot", "zone": "eu-central-1a"}, "0.04")]
        if "karpenter_nodes_allocatable" in q:
            kind = {"instance_type": "c6a.large", "capacity_type": "spot", "zone": "eu-central-1a", "arch": "amd64"}
            return [({"node_name": names[-1], **kind}, "1.93")]
        if "node_cpu_seconds" in q:
            return [({"instance": "10.0.0.0:9100"}, "0.25")]
        if "kube_pod_status_ready" in q:
            return [({"pod": "rider-api-abc-1"}, "1")]
        if "count by (node)" in q:
            return [({"node": names[0]}, "12")]
        if "kube_pod_info" in q:
            return [
                ({"pod": f"{rs}-1", "namespace": "uber-lite", "created_by_name": rs, **on}, "1") for rs, on in self.pods
            ]
        if "horizontalpodautoscaler_s" in q:
            hpa = {"horizontalpodautoscaler": "keda-hpa-matching-service"}
            if "replicas" in q:
                return [(hpa, "1" if "min" in q else "6"), ({"horizontalpodautoscaler": "keda-hpa-headroom"}, "4")]
            metric = {"metric_name": "s0-kafka-ride-requested", "metric_target_type": "average"}
            return [({**hpa, **metric}, "3.5" if "status" in q else "20")]
        return None

    def series(self, q: str) -> list[tuple[dict, str]]:
        if (table := self.tables(q)) is not None:
            return table
        if "label_replace" in q:
            return [({"step": "ordered"}, "12.04")]
        if "5.." in q:
            return []
        if "_bucket" in q:
            return [({}, "NaN")]
        if "http_requests_total" in q:
            return [({"job": "rider-api"}, "8"), ({"job": "driver-api"}, "240.5")]
        if "kube_deployment" in q:
            return [({"deployment": k}, str(v)) for k, v in self.wanted.items()]
        if "lag" in q:
            return [({"topic": k}, str(v)) for k, v in self.waiting.items()]
        if "produced" in q or "consumed" in q:
            return [({"topic": "ride.requested"}, "8.1")]
        if "kube_node_info" in q:
            return [({}, str(self.nodes))]
        return [({}, "4")]

    def __call__(self, request: httpx.Request) -> httpx.Response:
        if request.url.host == "sim":
            if request.method == "PUT":
                self.users = json.loads(request.content)["users"]
                if self.users > 1000:
                    return httpx.Response(422)
            return httpx.Response(200, json={"users": self.users, "max_users": 1000, "stops_in_s": 900})
        if not self.up:
            return httpx.Response(503)
        result = [{"metric": m, "value": [0, v]} for m, v in self.series(request.url.params["query"])]
        return httpx.Response(200, json={"status": "success", "data": {"result": result}})


@pytest.fixture
def cluster():
    return Cluster()


@pytest.fixture
async def collector(cluster):
    async with httpx.AsyncClient(transport=httpx.MockTransport(cluster)) as client:
        yield Collector(client, "http://prom", "http://sim", "30s", "uber-lite|kong")


async def test_the_picture(collector):
    await collector.refresh()
    state = collector.state
    assert state["ok"] and state["rates"] == {"rides": 8, "locations": 240.5, "price": 4}
    assert state["totals"]["requests_per_s"] == 248.5 and state["totals"]["nodes"] == 3
    assert state["totals"]["p95_ms"] == 0  # NaN: nothing was measured
    assert set(state["topics"]) == set(TOPICS)
    assert state["journey"]["ordered"] == 12 and state["journey"]["charged"] == 0
    assert state["totals"]["pods"] == 3  # Kong isn't one of our services
    json.dumps(state, allow_nan=False)


async def test_every_change_becomes_a_sentence(cluster, collector):
    await collector.refresh()
    assert collector.state["events"] == []
    cluster.wanted["matching-service"], cluster.waiting["ride.requested"], cluster.nodes = 3, 84, 4
    cluster.pods.append(("driver-api-new", {}))
    await collector.refresh()
    told = {(e["who"], e["what"], e["why"]) for e in collector.state["events"]}
    assert told == {
        ("matching-service", "1 to 3 pods", "84 waiting"),
        (None, "a new node", "c6a.large spot"),
        (None, "1 pod waits for a node", ""),
    }
    ids = [e["id"] for e in collector.state["events"]]
    assert ids == sorted(set(ids), reverse=True)


async def test_which_pod_is_on_which_node(collector):
    await collector.refresh()
    first, *_, last = collector.state["nodes"]
    assert [(p["app"], p["ready"]) for p in first["pods"]] == [("rider-api", True), ("matching-service", False)]
    assert first["others"] == 10 and first["cpu"] == 0.25 and not first["karpenter"]
    assert (last["type"], last["spot"], last["price"]) == ("c6a.large", True, 0.04)
    assert collector.state["totals"]["dollars_per_hour"] == 0.04 and collector.state["homeless"] == []


async def test_what_the_autoscaler_looks_at(collector):
    await collector.refresh()
    assert collector.state["scalers"] == {
        "matching-service": {
            "keda": True,
            "min": 1,
            "max": 6,
            "looks_at": [{"what": "messages", "now": 3.5, "target": 20}],
        }
    }


async def test_done_but_not_committed_is_not_waiting(cluster, collector):
    cluster.waiting["ride.requested"] = 38  # 8.1 a second for 5 seconds are 40
    await collector.refresh()
    assert collector.state["topics"]["ride.requested"]["waiting"] == 0
    assert collector.state["topics"]["ride.requested"]["lag"] == 38


async def test_without_prometheus_the_last_picture_stays(cluster, collector):
    await collector.refresh()
    cluster.up = False
    await collector.refresh()
    assert not collector.state["ok"] and "Prometheus" in collector.state["problem"]
    assert collector.state["rates"]["rides"] == 8


def test_numbers():
    assert [number(x) for x in ("1.5", "NaN", "+Inf")] == [1.5, 0.0, 0.0]


def test_the_brackets_match():
    for promql in [*queries("30s", "a|b").values(), *table_queries("a|b").values()]:
        for opening, closing in ("()", "{}", "[]"):
            assert promql.count(opening) == promql.count(closing), promql
        assert not re.search(r"\{\{|\}\}", promql)


@pytest.fixture
async def page(cluster, monkeypatch):
    monkeypatch.setenv("PROMETHEUS_URL", "http://prom")
    monkeypatch.setenv("SIMULATOR_URL", "http://sim")
    app = create_app(transport=httpx.MockTransport(cluster))
    async with (
        app.router.lifespan_context(app),
        httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://map") as client,
    ):
        yield client


async def test_the_page_and_its_files_are_served(page):
    html = await page.get("/")
    assert html.status_code == 200
    for path in re.findall(r'(?:src|href)="([^"#:]+)"', html.text):
        file = await page.get(f"/{path}")
        assert file.status_code == 200 and file.headers["cache-control"] == "no-cache", path
    again = await page.get("/app.js", headers={"If-None-Match": (await page.get("/app.js")).headers["etag"]})
    assert again.status_code == 304  # nothing changed: only the question travels, not the file


async def test_the_slider(cluster, page):
    mine = {"X-Live-Map": "1"}
    assert (await page.put("/api/load", json={"users": 400})).status_code == 403
    assert (await page.put("/api/load", json={"users": 400}, headers=mine)).json()["users"] == 400
    assert cluster.users == 400
    assert (await page.put("/api/load", json={"users": 5000}, headers=mine)).status_code == 422
    assert (await page.put("/api/load", json={"users": -1}, headers=mine)).status_code == 422


async def test_state_and_health(page):
    state = await page.get("/api/state")
    assert state.headers["cache-control"] == "no-store" and state.json()["edge"] is False
    assert (await page.get("/healthz")).status_code == 200 and (await page.get("/readyz")).status_code == 200
