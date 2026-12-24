"""The map's backend against a fake Prometheus and a fake simulator (httpx.MockTransport)."""

import json
import re

import httpx
import pytest

from app.collector import TOPICS, Collector, number, queries
from app.main import create_app


class Cluster:
    """Answers PromQL by looking at which metric a query is about."""

    def __init__(self):
        self.up = True
        self.users = 0
        self.nodes = 3
        self.wanted = {"rider-api": 2, "matching-service": 1, "notification-service": 0, "kong-gateway": 2}
        self.waiting = {"ride.requested": 0}

    def series(self, q: str) -> list[tuple[dict, str]]:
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
    assert state["totals"]["pods"] == 3  # Kong isn't one of our services
    json.dumps(state, allow_nan=False)


async def test_every_change_becomes_a_sentence(cluster, collector):
    await collector.refresh()
    assert collector.state["events"] == []
    cluster.wanted["matching-service"], cluster.waiting["ride.requested"], cluster.nodes = 3, 84, 4
    await collector.refresh()
    told = {(e["who"], e["what"], e["why"]) for e in collector.state["events"]}
    assert told == {
        ("matching-service", "1 to 3 pods", "84 waiting"),
        (None, "3 to 4 nodes", "Karpenter"),
    }


async def test_without_prometheus_the_last_picture_stays(cluster, collector):
    await collector.refresh()
    cluster.up = False
    await collector.refresh()
    assert not collector.state["ok"] and "Prometheus" in collector.state["problem"]
    assert collector.state["rates"]["rides"] == 8


def test_numbers():
    assert [number(x) for x in ("1.5", "NaN", "+Inf")] == [1.5, 0.0, 0.0]


def test_the_brackets_match():
    for promql in queries("30s", "a|b").values():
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
        assert (await page.get(f"/{path}")).status_code == 200, path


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
