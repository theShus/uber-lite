"""live-map: the cluster as a moving map. For showing how the system works, not for monitoring it (that's Grafana).

GET /            the page (app/static, plain HTML and JS, no build step)
GET /api/state   the current picture; the page asks every 2 seconds
PUT /api/load    {"users": 400}: passed on to the simulator, which makes the traffic

It has no login of its own: on prod Cloudflare Access is in front of it (infra/terraform/tunnel).

Run: uvicorn app.main:app --host 0.0.0.0 --port 8080
"""

import asyncio
import contextlib
import time
from pathlib import Path

import httpx
from fastapi import FastAPI, Header, HTTPException, Response
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field

from .collector import Collector
from .core.config import env_bool, env_float, env_str
from .core.health import Health, health_router
from .core.lifecycle import install_shutdown_hook
from .core.logging import setup_logging
from .core.metrics import RequestMetricsMiddleware
from .core.tracing import FASTAPI_TELEMETRY

SERVICE = "live-map"
STATIC = Path(__file__).parent / "static"
log = setup_logging(SERVICE)


class FreshFiles(StaticFiles):
    """Browsers and Cloudflare must ask whether a file changed. Without this Cloudflare keeps .js and .css for hours,
    and after a deploy you see the old page."""

    def file_response(self, *args, **kwargs) -> Response:
        response = super().file_response(*args, **kwargs)
        response.headers["Cache-Control"] = "no-cache"
        return response


class Load(BaseModel):
    users: int = Field(ge=0)


def create_app(transport=None) -> FastAPI:
    health = Health()
    deps: dict = {}
    refresh_s = env_float("REFRESH_SECONDS", 2.0)

    @contextlib.asynccontextmanager
    async def lifespan(app: FastAPI):
        async with httpx.AsyncClient(timeout=5, transport=transport) as client:
            collector = Collector(
                client,
                env_str("PROMETHEUS_URL", "http://localhost:9090"),
                env_str("SIMULATOR_URL", "http://simulator"),
                env_str("RATE_WINDOW", "30s"),
                env_str("NAMESPACES", "uber-lite|kong|cloudflared"),
            )
            deps["collector"], deps["client"] = collector, client
            loop = asyncio.create_task(collector.run(refresh_s))
            install_shutdown_hook(health, env_float("SHUTDOWN_DELAY_SECONDS", 0))
            log.info("started", extra={"prometheus": collector.prometheus})
            try:
                yield
            finally:
                health.shutting_down = True
                loop.cancel()
                log.info("stopped")

    app = FastAPI(title=SERVICE, lifespan=lifespan, telemetry=FASTAPI_TELEMETRY)
    app.add_middleware(RequestMetricsMiddleware)
    app.include_router(health_router(health))

    # Not a readiness check on Prometheus: without it the page still opens and says what's wrong.
    @app.get("/api/state")
    async def state(response: Response):
        response.headers["Cache-Control"] = "no-store"
        collector: Collector = deps["collector"]
        return {
            **collector.state,
            "env": env_str("ENVIRONMENT", "dev"),
            "edge": env_bool("EDGE", False),  # is there a tunnel and a load balancer in front, or not (dev)
            "age_s": round(time.monotonic() - collector.last_ok, 1) if collector.last_ok else None,
        }

    @app.put("/api/load")
    async def change_load(body: Load, x_live_map: str | None = Header(default=None)):
        # A browser sends a custom header to another site only if that site allows it, and this one doesn't.
        # So no other page you have open can press this button for you.
        if x_live_map is None:
            raise HTTPException(403, "the X-Live-Map header is missing")
        try:
            answer = await deps["client"].put(f"{deps['collector'].simulator}/load", json=body.model_dump())
        except httpx.HTTPError as exc:
            raise HTTPException(503, "the simulator doesn't answer") from exc
        if answer.status_code != 200:
            raise HTTPException(answer.status_code, "the simulator refused that number of people")
        return answer.json()

    app.mount("/", FreshFiles(directory=STATIC, html=True), name="static")
    return app


app = create_app()
