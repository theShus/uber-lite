"""The load generator as a server: resizing the crowd, its limits, and going home by itself."""

import asyncio

import httpx
import pytest

from app import control
from tests.test_simulate import fake_apis


@pytest.fixture
async def running(monkeypatch):
    """The app with fast people, talking to fake APIs. Yields an HTTP client and what the APIs saw."""
    monkeypatch.setenv("PING_INTERVAL_SECONDS", "0.05")
    monkeypatch.setenv("RIDE_INTERVAL_SECONDS", "0.05")
    apis, seen = fake_apis()
    app = control.create_app(transport=apis)
    async with (
        app.router.lifespan_context(app),
        httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://sim") as client,
    ):
        yield client, seen


async def test_nobody_is_there_after_a_start(running):
    client, seen = running
    state = (await client.get("/load")).json()
    assert state["users"] == 0 and state["stops_in_s"] is None
    await asyncio.sleep(0.2)
    assert not seen["pings"] and not seen["rides"]


async def test_people_come_and_go(running):
    client, seen = running
    state = (await client.put("/load", json={"users": 20})).json()
    assert (state["drivers"], state["riders"]) == (15, 5)
    await asyncio.sleep(0.5)
    assert seen["pings"] and seen["rides"]
    state = (await client.get("/load")).json()
    assert state["pings"]["per_s"] > 0 and state["pings"]["error_rate"] == 0

    assert (await client.put("/load", json={"users": 0})).json()["users"] == 0
    await asyncio.sleep(0.1)
    sent = len(seen["pings"])
    await asyncio.sleep(0.2)
    assert len(seen["pings"]) == sent


@pytest.mark.parametrize("users", [-1, control.MAX_USERS + 1, "many"])
async def test_the_size_has_limits(running, users):
    client, _ = running
    assert (await client.put("/load", json={"users": users})).status_code == 422


async def test_a_forgotten_crowd_goes_home(monkeypatch, running):
    monkeypatch.setenv("MAX_MINUTES", "0.01")  # 0.6 s, read when the app below starts
    apis, _ = fake_apis()
    app = control.create_app(transport=apis)
    async with (
        app.router.lifespan_context(app),
        httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://sim") as client,
    ):
        await client.put("/load", json={"users": 8})
        await asyncio.sleep(2.2)
        assert (await client.get("/load")).json()["users"] == 0


async def test_every_driver_is_its_own_phone():
    phones = set()

    def handler(request: httpx.Request) -> httpx.Response:
        phones.add(request.headers.get("x-device-id"))
        return httpx.Response(202)

    app = control.create_app(transport=httpx.MockTransport(handler))
    async with (
        app.router.lifespan_context(app),
        httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://sim") as client,
    ):
        await client.put("/load", json={"users": 4})
        await asyncio.sleep(3.3)
    assert {"d0", "d1", "d2"} <= phones
