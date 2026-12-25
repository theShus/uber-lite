"""The load generator as a server: the same simulated people as simulate.py, but you change how many while it runs.

GET /load                    how many people there are now, and what they send
PUT /load {"users": 400}     more or fewer people, within a second

3 of 4 people are drivers (a position every PING_INTERVAL_SECONDS), the rest are riders (a ride now and then).
Nobody is there after a start. MAX_MINUTES after the last change everybody leaves: a forgotten slider must not
keep extra nodes running all night.

Run: python -m app.control        Environment: RIDER_API, DRIVER_API, RIDER_API_KEY as in simulate.py
"""

import asyncio
import contextlib
import os
import random
import time
from collections import deque

import httpx
import uvicorn
from fastapi import FastAPI
from prometheus_client import Gauge
from pydantic import BaseModel, Field

from .core.config import env_float, env_int, env_str
from .core.health import Health, health_router
from .core.lifecycle import install_shutdown_hook
from .core.logging import setup_logging
from .core.metrics import RequestMetricsMiddleware
from .simulate import drive, request_rides

SERVICE = "simulator"
MAX_USERS = env_int("MAX_USERS", 1000)
DRIVER_SHARE = 0.75
WINDOW_S = 10
log = setup_logging(SERVICE)

PEOPLE = Gauge("simulated_people", "Simulated people right now", ["kind"])


class RecentStats:
    """What was sent in the last WINDOW_S seconds. simulate.py's Stats keeps everything, a server can't."""

    def __init__(self):
        self._sent: deque[tuple[float, bool]] = deque()

    def record(self, status: str, _seconds: float) -> None:
        self._sent.append((time.monotonic(), status.startswith("2")))
        self._trim()

    def _trim(self) -> None:
        oldest = time.monotonic() - WINDOW_S
        while self._sent and self._sent[0][0] < oldest:
            self._sent.popleft()

    def summary(self) -> dict:
        self._trim()
        total = len(self._sent)
        failed = sum(1 for _, ok in self._sent if not ok)
        return {"per_s": round(total / WINDOW_S, 1), "error_rate": round(failed / total, 3) if total else 0.0}


class Crowd:
    """One asyncio task per person. resize() starts or stops just the difference."""

    def __init__(self, client: httpx.AsyncClient, rider_api: str, driver_api: str, api_key: str | None):
        self.client, self.rider_api, self.driver_api = client, rider_api, driver_api
        self.headers = {"apikey": api_key} if api_key else None
        self.ping_interval = env_float("PING_INTERVAL_SECONDS", 3.0)  # 20 a minute, Kong allows 30 per phone
        self.ride_interval = env_float("RIDE_INTERVAL_SECONDS", 30.0)
        self.max_minutes = env_float("MAX_MINUTES", 15)
        self.rng = random.Random()
        self.stop = asyncio.Event()
        self.pings, self.rides = RecentStats(), RecentStats()
        self.drivers: list[asyncio.Task] = []
        self.riders: list[asyncio.Task] = []
        self._leave_at: float | None = None

    @property
    def users(self) -> int:
        return len(self.drivers) + len(self.riders)

    def resize(self, users: int) -> None:
        drivers = round(users * DRIVER_SHARE)
        self._fit(self.drivers, drivers, self._driver)
        self._fit(self.riders, users - drivers, self._rider)
        self._leave_at = time.monotonic() + self.max_minutes * 60 if users else None
        PEOPLE.labels("driver").set(len(self.drivers))
        PEOPLE.labels("rider").set(len(self.riders))

    def _driver(self, i: int):
        return drive(self.client, self.driver_api, f"d{i}", self.ping_interval, self.stop, self.pings, self.rng)

    def _rider(self, i: int):
        return request_rides(
            self.client, self.rider_api, f"r{i}", self.ride_interval, self.stop, self.rides, self.rng, self.headers
        )

    @staticmethod
    def _fit(tasks: list[asyncio.Task], size: int, start) -> None:
        while len(tasks) > size:
            tasks.pop().cancel()
        while len(tasks) < size:
            tasks.append(asyncio.create_task(start(len(tasks))))

    def stops_in(self) -> int | None:
        return None if self._leave_at is None else max(0, round(self._leave_at - time.monotonic()))

    async def send_home_when_forgotten(self) -> None:
        while True:
            await asyncio.sleep(1)
            if self.stops_in() == 0:
                log.info("nobody changed the load for a while: stopping it", extra={"users": self.users})
                self.resize(0)

    def state(self) -> dict:
        return {
            "users": self.users,
            "max_users": MAX_USERS,
            "drivers": len(self.drivers),
            "riders": len(self.riders),
            "stops_in_s": self.stops_in(),
            "pings": self.pings.summary(),
            "rides": self.rides.summary(),
        }


class Load(BaseModel):
    users: int = Field(ge=0, le=MAX_USERS)


def create_app(transport=None) -> FastAPI:
    health = Health()
    crowd: Crowd | None = None

    @contextlib.asynccontextmanager
    async def lifespan(app: FastAPI):
        nonlocal crowd
        limits = httpx.Limits(max_connections=200, max_keepalive_connections=200)
        async with httpx.AsyncClient(timeout=5, limits=limits, transport=transport) as client:
            crowd = Crowd(
                client,
                env_str("RIDER_API", "http://rider-api"),
                env_str("DRIVER_API", "http://driver-api"),
                os.environ.get("RIDER_API_KEY"),
            )
            watcher = asyncio.create_task(crowd.send_home_when_forgotten())
            install_shutdown_hook(health, env_float("SHUTDOWN_DELAY_SECONDS", 0))
            log.info("started", extra={"rider_api": crowd.rider_api, "driver_api": crowd.driver_api})
            try:
                yield
            finally:
                health.shutting_down = True
                watcher.cancel()
                everyone = [*crowd.drivers, *crowd.riders]
                crowd.resize(0)
                await asyncio.gather(*everyone, return_exceptions=True)
                log.info("stopped")

    app = FastAPI(title=SERVICE, lifespan=lifespan)
    app.add_middleware(RequestMetricsMiddleware)
    app.include_router(health_router(health))

    @app.get("/load")
    async def get_load():
        return crowd.state()

    @app.put("/load")
    async def put_load(body: Load):
        log.info("load changed", extra={"from": crowd.users, "to": body.users})
        crowd.resize(body.users)
        return crowd.state()

    return app


if __name__ == "__main__":
    uvicorn.run(create_app(), host="0.0.0.0", port=env_int("PORT", 8080), timeout_graceful_shutdown=20, log_config=None)
