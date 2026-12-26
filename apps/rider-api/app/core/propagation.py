"""Carry a trace over places HTTP and gRPC tracing can't cross: a Kafka message, or a database row that waits.

`traceparent` is one short string: the trace's ID and the current span's ID (a W3C standard, Kong sends it too).
Only the OpenTelemetry API is used here: with tracing off, there is nothing to carry and nothing breaks.
"""

import contextlib
from collections.abc import Iterator

from opentelemetry import context, propagate


def current_traceparent() -> str | None:
    """The trace we are in right now, as text. None outside a trace."""
    carrier: dict[str, str] = {}
    propagate.inject(carrier)
    return carrier.get("traceparent")


@contextlib.contextmanager
def continue_trace(traceparent: str | None) -> Iterator[None]:
    """Everything inside the `with` belongs to that trace again."""
    if not traceparent:
        yield
        return
    token = context.attach(propagate.extract({"traceparent": traceparent}))
    try:
        yield
    finally:
        context.detach(token)
